-- UJRAT database update v15
--  1. Staff status: Working / On vacation / Transferred / Left
--  2. Attendance messages on staff phones (punch received, punch reminders, absent today)
-- Paste this whole file into Supabase > SQL Editor > New query, then click Run.

-- ---------- 1. Staff status ----------
-- active = false still means "not working now" (skipped in salary, alerts, map).
-- away_reason says why: 'Vacation', 'Transferred' or 'Left' (empty = Left, for old entries).
alter table public.staff
  add column if not exists away_reason text,
  add column if not exists away_since date;
alter table public.staff drop constraint if exists staff_away_reason_check;
alter table public.staff add constraint staff_away_reason_check check (
  away_reason is null or away_reason in ('Vacation', 'Transferred', 'Left'));

-- ---------- 2. Attendance messages ----------
alter table public.app_settings
  add column if not exists punch_notices boolean not null default false,  -- owner switch
  add column if not exists etime_last_ok timestamptz,                      -- last good check
  add column if not exists etime_last_error text;

-- Today's punches from eTimeOffice (kept 40 days)
create table if not exists public.daily_punches (
  empcode text not null,           -- without leading zeros
  day date not null,
  status text,
  in_time text,
  out_time text,
  updated_at timestamptz not null default now(),
  primary key (empcode, day)
);
alter table public.daily_punches enable row level security;
drop policy if exists "owner reads" on public.daily_punches;
create policy "owner reads" on public.daily_punches for select to authenticated
  using (public.is_owner());

-- Requests sent to eTimeOffice (answers arrive a few seconds later)
create table if not exists public.etime_requests (
  id bigint primary key,
  day date not null,
  asked_at timestamptz not null default now(),
  done boolean not null default false
);
alter table public.etime_requests enable row level security;

-- Messages for staff phones (one of each kind per staff per day)
create table if not exists public.staff_notices (
  id bigserial primary key,
  staff_id uuid not null references public.staff(id) on delete cascade,
  day date not null,
  kind text not null,              -- 'in', 'out', 'remind_in', 'absent', 'remind_out'
  title text not null,
  body text not null,
  created_at timestamptz not null default now(),
  unique (staff_id, day, kind)
);
create index if not exists staff_notices_staff_id on public.staff_notices (staff_id, id);
alter table public.staff_notices enable row level security;
drop policy if exists "owner reads" on public.staff_notices;
create policy "owner reads" on public.staff_notices for select to authenticated
  using (public.is_owner());

