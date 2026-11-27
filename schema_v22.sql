-- UJRAT database update v22: PHONE PUNCH (location + selfie) for businesses without a biometric machine
-- Run AFTER v21. Supabase > SQL Editor > New query > paste > Run. Safe to run again.

-- How staff mark attendance: 'biometric' machine, 'phone' punch, or 'both'
alter table public.app_settings add column if not exists attendance_mode text not null default 'biometric';
alter table public.app_settings drop constraint if exists app_settings_attendance_mode_check;
alter table public.app_settings add constraint app_settings_attendance_mode_check
  check (attendance_mode in ('biometric', 'phone', 'both'));

-- One daily-punch key per staff member: machine code, or "id:<staff id>" for staff without one
create or replace function public.staff_key(p_empcode text, p_id uuid) returns text
language sql immutable as $$
  select coalesce(nullif(ltrim(coalesce(p_empcode, ''), '0'), ''), 'id:' || p_id::text)
$$;

-- Every phone punch (with where and a small selfie)
create table if not exists public.app_punches (
  id bigserial primary key,
  business_id uuid not null references public.businesses(id) on delete cascade,
  staff_id uuid not null references public.staff(id) on delete cascade,
  at timestamptz not null default now(),
  kind text not null check (kind in ('in', 'out')),
  lat double precision,
  lng double precision,
  accuracy real,
  distance_m int,
  selfie text                      -- small JPEG as text; removed after 45 days
);
create index if not exists app_punches_staff_at on public.app_punches (staff_id, at desc);
create index if not exists app_punches_business_at on public.app_punches (business_id, at desc);
alter table public.app_punches enable row level security;
drop policy if exists "owner reads" on public.app_punches;
create policy "owner reads" on public.app_punches for select to authenticated
  using (business_id = public.my_business() and public.is_owner());

