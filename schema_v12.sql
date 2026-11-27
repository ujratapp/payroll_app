-- UJRAT update 12: job roles, pay slips switch, staff profile photo, eTimeOffice login, factory reset
-- Run AFTER v8, v9, v10, v11. Supabase > SQL Editor > New query > paste > Run. Safe to run again.

-- ---------- Job role, pay slips switch, staff's own profile photo, factory reset ----------
alter table public.staff
  add column if not exists designation text,
  add column if not exists show_slips boolean not null default true,
  add column if not exists dp_locked boolean not null default false;
alter table public.staff drop constraint if exists staff_designation_check;
alter table public.staff add constraint staff_designation_check check (
  designation is null or designation in
  ('Cashier', 'Store keeper', 'Driver', 'Helper', 'Packer', 'Chef', 'Master chef'));

-- eTimeOffice (biometric website) login, so UJRAT can fetch attendance directly. Owner only.
alter table public.app_settings
  add column if not exists etime_corp text,
  add column if not exists etime_user text,
  add column if not exists etime_pass text;

-- Profile photo taken by the staff member (small JPEG, kept as text)
create table if not exists public.staff_dp (
  staff_id uuid primary key references public.staff(id) on delete cascade,
  photo text not null,
  taken_at timestamptz not null default now()
);
alter table public.staff_dp enable row level security;
drop policy if exists "owner access" on public.staff_dp;
create policy "owner access" on public.staff_dp for all to authenticated
  using (public.is_owner()) with check (public.is_owner());

-- Staff saves their photo ONCE. After that only the owner can allow a new one.
create or replace function public.staff_set_photo(p_phone text, p_pin text, p_photo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r jsonb; sid uuid;
begin
  r := public.staff_pin_check(p_phone, p_pin);
  if r ? 'error' then return r; end if;
  sid := (r ->> 'id')::uuid;
  if (select dp_locked from public.staff where id = sid) then
    return jsonb_build_object('error', 'locked');
  end if;
  if p_photo is null or length(p_photo) < 100 or length(p_photo) > 600000 then
    return jsonb_build_object('error', 'bad photo');
  end if;
  insert into public.staff_dp (staff_id, photo, taken_at) values (sid, p_photo, now())
  on conflict (staff_id) do update set photo = excluded.photo, taken_at = now();
  update public.staff
     set photo_path = 'db:' || sid || ':' || floor(extract(epoch from now()))::bigint,
         dp_locked = true
   where id = sid;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.staff_set_photo(text, text, text) from public;
grant execute on function public.staff_set_photo(text, text, text) to anon, authenticated;

-- Staff app account (now with photo, job role, and slips only if the owner allows)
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
               'days', days_worked, 'salary', monthly_salary, 'earned', earned,
               'previous', previous_balance, 'paid', payments_total,
               'adjustment', adjustment, 'adjustment_note', adjustment_note,
               'closing', closing_balance) order by month desc)
        from (select * from public.salary_slips where staff_id = s.id
              order by month desc limit 12) x), '[]'::jsonb) end
  );
end $$;
revoke all on function public.staff_view(text, text) from public;
grant execute on function public.staff_view(text, text) to anon, authenticated;

-- FACTORY RESET: deletes ALL staff and ALL money / attendance / location data.
-- Keeps outlets, logins and settings. Owner only, needs the words 'DELETE ALL'.
create or replace function public.factory_reset(p_confirm text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n_staff int; n_pay int;
begin
  if not public.is_owner() then raise exception 'Only the owner can do this'; end if;
  if p_confirm is distinct from 'DELETE ALL' then raise exception 'Confirmation text is wrong'; end if;
  select count(*) into n_staff from public.staff;
  select count(*) into n_pay from public.payments;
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