-- Read one field from an eTimeOffice row, any letter case
create or replace function public.etime_field(r jsonb, names text[]) returns text
language sql immutable as $$
  select nullif(trim(value #>> '{}'), '') from jsonb_each(r)
   where lower(key) = any(names) limit 1
$$;

-- "10:02" -> keep; "--:--", "00:00", empty -> null
create or replace function public.etime_time(t text) returns text
language sql immutable as $$
  select case when t ~ '^\d{1,2}:\d{2}' and t !~ '^0?0:00' then substring(t from '^\d{1,2}:\d{2}') end
$$;

create or replace function public.staff_notice(p_staff uuid, p_day date, p_kind text,
                                               p_title text, p_body text)
returns void language sql security definer set search_path = public as $$
  insert into public.staff_notices (staff_id, day, kind, title, body)
  values (p_staff, p_day, p_kind, p_title, p_body)
  on conflict (staff_id, day, kind) do nothing
$$;

-- Every 10 minutes: ask eTimeOffice for today's punches
create or replace function public.punch_fetch()
returns void language plpgsql security definer set search_path = public, extensions as $$
declare
  s public.app_settings%rowtype;
  today date := (now() at time zone 'Asia/Kolkata')::date;
  d text := to_char((now() at time zone 'Asia/Kolkata')::date, 'DD/MM/YYYY');
  auth text;
  rid bigint;
begin
  select * into s from public.app_settings where id = 1;
  if not coalesce(s.punch_notices, false) then return; end if;
  if coalesce(s.etime_corp, '') = '' or coalesce(s.etime_user, '') = '' or coalesce(s.etime_pass, '') = '' then
    update public.app_settings set etime_last_error = 'eTimeOffice login not saved' where id = 1;
    return;
  end if;
  auth := translate(encode(convert_to(s.etime_corp || ':' || s.etime_user || ':' || s.etime_pass || ':true',
                                      'UTF8'), 'base64'), E'\n\r', '');
  rid := net.http_get(
    url := 'https://api.etimeoffice.com/api/DownloadInOutPunchData',
    params := jsonb_build_object('Empcode', 'ALL', 'FromDate', d, 'ToDate', d),
    headers := jsonb_build_object('Authorization', 'Basic ' || auth, 'Accept', 'application/json'),
    timeout_milliseconds := 60000);
  insert into public.etime_requests (id, day) values (rid, today) on conflict do nothing;
  delete from public.etime_requests where asked_at < now() - interval '1 day';
end $$;

-- One eTimeOffice row: save it, and tell the staff member about a new punch
create or replace function public.punch_save_row(r jsonb, p_day date)
returns void language plpgsql security definer set search_path = public as $$
declare
  code text := ltrim(coalesce(public.etime_field(r, array['empcode', 'emp_code']), ''), '0');
  ds text := public.etime_field(r, array['datestring', 'date', 'punchdate', 'attdate']);
  m text[];
  d date := p_day;
  st text := upper(coalesce(public.etime_field(r, array['status', 'attstatus']), ''));
  t_in text := public.etime_time(public.etime_field(r, array['intime', 'in_time']));
  t_out text := public.etime_time(public.etime_field(r, array['outtime', 'out_time']));
  o_in text; o_out text; had boolean;
  today date := (now() at time zone 'Asia/Kolkata')::date;
  sid uuid;
begin
  if code = '' then return; end if;
  m := regexp_match(coalesce(ds, ''), '^(\d{1,2})[/-](\d{1,2})[/-](\d{4})');
  if m is not null then
    begin
      d := make_date(m[3]::int, m[2]::int, m[1]::int);
    exception when others then d := p_day;
    end;
  end if;
  if t_out is not null and t_out = t_in then t_out := null; end if;

  select in_time, out_time, true into o_in, o_out, had
    from public.daily_punches where empcode = code and day = d;
  insert into public.daily_punches (empcode, day, status, in_time, out_time, updated_at)
  values (code, d, st, t_in, t_out, now())
  on conflict (empcode, day) do update
    set status = excluded.status,
        in_time = coalesce(excluded.in_time, daily_punches.in_time),
        out_time = coalesce(excluded.out_time, daily_punches.out_time),
        updated_at = now();

  if d < today - 1 then return; end if;
  for sid in select id from public.staff
              where active and pin_hash is not null and ltrim(coalesce(empcode, ''), '0') = code loop
    if t_in is not null and o_in is null then
      perform public.staff_notice(sid, d, 'in', 'पंच मिल गया ✓  Punch received',
        'आपका पंच ' || t_in || ' पर मशीन में आ गया है।  Your punch at ' || t_in || ' is recorded.');
    end if;
    if t_out is not null and o_out is null then
      perform public.staff_notice(sid, d, 'out', 'पंच आउट मिल गया ✓  Punch out received',
        'आपका पंच आउट ' || t_out || ' पर मशीन में आ गया है।  Your punch out at ' || t_out || ' is recorded.');
    end if;
  end loop;
end $$;

-- Reminders: no punch 30 min after opening, absent 2 hours after opening,
-- no punch-out 15 min after closing. Skips weekly off / holiday / leave days.
create or replace function public.punch_reminders()
returns void language plpgsql security definer set search_path = public as $$
declare
  s public.app_settings%rowtype;
  today date := (now() at time zone 'Asia/Kolkata')::date;
  r record;
  w record;
  off boolean;
begin
  select * into s from public.app_settings where id = 1;
  if not coalesce(s.punch_notices, false) then return; end if;
  -- only when the punch list is fresh (avoids wrong "absent" if eTimeOffice is down)
  if s.etime_last_ok is null or s.etime_last_ok < now() - interval '25 minutes' then return; end if;

  for r in
    select st.id, ltrim(st.empcode, '0') as code, o.open_time, o.close_time, dd.d,
           p.status, p.in_time, p.out_time
      from public.staff st
      join public.outlets o on o.id = st.outlet_id
      cross join (values (today), (today - 1)) as dd(d)
      left join public.daily_punches p on p.empcode = ltrim(st.empcode, '0') and p.day = dd.d
     where st.active and st.pin_hash is not null and coalesce(ltrim(st.empcode, '0'), '') <> ''
       and coalesce(st.joining_date, date '1900-01-01') <= dd.d
  loop
    off := coalesce(r.status, '') ~ '^(WO|W|HL|H|WOP|L|CL|SL|EL|PL|LV|LEAVE|OD)$';
    if off then continue; end if;
    select * into w from public.shop_window(r.d, r.open_time, r.close_time);

    if r.d = today and r.in_time is null and r.out_time is null then
      if now() >= w.w_start + interval '2 hours' and now() < w.w_end then
        perform public.staff_notice(r.id, r.d, 'absent', 'आज आप गैरहाज़िर (Absent) हैं',
          'आज मशीन में आपका कोई पंच नहीं आया, इसलिए आज Absent लगा है। अगर आप काम पर हैं तो अभी पंच करें।  '
          || 'No punch today, so you are marked absent. If you are at work, punch now.');
      elsif now() >= w.w_start + interval '30 minutes' and now() < w.w_start + interval '2 hours' then
        perform public.staff_notice(r.id, r.d, 'remind_in', 'पंच करना न भूलें ⏰',
          'आज आपका पंच अभी तक नहीं आया। मशीन पर पंच करें।  You have not punched in yet today. Please punch now.');
      end if;
    end if;

    if r.in_time is not null and r.out_time is null
       and now() >= w.w_end + interval '15 minutes' and now() < w.w_end + interval '3 hours' then
      perform public.staff_notice(r.id, r.d, 'remind_out', 'पंच आउट करना न भूलें ⏰',
        'आज आपका पंच आउट नहीं आया। जाने से पहले मशीन पर पंच करें।  '
        || 'Your punch out is missing. Please punch before you leave.');
    end if;
  end loop;
end $$;

-- 2 minutes after each fetch: read eTimeOffice's answer, save punches, send messages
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
  delete from public.daily_punches where day < current_date - 40;
  delete from public.staff_notices where created_at < now() - interval '30 days';
end $$;

-- Staff phone: new messages since the last one it showed
create or replace function public.staff_notices_new(p_token text, p_after bigint)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare sid uuid;
begin
  select id into sid from public.staff
   where app_token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex');
  if sid is null then return '[]'::jsonb; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', id, 'title', title, 'body', body) order by id)
      from public.staff_notices
     where staff_id = sid and id > coalesce(p_after, 0)
       and created_at > now() - interval '12 hours'), '[]'::jsonb);