-- Staff app: Punch In / Punch Out
create or replace function public.staff_punch(p_phone text, p_pin text, p_kind text, p_lat double precision,
                                              p_lng double precision, p_acc real, p_mocked boolean, p_selfie text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  r jsonb;
  s public.staff%rowtype;
  o public.outlets%rowtype;
  mode text;
  tz text;
  dist int;
  hhmm text;
  key text;
  d date;
begin
  r := public.staff_pin_check(p_phone, p_pin);
  if r ? 'error' then return r; end if;
  select * into s from public.staff where id = (r ->> 'id')::uuid;
  select attendance_mode into mode from public.app_settings where business_id = s.business_id;
  if coalesce(mode, 'biometric') = 'biometric' then return jsonb_build_object('error', 'not_enabled'); end if;
  if p_kind not in ('in', 'out') then return jsonb_build_object('error', 'bad'); end if;
  if coalesce(p_mocked, false) then return jsonb_build_object('error', 'fake_gps'); end if;
  if p_lat is null or p_lng is null then return jsonb_build_object('error', 'no_gps'); end if;
  if coalesce(p_acc, 9999) > 150 then return jsonb_build_object('error', 'weak_gps', 'accuracy', round(p_acc)); end if;
  if p_selfie is null or length(p_selfie) < 500 or length(p_selfie) > 300000 then
    return jsonb_build_object('error', 'no_selfie');
  end if;
  select * into o from public.outlets where id = s.outlet_id;
  if o.fence_lat is null then return jsonb_build_object('error', 'no_shop_area'); end if;
  dist := round(public.dist_m(p_lat, p_lng, o.fence_lat, o.fence_lng));
  if dist - least(coalesce(p_acc, 0), 100) > o.fence_radius then
    return jsonb_build_object('error', 'outside', 'distance', dist);
  end if;
  -- double tap protection
  if exists (select 1 from public.app_punches where staff_id = s.id and kind = p_kind
              and at > now() - interval '2 minutes') then
    return jsonb_build_object('ok', true, 'repeat', true);
  end if;

  tz := public.business_tz(s.business_id);
  hhmm := to_char(now() at time zone tz, 'HH24:MI');
  d := (now() at time zone tz)::date;
  key := public.staff_key(s.empcode, s.id);
  insert into public.app_punches (business_id, staff_id, kind, lat, lng, accuracy, distance_m, selfie)
  values (s.business_id, s.id, p_kind, p_lat, p_lng, p_acc, dist, p_selfie);

  -- same daily list as machine punches: first IN of the day, last OUT of the day
  insert into public.daily_punches (business_id, empcode, day, status, in_time, out_time, updated_at)
  values (s.business_id, key, d, 'P',
          case when p_kind = 'in' then hhmm end, case when p_kind = 'out' then hhmm end, now())
  on conflict (business_id, empcode, day) do update
    set status = 'P',
        in_time = coalesce(daily_punches.in_time, excluded.in_time),
        out_time = case when p_kind = 'out' then excluded.out_time else daily_punches.out_time end,
        updated_at = now();
  return jsonb_build_object('ok', true, 'time', hhmm, 'distance', dist);
end $$;
revoke all on function public.staff_punch(text, text, text, double precision, double precision, real, boolean, text) from public;
grant execute on function public.staff_punch(text, text, text, double precision, double precision, real, boolean, text) to anon, authenticated;

-- Make salary: one month of phone punches per staff member
create or replace function public.app_month_attendance(p_month date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  b uuid := public.my_business();
  m date := date_trunc('month', p_month)::date;
  last_day int;
  upto int;
  today date;
  wo int[];
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  today := public.business_today(b);
  last_day := extract(day from (m + interval '1 month - 1 day'))::int;
  -- absent only for days that are over
  upto := case when date_trunc('month', today) = m then extract(day from today)::int - 1
               when m > today then 0 else last_day end;
  select weekly_off into wo from public.businesses where id = b;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'staff_id', st.id, 'name', st.name, 'empcode', st.empcode,
             'full', coalesce(x.full_days, '{}'), 'single', coalesce(x.single_days, '{}'),
             'absent', coalesce((select array_agg(g) from generate_series(greatest(1, coalesce(
                                    extract(day from st.joining_date)::int * (case when date_trunc('month', st.joining_date) = m then 1 else 0 end), 1)), upto) g
                                  where not g = any (coalesce(x.all_days, '{}'))
                                    and not extract(isodow from (m + (g - 1)))::int = any (coalesce(wo, '{}'))), '{}'),
             'wo', (select count(*) from generate_series(1, upto) g
                     where extract(isodow from (m + (g - 1)))::int = any (coalesce(wo, '{}')))
           ) order by st.name)
      from public.staff st
      left join lateral (
        select array_agg(extract(day from p.day)::int order by p.day) filter (where p.in_time is not null and p.out_time is not null) as full_days,
               array_agg(extract(day from p.day)::int order by p.day) filter (where (p.in_time is null) <> (p.out_time is null)) as single_days,
               array_agg(extract(day from p.day)::int order by p.day) filter (where p.in_time is not null or p.out_time is not null) as all_days
          from public.daily_punches p
         where p.business_id = b and p.empcode = public.staff_key(st.empcode, st.id)
           and p.day >= m and p.day < (m + interval '1 month')::date and p.day <= today
      ) x on true
     where st.business_id = b
       and (st.active or x.all_days is not null)
       and (coalesce(ltrim(st.empcode, '0'), '') = '' or x.all_days is not null)
  ), '[]'::jsonb);
end $$;
revoke all on function public.app_month_attendance(date) from public, anon;
grant execute on function public.app_month_attendance(date) to authenticated;

-- Reminders also for phone-punch staff
create or replace function public.punch_reminders()
returns void language plpgsql security definer set search_path = public as $$
declare
  s public.app_settings%rowtype;
  biz public.businesses%rowtype;
  today date;
  r record;
  w record;
  fresh boolean;
