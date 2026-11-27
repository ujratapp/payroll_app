-- UJRAT database update v24: STAFF LANGUAGE (salary slips + staff app)
-- Run AFTER v23. Supabase > SQL Editor > New query > paste > Run. Safe to run again.

alter table public.businesses add column if not exists language text not null default 'hi';
alter table public.businesses drop constraint if exists businesses_language_check;
alter table public.businesses add constraint businesses_language_check
  check (language in ('en','hi','mr','gu','bn','ta','te','kn','ur','ne','ar'));

-- Owner sets the staff language (Settings > Business details)
create or replace function public.update_my_language(p_lang text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  update public.businesses set language = p_lang where id = public.my_business();
end $$;
revoke all on function public.update_my_language(text) from public, anon;
grant execute on function public.update_my_language(text) to authenticated;

create or replace function public.my_account() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare u public.app_users%rowtype; b public.businesses%rowtype;
begin
  select * into u from public.app_users where email = public.my_email();
  if not found then
    return jsonb_build_object('found', false, 'platform_admin', public.is_platform_admin());
  end if;
  select * into b from public.businesses where id = u.business_id;
  return jsonb_build_object(
    'found', true,
    'role', u.role,
    'outlet_id', u.outlet_id,
    'outlet_name', (select name from public.outlets where id = u.outlet_id),
    'platform_admin', public.is_platform_admin(),
    'business', jsonb_build_object('id', b.id, 'name', b.name, 'timezone', b.timezone,
                                   'currency', b.currency, 'country', b.country,
                                   'weekly_off', b.weekly_off, 'plan', b.plan, 'active', b.active,
                                   'language', b.language,
                                   'location_allowed', b.location_allowed,
                                   'staff_limit', public.plan_staff_limit(b.id),
                                   'outlet_limit', public.plan_outlet_limit(b.id),
                                   'staff_count', (select count(*) from public.staff s
                                                    where s.business_id = b.id and s.active)));
end $$;
revoke all on function public.my_account() from public, anon;
grant execute on function public.my_account() to authenticated;

-- Staff app: the business language (used until the staff member picks one)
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
    'lang', (select language from public.businesses where id = s.business_id),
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