end $$;

-- Owner: "Check now" button
create or replace function public.punch_check_now()
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  perform public.punch_fetch();
end $$;

revoke all on function public.staff_notice(uuid, date, text, text, text) from public, anon, authenticated;
revoke all on function public.punch_fetch() from public, anon, authenticated;
revoke all on function public.punch_save_row(jsonb, date) from public, anon, authenticated;
revoke all on function public.punch_reminders() from public, anon, authenticated;
revoke all on function public.punch_collect() from public, anon, authenticated;
revoke all on function public.staff_notices_new(text, bigint) from public;
grant execute on function public.staff_notices_new(text, bigint) to anon, authenticated;
revoke all on function public.punch_check_now() from public, anon;
grant execute on function public.punch_check_now() to authenticated;

select cron.unschedule(jobid) from cron.job where jobname in ('ujrat-punch-fetch', 'ujrat-punch-collect');
select cron.schedule('ujrat-punch-fetch', '*/10 * * * *', 'select public.punch_fetch()');
select cron.schedule('ujrat-punch-collect', '2-59/10 * * * *', 'select public.punch_collect()');

-- Factory reset also clears punches and messages
create or replace function public.factory_reset(p_confirm text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n_staff int; n_pay int;
begin
  if not public.is_owner() then raise exception 'Only the owner can do this'; end if;
  if p_confirm is distinct from 'DELETE ALL' then raise exception 'Confirmation text is wrong'; end if;
  select count(*) into n_staff from public.staff;
  select count(*) into n_pay from public.payments;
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