begin
  for s in select st.* from public.app_settings st join public.businesses b on b.id = st.business_id
            where b.active and st.punch_notices loop
    -- machine punches must be fresh (avoids a wrong "absent" if eTimeOffice is down);
    -- phone punches are always up to date
    fresh := s.etime_last_ok is not null and s.etime_last_ok >= now() - interval '25 minutes';
    if s.attendance_mode = 'biometric' and not fresh then continue; end if;
    select * into biz from public.businesses where id = s.business_id;
    today := (now() at time zone biz.timezone)::date;

    for r in
      select st.id, coalesce(ltrim(st.empcode, '0'), '') <> '' as has_code,
             coalesce(st.shift_start, o.open_time) as open_time,
             coalesce(st.shift_end, o.close_time) as close_time, dd.d, p.status, p.in_time, p.out_time
        from public.staff st
        join public.outlets o on o.id = st.outlet_id
        cross join (values (today), (today - 1)) as dd(d)
        left join public.daily_punches p
               on p.business_id = st.business_id and p.empcode = public.staff_key(st.empcode, st.id) and p.day = dd.d
       where st.business_id = s.business_id and st.active and st.pin_hash is not null
         -- biometric only: staff need a machine code; phone punch: everyone with the staff app
         and (s.attendance_mode <> 'biometric' or coalesce(ltrim(st.empcode, '0'), '') <> '')
         and coalesce(st.joining_date, date '1900-01-01') <= dd.d
    loop
      if r.has_code and s.attendance_mode <> 'phone' and not fresh then continue; end if;
      if coalesce(r.status, '') ~ '^(WO|W|HL|H|WOP|L|CL|SL|EL|PL|LV|LEAVE|OD)$' then continue; end if;
      if extract(isodow from r.d)::int = any (biz.weekly_off) then continue; end if;
      select * into w from public.shop_window(r.d, r.open_time, r.close_time, biz.timezone);

      if r.d = today and r.in_time is null and r.out_time is null then
        if now() >= w.w_start + interval '2 hours' and now() < w.w_end then
          perform public.staff_notice(r.id, r.d, 'absent', 'आज आप गैरहाज़िर (Absent) हैं',
            'आज आपका कोई पंच नहीं आया, इसलिए आज Absent लगा है। अगर आप काम पर हैं तो अभी पंच करें।  '
            || 'No punch today, so you are marked absent. If you are at work, punch now.');
        elsif now() >= w.w_start + interval '30 minutes' and now() < w.w_start + interval '2 hours' then
          perform public.staff_notice(r.id, r.d, 'remind_in', 'पंच करना न भूलें ⏰',
            'आज आपका पंच अभी तक नहीं आया। पंच करें (मशीन या ऐप से)।  You have not punched in yet today. Please punch now.');
        end if;
      end if;

      if r.in_time is not null and r.out_time is null
         and now() >= w.w_end + interval '15 minutes' and now() < w.w_end + interval '3 hours' then
        perform public.staff_notice(r.id, r.d, 'remind_out', 'पंच आउट करना न भूलें ⏰',
          'आज आपका पंच आउट नहीं आया। जाने से पहले पंच करें (मशीन या ऐप से)।  '
          || 'Your punch out is missing. Please punch before you leave.');
      end if;
    end loop;
  end loop;
end $$;
revoke all on function public.punch_reminders() from public, anon, authenticated;

-- Calendar also shows phone punches
create or replace function public.staff_calendar(p_phone text, p_pin text, p_month date)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  r jsonb;
  s public.staff%rowtype;
  m date := date_trunc('month', coalesce(p_month, now()))::date;
  today date;
  am public.attendance_months%rowtype;
  days jsonb;
begin
  r := public.staff_pin_check(p_phone, p_pin);
  if r ? 'error' then return r; end if;
  select * into s from public.staff where id = (r ->> 'id')::uuid;
  today := public.business_today(s.business_id);
  select * into am from public.attendance_months where staff_id = s.id and month = m;

  select coalesce(jsonb_agg(jsonb_build_object('d', extract(day from g.d)::int, 's', x.st,
                                               'in', p.in_time, 'out', p.out_time) order by g.d), '[]'::jsonb)
    into days
    from generate_series(m, least((m + interval '1 month - 1 day')::date, today), interval '1 day') as g(d)
    left join public.daily_punches p
           on p.business_id = s.business_id and p.empcode = public.staff_key(s.empcode, s.id) and p.day = g.d::date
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
    'open', to_char(coalesce(s.shift_start, (select open_time from public.outlets where id = s.outlet_id)), 'HH24:MI'),
    'close', to_char(coalesce(s.shift_end, (select close_time from public.outlets where id = s.outlet_id)), 'HH24:MI'));
