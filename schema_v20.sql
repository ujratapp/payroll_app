-- UJRAT database update v20: daily-wage staff, shift times per staff member, currency in the staff app
-- Run AFTER v19. Supabase > SQL Editor > New query > paste > Run. Safe to run again.

-- Pay type: 'monthly' (monthly_salary = salary per month) or 'daily' (monthly_salary = wage per day)
alter table public.staff
  add column if not exists pay_type text not null default 'monthly',
  add column if not exists shift_start time,     -- empty = outlet opening time
  add column if not exists shift_end time;       -- empty = outlet closing time
alter table public.staff drop constraint if exists staff_pay_type_check;
alter table public.staff add constraint staff_pay_type_check check (pay_type in ('monthly', 'daily'));

alter table public.salary_slips add column if not exists pay_type text not null default 'monthly';

-- Reminders use the staff member's own shift when it is set
create or replace function public.punch_reminders()
returns void language plpgsql security definer set search_path = public as $$
declare
  s public.app_settings%rowtype;
  biz public.businesses%rowtype;
  today date;
  r record;
  w record;
begin
  for s in select st.* from public.app_settings st join public.businesses b on b.id = st.business_id
            where b.active and st.punch_notices loop
    -- only when the punch list is fresh (avoids a wrong "absent" if eTimeOffice is down)
    if s.etime_last_ok is null or s.etime_last_ok < now() - interval '25 minutes' then continue; end if;
    select * into biz from public.businesses where id = s.business_id;
    today := (now() at time zone biz.timezone)::date;

    for r in
      select st.id, coalesce(st.shift_start, o.open_time) as open_time,
             coalesce(st.shift_end, o.close_time) as close_time, dd.d, p.status, p.in_time, p.out_time
        from public.staff st
        join public.outlets o on o.id = st.outlet_id
        cross join (values (today), (today - 1)) as dd(d)
        left join public.daily_punches p
               on p.business_id = st.business_id and p.empcode = ltrim(st.empcode, '0') and p.day = dd.d
       where st.business_id = s.business_id and st.active and st.pin_hash is not null
         and coalesce(ltrim(st.empcode, '0'), '') <> ''
         and coalesce(st.joining_date, date '1900-01-01') <= dd.d
    loop
      if coalesce(r.status, '') ~ '^(WO|W|HL|H|WOP|L|CL|SL|EL|PL|LV|LEAVE|OD)$' then continue; end if;
      if extract(isodow from r.d)::int = any (biz.weekly_off) then continue; end if;
      select * into w from public.shop_window(r.d, r.open_time, r.close_time, biz.timezone);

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
  end loop;
end $$;
revoke all on function public.punch_reminders() from public, anon, authenticated;

-- Staff calendar shows the staff member's own shift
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
           on p.business_id = s.business_id and p.empcode = ltrim(coalesce(s.empcode, ''), '0') and p.day = g.d::date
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

-- Staff app: currency of the business and pay type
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
