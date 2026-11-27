-- UJRAT database update v25:
--   1. staff calendar: in / out times for the earlier days of the month (from eTimeOffice, once a day)
--   2. Clients: UJRAT admin can change or remove a client's owner email
-- Run AFTER v24. Supabase > SQL Editor > New query > paste > Run. Safe to run again.

alter table public.app_settings add column if not exists etime_backfill_on date;
alter table public.etime_requests add column if not exists backfill boolean not null default false;

-- ---------- 2. owner emails ----------
create or replace function public.admin_add_owner(p_business uuid, p_email text)
returns void language plpgsql security definer set search_path = public as $$
declare em text := lower(trim(p_email));
begin
  if not public.is_platform_admin() then raise exception 'Only UJRAT admins'; end if;
  if em !~ '^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$' then raise exception 'Email is not valid: %', em; end if;
  if exists (select 1 from public.app_users where email = em) then
    raise exception 'This email already has a UJRAT login';
  end if;
  insert into public.app_users (email, role, business_id) values (em, 'owner', p_business);
end $$;
revoke all on function public.admin_add_owner(uuid, text) from public, anon;
grant execute on function public.admin_add_owner(uuid, text) to authenticated;

-- change an owner email (p_new empty = remove that owner; the last owner can't be removed)
create or replace function public.admin_change_owner(p_business uuid, p_old text, p_new text)
returns void language plpgsql security definer set search_path = public as $$
declare old_em text := lower(trim(p_old)); em text := lower(trim(coalesce(p_new, '')));
begin
  if not public.is_platform_admin() then raise exception 'Only UJRAT admins'; end if;
  if not exists (select 1 from public.app_users where email = old_em and business_id = p_business and role = 'owner') then
    raise exception 'Owner not found';
  end if;
  if em = '' then
    if (select count(*) from public.app_users where business_id = p_business and role = 'owner') <= 1 then
      raise exception 'A client needs at least one owner. Add the right email first, then remove the wrong one.';
    end if;
    delete from public.app_users where email = old_em and business_id = p_business and role = 'owner';
    return;
  end if;
  if em = old_em then return; end if;
  if em !~ '^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$' then raise exception 'Email is not valid: %', em; end if;
  if exists (select 1 from public.app_users where email = em) then
    raise exception 'This email already has a UJRAT login';
  end if;
  update public.app_users set email = em where email = old_em and business_id = p_business and role = 'owner';
end $$;
revoke all on function public.admin_change_owner(uuid, text, text) from public, anon;
grant execute on function public.admin_change_owner(uuid, text, text) to authenticated;

-- ---------- 1. earlier days for the staff calendar ----------
create or replace function public.punch_fetch(p_business uuid default null)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare
  s public.app_settings%rowtype;
  today date;
  d text;
  auth text;
  rid bigint;
  f date;
begin
  for s in select st.* from public.app_settings st join public.businesses b on b.id = st.business_id
            where b.active and st.punch_notices and st.attendance_mode <> 'phone'
              and (p_business is null or st.business_id = p_business) loop
    if coalesce(s.etime_corp, '') = '' or coalesce(s.etime_user, '') = '' or coalesce(s.etime_pass, '') = '' then
      update public.app_settings set etime_last_error = 'eTimeOffice login not saved'
       where business_id = s.business_id;
      continue;
    end if;
    today := public.business_today(s.business_id);
    d := to_char(today, 'DD/MM/YYYY');
    auth := translate(encode(convert_to(s.etime_corp || ':' || s.etime_user || ':' || s.etime_pass || ':true',
                                        'UTF8'), 'base64'), E'\n\r', '');
    rid := net.http_get(
      url := 'https://api.etimeoffice.com/api/DownloadInOutPunchData',
      params := jsonb_build_object('Empcode', 'ALL', 'FromDate', d, 'ToDate', d),
      headers := jsonb_build_object('Authorization', 'Basic ' || auth, 'Accept', 'application/json'),
      timeout_milliseconds := 60000);
    insert into public.etime_requests (id, day, business_id) values (rid, today, s.business_id)
    on conflict do nothing;

    -- once a day: the earlier days of this month (and last month in the first week),
    -- so the staff calendar shows in / out times for every day
    if s.etime_backfill_on is distinct from today then
      f := date_trunc('month', today - case when extract(day from today) <= 7 then 7 else 0 end)::date;
      rid := net.http_get(
        url := 'https://api.etimeoffice.com/api/DownloadInOutPunchData',
        params := jsonb_build_object('Empcode', 'ALL', 'FromDate', to_char(f, 'DD/MM/YYYY'),
                                     'ToDate', to_char(today - 1, 'DD/MM/YYYY')),
        headers := jsonb_build_object('Authorization', 'Basic ' || auth, 'Accept', 'application/json'),
        timeout_milliseconds := 120000);
      insert into public.etime_requests (id, day, business_id, backfill) values (rid, today, s.business_id, true)
      on conflict do nothing;
      update public.app_settings set etime_backfill_on = today where business_id = s.business_id;
    end if;
  end loop;
  delete from public.etime_requests where asked_at < now() - interval '1 day';
end $$;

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
    select status_code, content, error_msg, timed_out into resp from net._http_response where id = q.id;
    if not found then
      if q.asked_at < now() - interval '20 minutes' then
        update public.etime_requests set done = true where id = q.id;
      end if;
      continue;
    end if;
    update public.etime_requests set done = true where id = q.id;
    if resp.status_code is distinct from 200 then
      update public.app_settings
         set etime_last_error = coalesce(resp.error_msg, 'eTimeOffice error ' || coalesce(resp.status_code::text, '?'))
       where business_id = q.business_id;
      continue;
    end if;
    begin
      j := resp.content::jsonb;
    exception when others then
      update public.app_settings set etime_last_error = 'eTimeOffice sent an unexpected answer'
       where business_id = q.business_id;
      continue;
    end;
    arr := null;
    if jsonb_typeof(j) = 'array' then
      arr := j;
    elsif jsonb_typeof(j) = 'object' then
      if lower(coalesce(j ->> 'Error', '')) = 'true' then
        update public.app_settings set etime_last_error = 'eTimeOffice: ' || coalesce(j ->> 'Msg', 'error')
         where business_id = q.business_id;
        continue;
      end if;
      select value into arr from jsonb_each(j) where jsonb_typeof(value) = 'array' limit 1;
    end if;
    if arr is not null then
      for r in select value from jsonb_array_elements(arr) loop
        if jsonb_typeof(r) = 'object' then
          perform public.punch_save_row(r, case when q.backfill then null else q.day end, q.business_id);
        end if;
      end loop;
    end if;
    update public.app_settings set etime_last_ok = now(), etime_last_error = null
     where business_id = q.business_id;
  end loop;

  perform public.punch_reminders();
  delete from public.daily_punches where day < current_date - 400;
  -- phone-punch selfies are kept 45 days (the punch itself stays)
  update public.app_punches set selfie = null where selfie is not null and at < now() - interval '45 days';
  delete from public.staff_notices where created_at < now() - interval '30 days';
end $$;

create or replace function public.punch_save_row(r jsonb, p_day date, p_business uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  code text := ltrim(coalesce(public.etime_field(r, array['empcode', 'emp_code']), ''), '0');
  ds text := public.etime_field(r, array['datestring', 'date', 'punchdate', 'attdate']);
  m text[];
  d date := p_day;
  st text := upper(coalesce(public.etime_field(r, array['status', 'attstatus']), ''));
  t_in text := public.etime_time(public.etime_field(r, array['intime', 'in_time']));
  t_out text := public.etime_time(public.etime_field(r, array['outtime', 'out_time']));
  o_in text; o_out text;
  today date := public.business_today(p_business);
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
  -- earlier-days list: rows without a readable date are skipped
  if d is null then return; end if;
  if t_out is not null and t_out = t_in then t_out := null; end if;

  select in_time, out_time into o_in, o_out
    from public.daily_punches where business_id = p_business and empcode = code and day = d;
  insert into public.daily_punches (business_id, empcode, day, status, in_time, out_time, updated_at)
  values (p_business, code, d, st, t_in, t_out, now())
  on conflict (business_id, empcode, day) do update
    set status = excluded.status,
        in_time = coalesce(excluded.in_time, daily_punches.in_time),
        out_time = coalesce(excluded.out_time, daily_punches.out_time),
        updated_at = now();

  if d < today - 1 then return; end if;
  for sid in select id from public.staff
              where business_id = p_business and active and pin_hash is not null
                and ltrim(coalesce(empcode, ''), '0') = code loop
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
revoke all on function public.punch_fetch(uuid) from public, anon, authenticated;
revoke all on function public.punch_collect() from public, anon, authenticated;
revoke all on function public.punch_save_row(jsonb, date, uuid) from public, anon, authenticated;