end $$;

-- Staff app: punch mode + today's punches
create or replace function public.staff_view(p_phone text, p_pin text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  r jsonb;
  s public.staff%rowtype;
  last_month date;
  last_close numeric;
  bal numeric;
  since date;
begin
  r := public.staff_pin_check(p_phone, p_pin);
  if r ? 'error' then
    if r ->> 'error' = 'locked' then
      return jsonb_build_object('error', 'locked', 'minutes', 30);
    end if;
    return r;
  end if;
  select * into s from public.staff where id = (r ->> 'id')::uuid;

  select month, closing_balance into last_month, last_close
    from public.salary_slips where staff_id = s.id order by month desc limit 1;
  if last_month is not null then
    bal := coalesce(last_close, 0);
    since := (last_month + interval '1 month')::date;
  else
    bal := coalesce(s.opening_balance, 0);
    since := coalesce(s.opening_month, date '1900-01-01');
  end if;
  bal := bal - coalesce((select sum(amount) from public.payments
                          where staff_id = s.id and paid_on >= since), 0);

  return jsonb_build_object(
    'name', s.name,
    'outlet', (select name from public.outlets where id = s.outlet_id),
    'designation', s.designation,
    'salary', s.monthly_salary,
    'pay_type', s.pay_type,
    'punch_mode', (select attendance_mode from public.app_settings where business_id = s.business_id),
    'today_in', (select in_time from public.daily_punches
                  where business_id = s.business_id and empcode = public.staff_key(s.empcode, s.id)
                    and day = public.business_today(s.business_id)),
    'today_out', (select out_time from public.daily_punches
                   where business_id = s.business_id and empcode = public.staff_key(s.empcode, s.id)
                     and day = public.business_today(s.business_id)),
    'currency', (select currency from public.businesses where id = s.business_id),
    'balance', bal,
    'dp_locked', s.dp_locked,
    'photo', (select photo from public.staff_dp where staff_id = s.id),
    'show_slips', s.show_slips,
    'payments', coalesce((
      select jsonb_agg(jsonb_build_object('date', paid_on, 'amount', amount,
                                          'purpose', purpose, 'note', note)
                       order by paid_on desc, created_at desc)
        from public.payments
       where staff_id = s.id
         and paid_on >= (date_trunc('month', now()) - interval '5 months')::date), '[]'::jsonb),
    'slips', case when not s.show_slips then '[]'::jsonb else coalesce((
      select jsonb_agg(jsonb_build_object(
               'month', month, 'actual_days', actual_days, 'paid_leave', paid_leave,
               'days', days_worked, 'salary', monthly_salary, 'pay_type', pay_type, 'earned', earned,
               'previous', previous_balance, 'paid', payments_total,
               'adjustment', adjustment, 'adjustment_note', adjustment_note,
               'closing', closing_balance) order by month desc)
        from (select * from public.salary_slips where staff_id = s.id
              order by month desc limit 12) x), '[]'::jsonb) end
  );
end $$;
revoke all on function public.staff_view(text, text) from public;
grant execute on function public.staff_view(text, text) to anon, authenticated;

-- biometric site is only asked for businesses that use the machine
create or replace function public.punch_fetch(p_business uuid default null)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare
  s public.app_settings%rowtype;
  today date;
  d text;
  auth text;
  rid bigint;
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
  end loop;
  delete from public.etime_requests where asked_at < now() - interval '1 day';
end $$;
revoke all on function public.punch_fetch(uuid) from public, anon, authenticated;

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
      if q.asked_at < now() - interval '15 minutes' then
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
        if jsonb_typeof(r) = 'object' then perform public.punch_save_row(r, q.day, q.business_id); end if;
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
revoke all on function public.punch_collect() from public, anon, authenticated;
