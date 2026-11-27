-- UJRAT database update v26: STAFF LEAVE (owner marks leave; reminder if not back after leave)
-- Run AFTER v25. Supabase > SQL Editor > New query > paste > Run. Safe to run again.

create table if not exists public.staff_leaves (
  id bigserial primary key,
  business_id uuid not null default public.my_business() references public.businesses(id) on delete cascade,
  staff_id uuid not null references public.staff(id) on delete cascade,
  from_day date not null,
  to_day date not null,                 -- last day of leave; expected back the next day
  reason text,
  returned_on date,                     -- owner tapped "Came back" (or a punch was seen)
  created_at timestamptz not null default now(),
  check (to_day >= from_day)
);
create index if not exists staff_leaves_staff on public.staff_leaves (staff_id, to_day desc);
create index if not exists staff_leaves_business on public.staff_leaves (business_id, to_day desc);
alter table public.staff_leaves enable row level security;
drop policy if exists "owner all" on public.staff_leaves;
create policy "owner all" on public.staff_leaves for all to authenticated
  using (business_id = public.my_business() and public.is_owner())
  with check (business_id = public.my_business() and public.is_owner());

-- Staff who were due back after leave but have not come (Home screen reminder).
-- A punch after the leave clears it by itself; otherwise the owner taps "Came back" or extends the leave.
create or replace function public.leave_overdue() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  b uuid := public.my_business();
  tz text;
  today date;
  now_local timestamp;
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  tz := public.business_tz(b);
  today := public.business_today(b);
  now_local := now() at time zone tz;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'leave_id', l.id, 'staff_id', st.id, 'name', st.name, 'phone', st.phone,
             'outlet', o.name, 'to_day', l.to_day, 'due', l.to_day + 1,
             'days_late', today - (l.to_day + 1)) order by l.to_day)
      from public.staff_leaves l
      join public.staff st on st.id = l.staff_id
      left join public.outlets o on o.id = st.outlet_id
     where l.business_id = b and st.active and l.returned_on is null
       and l.to_day < today and l.to_day >= today - 45
       -- on the return day: only after the shift has started + 1 hour
       and (l.to_day + 1 < today or
            now_local >= (today + coalesce(st.shift_start, o.open_time, time '10:00')) + interval '1 hour')
       -- not on a newer leave
       and not exists (select 1 from public.staff_leaves l2 where l2.staff_id = st.id and l2.id <> l.id
                          and l2.to_day >= today and l2.from_day <= today)
       -- no punch since the leave ended
       and not exists (select 1 from public.daily_punches p
                        where p.business_id = b and p.empcode = public.staff_key(st.empcode, st.id)
                          and p.day > l.to_day and (p.in_time is not null or p.out_time is not null))
       and not exists (select 1 from public.app_punches ap where ap.staff_id = st.id
                          and (ap.at at time zone tz)::date > l.to_day)
  ), '[]'::jsonb);
end $$;
revoke all on function public.leave_overdue() from public, anon;
grant execute on function public.leave_overdue() to authenticated;

-- Calendar shows leave days as Off / leave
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
        when exists (select 1 from public.staff_leaves l
                      where l.staff_id = s.id and g.d::date between l.from_day and l.to_day) then 'off'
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
revoke all on function public.staff_calendar(text, text, date) from public;
grant execute on function public.staff_calendar(text, text, date) to anon, authenticated;

-- No "absent" messages to staff on leave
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
         -- no reminders while the owner has marked the staff member on leave
         and not exists (select 1 from public.staff_leaves l
                          where l.staff_id = st.id and dd.d between l.from_day and l.to_day)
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
