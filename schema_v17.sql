-- UJRAT database update v17
--  1. Staff consent / declaration (recorded with date and time)
--  2. Staff attendance calendar (month view in UJRAT Staff)
--  3. Notice board (owner -> all staff or one outlet)
-- Supabase > SQL Editor > New query > paste > Run. Safe to run again.

-- ---------- 1. Consent ----------
create table if not exists public.staff_consents (
  id bigserial primary key,
  staff_id uuid not null references public.staff(id) on delete cascade,
  version int not null,                    -- declaration text version
  accepted_at timestamptz not null default now(),
  device text,                             -- phone model / Android version
  unique (staff_id, version)
);
alter table public.staff_consents enable row level security;
drop policy if exists "owner reads" on public.staff_consents;
create policy "owner reads" on public.staff_consents for select to authenticated
  using (public.is_owner());

create or replace function public.staff_accept_consent(p_phone text, p_pin text, p_version int, p_device text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r jsonb;
begin
  r := public.staff_pin_check(p_phone, p_pin);
  if r ? 'error' then return r; end if;
  insert into public.staff_consents (staff_id, version, device)
  values ((r ->> 'id')::uuid, p_version, left(p_device, 200))
  on conflict (staff_id, version) do nothing;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.staff_accept_consent(text, text, int, text) from public;
grant execute on function public.staff_accept_consent(text, text, int, text) to anon, authenticated;

-- ---------- 2. Attendance calendar ----------
-- Keep daily punches for about a year (was 40 days) so staff can see past months.
create or replace function public.punch_collect()
returns void language plpgsql security definer set search_path = public, extensions as $$
declare
  q record;
  resp record;
  j jsonb;
  arr jsonb;
  r jsonb;
begin
  for q in select * from public.etime_requests where not done order by id loop
    select status_code, content, error_msg, timed_out into resp
      from net._http_response where id = q.id;
    if not found then
      if q.asked_at < now() - interval '15 minutes' then
        update public.etime_requests set done = true where id = q.id;
      end if;
      continue;
    end if;
    update public.etime_requests set done = true where id = q.id;
    if resp.status_code is distinct from 200 then
      update public.app_settings
         set etime_last_error = coalesce(resp.error_msg, 'eTimeOffice error ' || coalesce(resp.status_code::text, '?'))
       where id = 1;
      continue;
    end if;
    begin
      j := resp.content::jsonb;
    exception when others then
      update public.app_settings set etime_last_error = 'eTimeOffice sent an unexpected answer' where id = 1;
      continue;
    end;
    arr := null;
    if jsonb_typeof(j) = 'array' then
      arr := j;
    elsif jsonb_typeof(j) = 'object' then
      if lower(coalesce(j ->> 'Error', '')) = 'true' then
        update public.app_settings set etime_last_error = 'eTimeOffice: ' || coalesce(j ->> 'Msg', 'error') where id = 1;
        continue;
      end if;
      select value into arr from jsonb_each(j) where jsonb_typeof(value) = 'array' limit 1;
    end if;
    if arr is not null then
      for r in select value from jsonb_array_elements(arr) loop
        if jsonb_typeof(r) = 'object' then perform public.punch_save_row(r, q.day); end if;
      end loop;
    end if;
    update public.app_settings set etime_last_ok = now(), etime_last_error = null where id = 1;
  end loop;

  perform public.punch_reminders();
  delete from public.daily_punches where day < current_date - 400;
  delete from public.staff_notices where created_at < now() - interval '30 days';
end $$;
revoke all on function public.punch_collect() from public, anon, authenticated;

-- Month view for one staff member. Each day: full (2+ punches), single (1 punch),
-- absent, off (weekly off / holiday / leave) or null (no data).
create or replace function public.staff_calendar(p_phone text, p_pin text, p_month date)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  r jsonb;
  s public.staff%rowtype;
  m date := date_trunc('month', coalesce(p_month, now()))::date;
  today date := (now() at time zone 'Asia/Kolkata')::date;
  am public.attendance_months%rowtype;
  days jsonb;
begin
  r := public.staff_pin_check(p_phone, p_pin);
  if r ? 'error' then return r; end if;
  select * into s from public.staff where id = (r ->> 'id')::uuid;
  select * into am from public.attendance_months where staff_id = s.id and month = m;

  select coalesce(jsonb_agg(jsonb_build_object('d', extract(day from g.d)::int, 's', x.st,
                                               'in', p.in_time, 'out', p.out_time) order by g.d), '[]'::jsonb)
    into days
    from generate_series(m, least((m + interval '1 month - 1 day')::date, today), interval '1 day') as g(d)
    left join public.daily_punches p
           on p.empcode = ltrim(coalesce(s.empcode, ''), '0') and p.day = g.d::date
    cross join lateral (
      select case
        when p.in_time is not null and p.out_time is not null then 'full'
        when p.in_time is not null or p.out_time is not null then 'single'
        when coalesce(p.status, '') ~ '^(WO|W|HL|H|WOP|L|CL|SL|EL|PL|LV|LEAVE|OD)$' then 'off'
        when p.empcode is not null and g.d::date < today then 'absent'
        when extract(day from g.d)::int = any (coalesce(am.full_days, '{}')) then 'full'
        when extract(day from g.d)::int = any (coalesce(am.single_days, '{}')) then 'single'
        when extract(day from g.d)::int = any (coalesce(am.absent_days, '{}')) then 'absent'
        else null end as st
    ) x;

  return jsonb_build_object('month', m, 'days', days,
    'open', (select to_char(open_time, 'HH24:MI') from public.outlets where id = s.outlet_id),
    'close', (select to_char(close_time, 'HH24:MI') from public.outlets where id = s.outlet_id));
end $$;
revoke all on function public.staff_calendar(text, text, date) from public;
grant execute on function public.staff_calendar(text, text, date) to anon, authenticated;

-- ---------- 3. Notice board ----------
create table if not exists public.notices (
  id bigserial primary key,
  outlet_id uuid references public.outlets(id) on delete cascade,   -- empty = all staff
  title text not null,
  body text,
  created_at timestamptz not null default now()
);
alter table public.notices enable row level security;
drop policy if exists "owner all" on public.notices;
create policy "owner all" on public.notices for all to authenticated
  using (public.is_owner()) with check (public.is_owner());

-- Owner posts a notice: saved, and every staff member it is for gets a phone notification
create or replace function public.post_notice(p_outlet uuid, p_title text, p_body text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare nid bigint; n int;
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  if coalesce(trim(p_title), '') = '' then raise exception 'Write a title'; end if;
  insert into public.notices (outlet_id, title, body) values (p_outlet, trim(p_title), nullif(trim(p_body), ''))
  returning id into nid;
  insert into public.staff_notices (staff_id, day, kind, title, body)
  select st.id, (now() at time zone 'Asia/Kolkata')::date, 'notice_' || nid,
         '📢 ' || trim(p_title), coalesce(nullif(trim(p_body), ''), trim(p_title))
    from public.staff st
   where st.active and st.pin_hash is not null
     and (p_outlet is null or st.outlet_id = p_outlet)
  on conflict do nothing;
  get diagnostics n = row_count;
  return jsonb_build_object('id', nid, 'sent', n);
end $$;
revoke all on function public.post_notice(uuid, text, text) from public, anon;
grant execute on function public.post_notice(uuid, text, text) to authenticated;

-- Staff app: notices for this staff member (last 60 days)
create or replace function public.staff_board(p_phone text, p_pin text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r jsonb; s public.staff%rowtype;
begin
  r := public.staff_pin_check(p_phone, p_pin);
  if r ? 'error' then return r; end if;
  select * into s from public.staff where id = (r ->> 'id')::uuid;
  return coalesce((
    select jsonb_agg(jsonb_build_object('title', title, 'body', body, 'at', created_at) order by created_at desc)
      from (select * from public.notices
             where (outlet_id is null or outlet_id = s.outlet_id)
               and created_at > now() - interval '60 days'
             order by created_at desc limit 20) x), '[]'::jsonb);
end $$;
revoke all on function public.staff_board(text, text) from public;
grant execute on function public.staff_board(text, text) to anon, authenticated;

-- Factory reset also clears consents and notices
create or replace function public.factory_reset(p_confirm text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n_staff int; n_pay int;
begin
  if not public.is_owner() then raise exception 'Only the owner can do this'; end if;
  if p_confirm is distinct from 'DELETE ALL' then raise exception 'Confirmation text is wrong'; end if;
  select count(*) into n_staff from public.staff;
  select count(*) into n_pay from public.payments;
  delete from public.notices where true;
  delete from public.staff_consents where true;
  delete from public.staff_notices where true;
  delete from public.daily_punches where true;
  delete from public.staff_alerts where true;
  delete from public.staff_locations where true;
  delete from public.payments where true;
  delete from public.adjustments where true;
  delete from public.attendance_months where true;
  delete from public.salary_slips where true;
  delete from public.salary_changes where true;
  delete from public.staff_dp where true;
  delete from public.staff where true;
  return jsonb_build_object('staff', n_staff, 'payments', n_pay);
end $$;
revoke all on function public.factory_reset(text) from public, anon;
grant execute on function public.factory_reset(text) to authenticated;
