-- UJRAT database update v30: FASTER HOME SCREEN
-- The Home numbers (paid this month, dues, advance, salary status per outlet) are now worked out
-- on the server in one step, instead of downloading every payment and salary slip ever saved.
-- Run AFTER v29. Supabase > SQL Editor > New query > paste > Run. Safe to run again.

-- Runs with the caller's own permissions (row security applies as usual).
create or replace function public.dashboard_numbers(p_salary_month date, p_today date)
returns jsonb language sql stable set search_path = public as $$
  with st as (
    select s.id, s.outlet_id, s.active, s.opening_balance, s.opening_month from public.staff s
  ),
  last_slip as (
    select distinct on (sl.staff_id) sl.staff_id, sl.month, sl.closing_balance
      from public.salary_slips sl
     order by sl.staff_id, sl.month desc
  ),
  bal as (
    select st.id,
           coalesce(ls.closing_balance, st.opening_balance, 0)
           - coalesce((select sum(p.amount) from public.payments p
                        where p.staff_id = st.id
                          and p.paid_on >= coalesce((ls.month + interval '1 month')::date,
                                                    st.opening_month, date '1900-01-01')), 0) as b
      from st left join last_slip ls on ls.staff_id = st.id
  ),
  att as (
    select a.staff_id, a.days_present from public.attendance_months a where a.month = p_salary_month
  )
  select jsonb_build_object(
    'paid_this_month', coalesce((select sum(p.amount) from public.payments p
                                  where p.paid_on >= date_trunc('month', p_today)::date
                                    and p.paid_on < (date_trunc('month', p_today) + interval '1 month')::date), 0),
    'working', (select count(*) from st where active),
    'dues', coalesce((select sum(b) from bal where b > 0), 0),
    'advance', coalesce((select sum(-b) from bal where b < 0), 0),
    'outlets', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', o.id,
               'working', (select count(*) from st where st.outlet_id = o.id and st.active),
               'saved', (select count(*) from public.salary_slips sl join st on st.id = sl.staff_id
                          where st.outlet_id = o.id and sl.month = p_salary_month),
               'with_days', (select count(*) from att join st on st.id = att.staff_id
                              where st.outlet_id = o.id and att.days_present > 0),
               'has_att', exists (select 1 from att join st on st.id = att.staff_id where st.outlet_id = o.id)))
        from public.outlets o), '[]'::jsonb)
  )
$$;
revoke all on function public.dashboard_numbers(date, date) from public, anon;
grant execute on function public.dashboard_numbers(date, date) to authenticated;
