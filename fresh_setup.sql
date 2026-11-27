-- =====================================================================
-- UJRAT FRESH SETUP — for a brand-new, empty database (a new business)
-- Supabase > SQL Editor > New query > paste this whole file > Run (once).
-- Then: Authentication > Sign In / Providers > turn OFF "Allow new users to sign up".
--       Authentication > Users > Add user > create the owner's email + password.
-- The first person who logs in to UJRAT becomes the Owner.
-- =====================================================================

-- Payroll app database schema
-- Paste this whole file into Supabase > SQL Editor > New query, then click Run.

-- 1. Staff
create table if not exists public.staff (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  monthly_salary numeric(12,2) not null check (monthly_salary >= 0),
  joining_date date,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

-- 2. Payments / advances taken by staff
create table if not exists public.payments (
  id uuid primary key default gen_random_uuid(),
  staff_id uuid not null references public.staff(id) on delete restrict,
  amount numeric(12,2) not null check (amount > 0),
  paid_on date not null default current_date,
  payment_type text not null default 'Advance'
    check (payment_type in ('Advance','Cash','UPI','Bank','Other')),
  note text,
  entered_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists payments_staff_date_idx on public.payments (staff_id, paid_on);

-- 3. Attendance per staff per month (from the PDF, after review)
create table if not exists public.attendance_months (
  id uuid primary key default gen_random_uuid(),
  staff_id uuid not null references public.staff(id) on delete cascade,
  month date not null,                         -- always the 1st of the month
  days_present numeric(5,1) not null default 0, -- half day counts as 0.5
  days_absent numeric(5,1) not null default 0,
  source text default 'pdf',
  created_at timestamptz not null default now(),
  unique (staff_id, month)
);

-- 4. Adjustments from text commands (bonus, deduction, unpaid leave...)
create table if not exists public.adjustments (
  id uuid primary key default gen_random_uuid(),
  staff_id uuid not null references public.staff(id) on delete cascade,
  month date not null,                         -- 1st of the month it applies to
  kind text not null check (kind in ('bonus','deduction','unpaid_days','extra_days')),
  amount numeric(12,2) not null default 0,     -- used for bonus / deduction
  days numeric(5,1) not null default 0,        -- used for unpaid_days / extra_days
  note text,
  command_text text,                           -- the original typed command
  entered_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists adjustments_staff_month_idx on public.adjustments (staff_id, month);

-- 5. Generated salary slips (a saved snapshot of the calculation)
create table if not exists public.salary_slips (
  id uuid primary key default gen_random_uuid(),
  staff_id uuid not null references public.staff(id) on delete restrict,
  month date not null,
  monthly_salary numeric(12,2) not null,
  daily_rate numeric(12,2) not null,
  days_worked numeric(5,1) not null,
  earned numeric(12,2) not null,
  additions numeric(12,2) not null default 0,
  deductions numeric(12,2) not null default 0,
  payments_total numeric(12,2) not null default 0,
  net_payable numeric(12,2) not null,
  pdf_path text,                               -- file path in the salary-slips bucket
  created_at timestamptz not null default now(),
  unique (staff_id, month)
);

-- 6. Security: only logged-in users can read or write anything
alter table public.staff enable row level security;
alter table public.payments enable row level security;
alter table public.attendance_months enable row level security;
alter table public.adjustments enable row level security;
alter table public.salary_slips enable row level security;

do $$
declare t text;
begin
  foreach t in array array['staff','payments','attendance_months','adjustments','salary_slips']
  loop
    execute format('drop policy if exists "auth full access" on public.%I', t);
    execute format(
      'create policy "auth full access" on public.%I for all to authenticated using (true) with check (true)', t);
  end loop;
end $$;

-- 7. Private storage bucket for salary slip PDFs
insert into storage.buckets (id, name, public)
values ('salary-slips', 'salary-slips', false)
on conflict (id) do nothing;

drop policy if exists "auth slips access" on storage.objects;
create policy "auth slips access" on storage.objects
  for all to authenticated
  using (bucket_id = 'salary-slips')
  with check (bucket_id = 'salary-slips');


-- Payroll app database update (outlets, opening balances, payment purpose)
-- Paste this whole file into Supabase > SQL Editor > New query, then click Run.

-- 1. Outlets
create table if not exists public.outlets (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  sort_order int not null default 0,
  created_at timestamptz not null default now()
);

-- (no outlets yet: the owner adds them in the app, ⋮ → Outlets & logins)

alter table public.outlets enable row level security;
drop policy if exists "auth full access" on public.outlets;
create policy "auth full access" on public.outlets
  for all to authenticated using (true) with check (true);

-- 2. Staff: outlet and opening balance
--    opening_balance: positive = Due (you owe the staff), negative = Advance (staff owe you)
--    opening_month: the month the opening balance starts from (1st of that month)
alter table public.staff
  add column if not exists outlet_id uuid references public.outlets(id),
  add column if not exists opening_balance numeric(12,2) not null default 0,
  add column if not exists opening_month date;

create index if not exists staff_outlet_idx on public.staff (outlet_id);

-- 3. Payments: purpose (why the payment was made)
alter table public.payments
  add column if not exists purpose text not null default 'Salary'
  check (purpose in ('Salary','Phone','Medical','Staff commission','Other'));

-- 4. Salary slips: carry-forward balance and manual adjustment
alter table public.salary_slips
  add column if not exists previous_balance numeric(12,2) not null default 0,
  add column if not exists adjustment numeric(12,2) not null default 0,
  add column if not exists closing_balance numeric(12,2),
  add column if not exists outlet_id uuid references public.outlets(id);


-- Payroll app update 3: Local / Outer staff, paid leave on slips
-- Paste into Supabase > SQL Editor > New query, then click Run. Safe to run again.

-- Staff type. Local staff get 2 paid leaves a month; Outer staff get none.
alter table public.staff
  add column if not exists category text not null default 'Outer'
  check (category in ('Local','Outer'));

-- Salary slips: days actually worked and paid leave added
alter table public.salary_slips
  add column if not exists actual_days numeric(5,1),
  add column if not exists paid_leave numeric(5,1) not null default 0,
  add column if not exists adjustment_note text,
  add column if not exists updated_at timestamptz default now();


-- Payroll app update 4: staff photos
-- Paste into Supabase > SQL Editor > New query, then click Run. Safe to run again.

alter table public.staff add column if not exists photo_path text;

-- Private storage folder for staff photos (only logged-in users can see them)
insert into storage.buckets (id, name, public)
values ('staff-photos', 'staff-photos', false)
on conflict (id) do nothing;

drop policy if exists "auth staff photos access" on storage.objects;
create policy "auth staff photos access" on storage.objects
  for all to authenticated
  using (bucket_id = 'staff-photos')
  with check (bucket_id = 'staff-photos');


-- Payroll app update 6: increments with a start month (back date or future)
-- Paste into Supabase > SQL Editor > New query, then click Run. Safe to run again.

create table if not exists public.salary_changes (
  id uuid primary key default gen_random_uuid(),
  staff_id uuid not null references public.staff(id) on delete cascade,
  effective_month date not null,          -- 1st of the month the new salary starts
  old_salary numeric(12,2) not null,
  new_salary numeric(12,2) not null,
  arrears numeric(12,2) not null default 0,
  entered_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists salary_changes_staff_idx on public.salary_changes (staff_id, effective_month);

alter table public.salary_changes enable row level security;
drop policy if exists "auth full access" on public.salary_changes;
create policy "auth full access" on public.salary_changes
  for all to authenticated using (true) with check (true);


-- Payroll app update 5: how each outlet gets its days
-- 'machine' = days come from the biometric PDF, 'manual' = days typed by hand
-- Paste into Supabase > SQL Editor > New query, then click Run. Safe to run again.

alter table public.outlets
  add column if not exists attendance_mode text not null default 'machine'
  check (attendance_mode in ('machine','manual'));


-- Payroll app update 7: increments can start on an exact date (e.g. 12th of the month)
-- Run AFTER schema_v6.sql. Paste into Supabase > SQL Editor > New query, then click Run.

alter table public.salary_changes add column if not exists effective_date date;
update public.salary_changes set effective_date = effective_month where effective_date is null;

-- Extra columns used by the app
alter table public.staff add column if not exists empcode text;
alter table public.attendance_months
  add column if not exists pdf_days numeric(5,1),
  add column if not exists override_reason text;

-- ---------- Logins: who can use UJRAT and what they see ----------
create table if not exists public.app_users (
  email text primary key,
  role text not null default 'manager' check (role in ('owner','manager')),
  outlet_id uuid references public.outlets(id) on delete set null,
  created_at timestamptz not null default now()
);
alter table public.app_users enable row level security;

-- Everyone who can log in today becomes an owner (sees everything, like before)
insert into public.app_users (email, role)
select lower(email), 'owner' from auth.users where email is not null
on conflict (email) do nothing;

create or replace function public.my_email() returns text
language sql stable as $$ select lower(coalesce(auth.jwt() ->> 'email', '')) $$;

create or replace function public.is_owner() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.app_users
                 where email = public.my_email() and role = 'owner')
$$;

create or replace function public.my_outlet() returns uuid
language sql stable security definer set search_path = public as $$
  select outlet_id from public.app_users
  where email = public.my_email() and role = 'manager'
$$;

create or replace function public.can_see_staff(sid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_owner() or exists (
    select 1 from public.staff s where s.id = sid and s.outlet_id = public.my_outlet())
$$;

-- First login of a brand-new copy becomes the owner (only when there is no owner yet)
create or replace function public.claim_owner() returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if public.my_email() = '' then return false; end if;
  if exists (select 1 from public.app_users where role = 'owner') then return false; end if;
  insert into public.app_users (email, role) values (public.my_email(), 'owner')
  on conflict (email) do update set role = 'owner', outlet_id = null;
  return true;
end $$;

-- Machine codes of all staff (so an outlet manager's PDF import can skip other outlets)
create or replace function public.all_empcodes() returns setof text
language sql stable security definer set search_path = public as $$
  select empcode from public.staff where empcode is not null and public.my_email() <> ''
$$;

revoke all on function public.claim_owner() from public, anon;
revoke all on function public.all_empcodes() from public, anon;
grant execute on function public.claim_owner() to authenticated;
grant execute on function public.all_empcodes() to authenticated;

-- ---------- Rules: owner sees all, outlet manager sees only their outlet ----------
drop policy if exists "auth full access" on public.app_users;
drop policy if exists "logins read" on public.app_users;
drop policy if exists "logins write" on public.app_users;
create policy "logins read" on public.app_users for select to authenticated
  using (public.is_owner() or email = public.my_email());
create policy "logins write" on public.app_users for all to authenticated
  using (public.is_owner()) with check (public.is_owner());

drop policy if exists "auth full access" on public.outlets;
drop policy if exists "outlets read" on public.outlets;
drop policy if exists "outlets write" on public.outlets;
create policy "outlets read" on public.outlets for select to authenticated
  using (public.is_owner() or id = public.my_outlet());
create policy "outlets write" on public.outlets for all to authenticated
  using (public.is_owner()) with check (public.is_owner());

drop policy if exists "auth full access" on public.staff;
drop policy if exists "outlet access" on public.staff;
create policy "outlet access" on public.staff for all to authenticated
  using (public.is_owner() or outlet_id = public.my_outlet())
  with check (public.is_owner() or outlet_id = public.my_outlet());

do $$
declare t text;
begin
  foreach t in array array['payments','attendance_months','adjustments','salary_slips','salary_changes']
  loop
    execute format('drop policy if exists "auth full access" on public.%I', t);
    execute format('drop policy if exists "outlet access" on public.%I', t);
    execute format(
      'create policy "outlet access" on public.%I for all to authenticated '
      'using (public.can_see_staff(staff_id)) with check (public.can_see_staff(staff_id))', t);
  end loop;
end $$;

-- ---------- Staff app: mobile number + 4-digit PIN ----------
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

alter table public.staff
  add column if not exists phone text,
  add column if not exists pin_hash text,
  add column if not exists pin_tries int not null default 0,
  add column if not exists pin_locked_until timestamptz;
create unique index if not exists staff_phone_uniq on public.staff (phone) where phone is not null;

-- Owner sets or changes a staff member's mobile + PIN (the PIN is stored scrambled)
create or replace function public.set_staff_pin(p_staff uuid, p_phone text, p_pin text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare ph text := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
begin
  if not public.is_owner() then raise exception 'Only the owner can set staff PINs'; end if;
  if length(ph) <> 10 then raise exception 'Mobile number must have 10 digits'; end if;
  if coalesce(p_pin, '') !~ '^\d{4}$' then raise exception 'PIN must be 4 digits'; end if;
  update public.staff
     set phone = ph, pin_hash = crypt(p_pin, gen_salt('bf')),
         pin_tries = 0, pin_locked_until = null
   where id = p_staff;
end $$;

create or replace function public.remove_staff_pin(p_staff uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner can remove staff PINs'; end if;
  update public.staff set phone = null, pin_hash = null, pin_tries = 0, pin_locked_until = null
   where id = p_staff;
end $$;

-- What a staff member sees after typing mobile + PIN: only their own money.
-- 5 wrong PINs in a row = locked for 30 minutes.
create or replace function public.staff_view(p_phone text, p_pin text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  ph text := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
  s public.staff%rowtype;
  last_month date;
  last_close numeric;
  bal numeric;
  since date;
begin
  if length(ph) <> 10 then return jsonb_build_object('error', 'wrong'); end if;
  select * into s from public.staff where phone = ph;
  if not found or s.pin_hash is null then return jsonb_build_object('error', 'wrong'); end if;

  if s.pin_locked_until is not null and s.pin_locked_until > now() then
    return jsonb_build_object('error', 'locked',
      'minutes', ceil(extract(epoch from (s.pin_locked_until - now())) / 60));
  end if;

  if s.pin_hash <> crypt(coalesce(p_pin, ''), s.pin_hash) then
    update public.staff
       set pin_tries = case when pin_tries + 1 >= 5 then 0 else pin_tries + 1 end,
           pin_locked_until = case when pin_tries + 1 >= 5 then now() + interval '30 minutes'
                                   else null end
     where id = s.id;
    return jsonb_build_object('error', 'wrong');
  end if;

  update public.staff set pin_tries = 0, pin_locked_until = null where id = s.id;

  -- Balance today = last saved salary's closing balance (or opening balance) minus money taken since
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
    'salary', s.monthly_salary,
    'balance', bal,
    'payments', coalesce((
      select jsonb_agg(jsonb_build_object('date', paid_on, 'amount', amount,
                                          'purpose', purpose, 'note', note)
                       order by paid_on desc, created_at desc)
        from public.payments
       where staff_id = s.id
         and paid_on >= (date_trunc('month', now()) - interval '5 months')::date), '[]'::jsonb),
    'slips', coalesce((
      select jsonb_agg(jsonb_build_object(
               'month', month, 'actual_days', actual_days, 'paid_leave', paid_leave,
               'days', days_worked, 'salary', monthly_salary, 'earned', earned,
               'previous', previous_balance, 'paid', payments_total,
               'adjustment', adjustment, 'adjustment_note', adjustment_note,
               'closing', closing_balance) order by month desc)
        from (select * from public.salary_slips where staff_id = s.id
              order by month desc limit 12) x), '[]'::jsonb)
  );
end $$;

revoke all on function public.set_staff_pin(uuid, text, text) from public, anon;
revoke all on function public.remove_staff_pin(uuid) from public, anon;
revoke all on function public.staff_view(text, text) from public;
grant execute on function public.set_staff_pin(uuid, text, text) to authenticated;
grant execute on function public.remove_staff_pin(uuid) to authenticated;
grant execute on function public.staff_view(text, text) to anon, authenticated;

-- ---------- Staff live location (Android staff app, with the staff member's consent) ----------
alter table public.staff
  add column if not exists sharing boolean not null default false,
  add column if not exists location_consent_at timestamptz,
  add column if not exists app_token_hash text,
  add column if not exists last_lat double precision,
  add column if not exists last_lng double precision,
  add column if not exists last_accuracy real,
  add column if not exists last_seen timestamptz;

create table if not exists public.staff_locations (
  id bigserial primary key,
  staff_id uuid not null references public.staff(id) on delete cascade,
  at timestamptz not null default now(),
  lat double precision not null,
  lng double precision not null,
  accuracy real
);
create index if not exists staff_locations_staff_at on public.staff_locations (staff_id, at desc);
alter table public.staff_locations enable row level security;
drop policy if exists "owner reads" on public.staff_locations;
create policy "owner reads" on public.staff_locations for select to authenticated
  using (public.is_owner());
drop policy if exists "owner deletes" on public.staff_locations;
create policy "owner deletes" on public.staff_locations for delete to authenticated
  using (public.is_owner());

-- Checks mobile + PIN (same 5-tries lock as the staff app). Returns {"id": ...} or {"error": ...}
create or replace function public.staff_pin_check(p_phone text, p_pin text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  ph text := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
  s public.staff%rowtype;
begin
  if length(ph) <> 10 then return jsonb_build_object('error', 'wrong'); end if;
  select * into s from public.staff where phone = ph;
  if not found or s.pin_hash is null then return jsonb_build_object('error', 'wrong'); end if;
  if s.pin_locked_until is not null and s.pin_locked_until > now() then
    return jsonb_build_object('error', 'locked');
  end if;
  if s.pin_hash <> crypt(coalesce(p_pin, ''), s.pin_hash) then
    update public.staff
       set pin_tries = case when pin_tries + 1 >= 5 then 0 else pin_tries + 1 end,
           pin_locked_until = case when pin_tries + 1 >= 5 then now() + interval '30 minutes'
                                   else null end
     where id = s.id;
    return jsonb_build_object('error', 'wrong');
  end if;
  update public.staff set pin_tries = 0, pin_locked_until = null where id = s.id;
  return jsonb_build_object('id', s.id);
end $$;

-- Staff turns sharing ON (after agreeing on the phone). Gives the phone a secret key.
create or replace function public.staff_location_on(p_phone text, p_pin text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r jsonb; tok text;
begin
  r := public.staff_pin_check(p_phone, p_pin);
  if r ? 'error' then return r; end if;
  tok := encode(gen_random_bytes(24), 'hex');
  update public.staff
     set sharing = true,
         location_consent_at = coalesce(location_consent_at, now()),
         app_token_hash = encode(digest(tok, 'sha256'), 'hex')
   where id = (r ->> 'id')::uuid;
  return jsonb_build_object('token', tok);
end $$;

-- Staff turns sharing OFF
create or replace function public.staff_location_off(p_token text)
returns void language plpgsql security definer set search_path = public, extensions as $$
begin
  update public.staff set sharing = false, app_token_hash = null
   where app_token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex');
end $$;

-- The phone sends its location. Answer 'ok' = keep going, 'stop' = sharing was switched off.
create or replace function public.staff_ping(p_token text, p_lat double precision,
                                             p_lng double precision, p_acc real)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare s public.staff%rowtype;
begin
  select * into s from public.staff
   where app_token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex');
  if not found or not s.sharing then return 'stop'; end if;
  if p_lat is null or p_lng is null or abs(p_lat) > 90 or abs(p_lng) > 180 then return 'ok'; end if;
  if s.last_seen is not null and s.last_seen > now() - interval '60 seconds' then return 'ok'; end if;
  insert into public.staff_locations (staff_id, lat, lng, accuracy)
  values (s.id, p_lat, p_lng, p_acc);
  update public.staff
     set last_lat = p_lat, last_lng = p_lng, last_accuracy = p_acc, last_seen = now()
   where id = s.id;
  -- keep only the last 30 days
  delete from public.staff_locations where staff_id = s.id and at < now() - interval '30 days';
  return 'ok';
end $$;

-- Removing a staff login also stops their location sharing
create or replace function public.remove_staff_pin(p_staff uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner can remove staff PINs'; end if;
  update public.staff
     set phone = null, pin_hash = null, pin_tries = 0, pin_locked_until = null,
         sharing = false, app_token_hash = null
   where id = p_staff;
end $$;

revoke all on function public.staff_pin_check(text, text) from public, anon, authenticated;
revoke all on function public.staff_location_on(text, text) from public;
revoke all on function public.staff_location_off(text) from public;
revoke all on function public.staff_ping(text, double precision, double precision, real) from public;
grant execute on function public.staff_location_on(text, text) to anon, authenticated;
grant execute on function public.staff_location_off(text) to anon, authenticated;
grant execute on function public.staff_ping(text, double precision, double precision, real) to anon, authenticated;

-- ---------- Shop area (geofence), shop hours, time-at-shop and phone alerts ----------
alter table public.outlets
  add column if not exists fence_lat double precision,
  add column if not exists fence_lng double precision,
  add column if not exists fence_radius int not null default 120,
  add column if not exists open_time time not null default '10:00',
  add column if not exists close_time time not null default '23:00';

-- One row of settings for alerts
create table if not exists public.app_settings (
  id int primary key default 1 check (id = 1),
  alert_topic text,                       -- ntfy topic (secret name) for phone pop-ups
  alert_after_min int not null default 10, -- outside the shop this long = alert
  silent_after_min int not null default 30 -- no location this long in shop hours = alert (0 = off)
);
-- Feature switches (owner turns them on/off in the app). All start OFF.
alter table public.app_settings
  add column if not exists location_enabled boolean not null default false,  -- staff live location
  add column if not exists outside_alerts boolean not null default false,    -- outside-shop (geofence) alerts
  add column if not exists silent_alerts boolean not null default false;     -- no-location alerts
insert into public.app_settings (id) values (1) on conflict do nothing;

create or replace function public.feature_on(p text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select case p
            when 'location' then location_enabled
            when 'outside' then location_enabled and outside_alerts
            when 'silent' then location_enabled and silent_alerts
          end from public.app_settings where id = 1), false)
$$;

-- Staff phones ask this before asking for location permission
create or replace function public.staff_location_enabled() returns boolean
language sql stable security definer set search_path = public as $$
  select public.feature_on('location')
$$;
grant execute on function public.staff_location_enabled() to anon, authenticated;

-- Location switched OFF by the owner = phones are told to stop
create or replace function public.staff_location_on(p_phone text, p_pin text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r jsonb; tok text;
begin
  if not public.feature_on('location') then return jsonb_build_object('error', 'disabled'); end if;
  r := public.staff_pin_check(p_phone, p_pin);
  if r ? 'error' then return r; end if;
  tok := encode(gen_random_bytes(24), 'hex');
  update public.staff
     set sharing = true,
         location_consent_at = coalesce(location_consent_at, now()),
         app_token_hash = encode(digest(tok, 'sha256'), 'hex')
   where id = (r ->> 'id')::uuid;
  return jsonb_build_object('token', tok);
end $$;

create or replace function public.staff_ping(p_token text, p_lat double precision,
                                             p_lng double precision, p_acc real)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare s public.staff%rowtype;
begin
  if not public.feature_on('location') then return 'stop'; end if;
  select * into s from public.staff
   where app_token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex');
  if not found or not s.sharing then return 'stop'; end if;
  if p_lat is null or p_lng is null or abs(p_lat) > 90 or abs(p_lng) > 180 then return 'ok'; end if;
  if s.last_seen is not null and s.last_seen > now() - interval '60 seconds' then return 'ok'; end if;
  insert into public.staff_locations (staff_id, lat, lng, accuracy)
  values (s.id, p_lat, p_lng, p_acc);
  update public.staff
     set last_lat = p_lat, last_lng = p_lng, last_accuracy = p_acc, last_seen = now()
   where id = s.id;
  delete from public.staff_locations where staff_id = s.id and at < now() - interval '30 days';
  return 'ok';
end $$;
alter table public.app_settings enable row level security;
drop policy if exists "owner only" on public.app_settings;
create policy "owner only" on public.app_settings for all to authenticated
  using (public.is_owner()) with check (public.is_owner());

create table if not exists public.staff_alerts (
  id bigserial primary key,
  staff_id uuid not null references public.staff(id) on delete cascade,
  kind text not null,                -- 'outside' or 'silent'
  since timestamptz not null,        -- when it started
  sent_at timestamptz not null default now(),
  unique (staff_id, kind, since)
);
alter table public.staff_alerts enable row level security;
drop policy if exists "owner reads" on public.staff_alerts;
create policy "owner reads" on public.staff_alerts for select to authenticated
  using (public.is_owner());

-- Distance in metres between two points
create or replace function public.dist_m(lat1 double precision, lng1 double precision,
                                         lat2 double precision, lng2 double precision)
returns double precision language sql immutable as $$
  select 6371000 * 2 * asin(sqrt(
    power(sin(radians(lat2 - lat1) / 2), 2) +
    cos(radians(lat1)) * cos(radians(lat2)) * power(sin(radians(lng2 - lng1) / 2), 2)))
$$;

-- Shop-hours window (Indian time) of a given day for an outlet. Handles shops open past midnight.
create or replace function public.shop_window(d date, o_open time, o_close time,
                                              out w_start timestamptz, out w_end timestamptz)
language sql immutable as $$
  select (d + o_open) at time zone 'Asia/Kolkata',
         (d + o_close + case when o_close <= o_open then interval '1 day' else interval '0' end)
           at time zone 'Asia/Kolkata'
$$;

-- Who is outside their shop right now (in shop hours), and since when
create or replace function public.current_outside()
returns table (staff_id uuid, name text, outlet text, outside_since timestamptz,
               last_seen timestamptz, last_lat double precision, last_lng double precision)
language plpgsql stable security definer set search_path = public as $$
declare today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  if auth.uid() is not null and not public.is_owner() then return; end if;
  if not public.feature_on('outside') then return; end if;
  return query
  with s as (
    select st.id, st.name, o.name as oname, st.last_seen, st.last_lat, st.last_lng,
           o.fence_lat, o.fence_lng, o.fence_radius, w.w_start, w.w_end
      from staff st
      join outlets o on o.id = st.outlet_id
      cross join lateral (
        select * from public.shop_window(today, o.open_time, o.close_time)
        union all
        select * from public.shop_window(today - 1, o.open_time, o.close_time)
      ) w
     where st.active and st.sharing and o.fence_lat is not null
       and now() between w.w_start and w.w_end
  ),
  last_in as (
    select s.id, max(l.at) as at
      from s join staff_locations l on l.staff_id = s.id
     where l.at >= s.w_start
       and public.dist_m(l.lat, l.lng, s.fence_lat, s.fence_lng)
           - least(coalesce(l.accuracy, 0), 100) <= s.fence_radius
     group by s.id
  )
  select s.id, s.name, s.oname,
         (select min(l.at) from staff_locations l
           where l.staff_id = s.id
             and l.at >= greatest(s.w_start, coalesce(li.at, s.w_start))
             and (li.at is null or l.at > li.at)) as since,
         s.last_seen, s.last_lat, s.last_lng
    from s left join last_in li on li.id = s.id
   where s.last_seen >= s.w_start
     and public.dist_m(s.last_lat, s.last_lng, s.fence_lat, s.fence_lng) > s.fence_radius;
end $$;

-- Staff who sent no location for a while during shop hours
create or replace function public.current_silent(p_min int)
returns table (staff_id uuid, name text, outlet text, silent_since timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  if auth.uid() is not null and not public.is_owner() then return; end if;
  if not public.feature_on('silent') then return; end if;
  return query
  select st.id, st.name, o.name,
         greatest(coalesce(st.last_seen, w.w_start), w.w_start)
    from staff st
    join outlets o on o.id = st.outlet_id
    cross join lateral (
      select * from public.shop_window(today, o.open_time, o.close_time)
      union all
      select * from public.shop_window(today - 1, o.open_time, o.close_time)
    ) w
   where st.active and st.sharing and o.fence_lat is not null
     and now() between w.w_start and w.w_end
     and now() - greatest(coalesce(st.last_seen, w.w_start), w.w_start)
         >= make_interval(mins => p_min);
end $$;

-- Hours at shop / outside / no signal, per staff per day, only inside shop hours
create or replace function public.time_at_shop(p_from date, p_to date)
returns table (day date, staff_id uuid, name text, outlet text,
               at_shop_min int, outside_min int, no_signal_min int, shop_min int)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_owner() then return; end if;
  return query
  with base as (
    select d::date as day, st.id as sid, st.name as sname, o.name as oname,
           o.fence_lat, o.fence_lng, o.fence_radius,
           w.w_start, least(w.w_end, now()) as w_end
      from generate_series(p_from, p_to, interval '1 day') d
      cross join staff st
      join outlets o on o.id = st.outlet_id
      cross join lateral public.shop_window(d::date, o.open_time, o.close_time) w
     where o.fence_lat is not null
       and (st.sharing or exists (select 1 from staff_locations x where x.staff_id = st.id))
       and w.w_start < now()
  ),
  pts as (
    select b.day, b.sid, l.at,
           public.dist_m(l.lat, l.lng, b.fence_lat, b.fence_lng)
             - least(coalesce(l.accuracy, 0), 100) <= b.fence_radius as inside,
           lead(l.at) over (partition by b.day, b.sid order by l.at) as next_at,
           b.w_start, b.w_end
      from base b
      join staff_locations l on l.staff_id = b.sid
       and l.at >= b.w_start - interval '10 minutes' and l.at < b.w_end
  ),
  seg as (
    select p.day, p.sid, p.inside,
           greatest(0, extract(epoch from (
             least(coalesce(p.next_at, p.w_end), p.at + interval '10 minutes', p.w_end)
             - greatest(p.at, p.w_start))) / 60) as mins
      from pts p
  ),
  tot as (
    select seg.day, seg.sid,
           sum(case when seg.inside then seg.mins else 0 end) as ins,
           sum(case when seg.inside then 0 else seg.mins end) as outs
      from seg group by seg.day, seg.sid
  )
  select b.day, b.sid, b.sname, b.oname,
         round(coalesce(t.ins, 0))::int,
         round(coalesce(t.outs, 0))::int,
         greatest(0, round(extract(epoch from (b.w_end - b.w_start)) / 60
                           - coalesce(t.ins, 0) - coalesce(t.outs, 0)))::int,
         greatest(0, round(extract(epoch from (b.w_end - b.w_start)) / 60))::int
    from base b join tot t on t.day = b.day and t.sid = b.sid
   where b.w_end > b.w_start
   order by b.day, b.oname, b.sname;
end $$;

revoke all on function public.current_outside() from public, anon;
revoke all on function public.current_silent(int) from public, anon;
revoke all on function public.time_at_shop(date, date) from public, anon;
grant execute on function public.current_outside() to authenticated;
grant execute on function public.current_silent(int) to authenticated;
grant execute on function public.time_at_shop(date, date) to authenticated;

-- ---------- Phone pop-ups (free "ntfy" app) every 5 minutes ----------
create extension if not exists pg_net with schema extensions;
create extension if not exists pg_cron with schema pg_catalog;

create or replace function public.send_alert(p_title text, p_msg text, p_tag text default 'warning')
returns void language plpgsql security definer set search_path = public as $$
declare t text;
begin
  select alert_topic into t from public.app_settings where id = 1;
  if t is null or t = '' then return; end if;
  perform net.http_post(
    url := 'https://ntfy.sh',
    body := jsonb_build_object('topic', t, 'title', p_title, 'message', p_msg,
                               'priority', 4, 'tags', jsonb_build_array(p_tag)),
    headers := '{"Content-Type": "application/json"}'::jsonb);
end $$;

create or replace function public.check_alerts()
returns void language plpgsql security definer set search_path = public as $$
declare s public.app_settings%rowtype; r record; m int;
begin
  select * into s from public.app_settings where id = 1;
  if s.alert_topic is null or s.alert_topic = '' then return; end if;

  for r in select * from public.current_outside() c
            where c.outside_since is not null
              and now() - c.outside_since >= make_interval(mins => s.alert_after_min) loop
    insert into public.staff_alerts (staff_id, kind, since)
    values (r.staff_id, 'outside', r.outside_since) on conflict do nothing;
    if found then
      m := floor(extract(epoch from (now() - r.outside_since)) / 60);
      perform public.send_alert(r.name || ' is outside the shop',
        r.name || ' (' || r.outlet || ') has been outside the shop for ' || m || ' min.', 'warning');
    end if;
  end loop;

  if s.silent_after_min > 0 and public.feature_on('silent') then
    for r in select * from public.current_silent(s.silent_after_min) loop
      insert into public.staff_alerts (staff_id, kind, since)
      values (r.staff_id, 'silent', r.silent_since) on conflict do nothing;
      if found then
        perform public.send_alert('No location from ' || r.name,
          r.name || ' (' || r.outlet || '): no location for ' || s.silent_after_min
          || '+ min. Phone off, GPS off or no internet?', 'grey_question');
      end if;
    end loop;
  end if;

  delete from public.staff_alerts where sent_at < now() - interval '60 days';
end $$;

-- "Send test" button in the app
create or replace function public.send_test_alert()
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  perform public.send_alert('UJRAT test', 'Alerts are working. You will get a pop-up like this when someone is outside the shop too long.', 'white_check_mark');
end $$;

revoke all on function public.send_alert(text, text, text) from public, anon, authenticated;
revoke all on function public.check_alerts() from public, anon, authenticated;
revoke all on function public.send_test_alert() from public, anon;
grant execute on function public.send_test_alert() to authenticated;

-- Run the check every 5 minutes
select cron.unschedule(jobid) from cron.job where jobname = 'ujrat-alerts';
select cron.schedule('ujrat-alerts', '*/5 * * * *', 'select public.check_alerts()');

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

-- ---------- Punch details (absent / 1 punch / 2+ punches dates) and leave account ----------
alter table public.attendance_months
  add column if not exists single_days int[],
  add column if not exists full_days int[],
  add column if not exists absent_days int[];

alter table public.salary_slips
  add column if not exists leave_before numeric(6,2) not null default 0,
  add column if not exists leave_earned numeric(6,2) not null default 0,
  add column if not exists leave_used numeric(6,2) not null default 0,
  add column if not exists leave_balance numeric(6,2) not null default 0;

-- ---------- App self-update: list of published versions + public download folder ----------
create table if not exists public.app_versions (
  id bigserial primary key,
  platform text not null check (platform in ('windows', 'android')),
  version text not null,
  build int not null,
  url text not null,
  notes text,
  required boolean not null default false,
  created_at timestamptz not null default now(),
  unique (platform, build)
);
alter table public.app_versions enable row level security;
grant select on public.app_versions to anon, authenticated;
drop policy if exists "anyone reads" on public.app_versions;
create policy "anyone reads" on public.app_versions for select to anon, authenticated using (true);
drop policy if exists "owner writes" on public.app_versions;
create policy "owner writes" on public.app_versions for all to authenticated
  using (public.is_owner()) with check (public.is_owner());

-- Public folder for the update files (anyone with the link can download; only owners upload)
insert into storage.buckets (id, name, public) values ('releases', 'releases', true)
on conflict (id) do update set public = true;
drop policy if exists "owner reads releases" on storage.objects;
create policy "owner reads releases" on storage.objects for select to authenticated
  using (bucket_id = 'releases' and public.is_owner());
drop policy if exists "owner uploads releases" on storage.objects;
create policy "owner uploads releases" on storage.objects for insert to authenticated
  with check (bucket_id = 'releases' and public.is_owner());
drop policy if exists "owner updates releases" on storage.objects;
create policy "owner updates releases" on storage.objects for update to authenticated
  using (bucket_id = 'releases' and public.is_owner());
drop policy if exists "owner deletes releases" on storage.objects;
create policy "owner deletes releases" on storage.objects for delete to authenticated
  using (bucket_id = 'releases' and public.is_owner());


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


-- UJRAT database update v16: separate update channel for the new "UJRAT Staff" app.
-- Supabase > SQL Editor > New query > paste > Run. Safe to run again.
alter table public.app_versions drop constraint if exists app_versions_platform_check;
alter table public.app_versions add constraint app_versions_platform_check
  check (platform in ('windows', 'android', 'android_staff'));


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


-- UJRAT database update v18: "Forgot PIN? Contact Administrator" from the staff app
-- Supabase > SQL Editor > New query > paste > Run. Safe to run again.

create table if not exists public.pin_requests (
  id bigserial primary key,
  staff_id uuid not null references public.staff(id) on delete cascade,
  asked_at timestamptz not null default now(),
  done_at timestamptz
);
alter table public.pin_requests enable row level security;
drop policy if exists "owner reads" on public.pin_requests;
create policy "owner reads" on public.pin_requests for select to authenticated
  using (public.is_owner());

-- Staff app (no login needed). Always answers "ok", so nobody can test which numbers exist.
-- At most one open request per staff member per hour; the owner also gets a phone alert.
create or replace function public.staff_forgot_pin(p_phone text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  ph text := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
  s public.staff%rowtype;
begin
  if length(ph) <> 10 then return jsonb_build_object('ok', true); end if;
  select * into s from public.staff where phone = ph;
  if not found then return jsonb_build_object('ok', true); end if;
  if exists (select 1 from public.pin_requests
              where staff_id = s.id and done_at is null and asked_at > now() - interval '1 hour') then
    return jsonb_build_object('ok', true);
  end if;
  insert into public.pin_requests (staff_id) values (s.id);
  begin
    perform public.send_alert('PIN reset request', s.name || ' forgot the staff app PIN (' || ph || ')', 'key');
  exception when others then null;
  end;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.staff_forgot_pin(text) from public;
grant execute on function public.staff_forgot_pin(text) to anon, authenticated;

create or replace function public.resolve_pin_request(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  update public.pin_requests set done_at = now() where id = p_id and done_at is null;
end $$;
revoke all on function public.resolve_pin_request(bigint) from public, anon;
grant execute on function public.resolve_pin_request(bigint) to authenticated;

-- Setting a new PIN also closes that staff member's open requests
create or replace function public.set_staff_pin(p_staff uuid, p_phone text, p_pin text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare ph text := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
begin
  if not public.is_owner() then raise exception 'Only the owner can set staff PINs'; end if;
  if length(ph) <> 10 then raise exception 'Mobile number must have 10 digits'; end if;
  if coalesce(p_pin, '') !~ '^\d{4}$' then raise exception 'PIN must be 4 digits'; end if;
  update public.staff
     set phone = ph, pin_hash = crypt(p_pin, gen_salt('bf')),
         pin_tries = 0, pin_locked_until = null
   where id = p_staff;
  update public.pin_requests set done_at = now() where staff_id = p_staff and done_at is null;
end $$;


-- UJRAT database update v19: MANY BUSINESSES in one UJRAT
--  * Every business has its own staff, outlets, payments, settings (nobody sees another business)
--  * Each business has its own time zone, currency and weekly off days
--  * You (platform admin) create client businesses and their owner logins, and can pause them
--  * All existing data becomes your first business
-- Supabase > SQL Editor > New query > paste > Run. Safe to run again.

-- ================= 1. Businesses =================
create table if not exists public.businesses (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  timezone text not null default 'Asia/Kolkata',
  currency text not null default 'INR',
  country text not null default 'IN',
  weekly_off int[] not null default '{}',          -- 1 = Monday ... 7 = Sunday
  plan text not null default 'pro',
  active boolean not null default true,             -- false = paused (owner cannot use UJRAT)
  notes text,
  created_at timestamptz not null default now()
);
alter table public.businesses drop constraint if exists businesses_plan_check;
alter table public.businesses add constraint businesses_plan_check check (plan in ('lite', 'pro'));
alter table public.businesses enable row level security;

-- People who run UJRAT itself (create clients, publish updates)
create table if not exists public.platform_admins (
  email text primary key
);
alter table public.platform_admins enable row level security;

do $$
begin
  if not exists (select 1 from public.businesses) then
    insert into public.businesses (name) values ('My business');
  end if;
end $$;

create or replace function public.default_business() returns uuid
language sql stable security definer set search_path = public as $$
  select id from public.businesses order by created_at, id limit 1
$$;

-- Today's owners become UJRAT admins (only the first time)
alter table public.app_users add column if not exists business_id uuid references public.businesses(id) on delete cascade;
update public.app_users set business_id = public.default_business() where business_id is null;
insert into public.platform_admins (email)
select email from public.app_users
 where role = 'owner' and not exists (select 1 from public.platform_admins)
on conflict do nothing;

create or replace function public.my_business() returns uuid
language sql stable security definer set search_path = public as $$
  select u.business_id from public.app_users u
    join public.businesses b on b.id = u.business_id
   where u.email = public.my_email() and b.active
$$;

create or replace function public.is_platform_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.platform_admins where email = public.my_email())
$$;

-- owner of an ACTIVE business
create or replace function public.is_owner() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.app_users u join public.businesses b on b.id = u.business_id
                  where u.email = public.my_email() and u.role = 'owner' and b.active)
$$;

create or replace function public.business_tz(b uuid) returns text
language sql stable security definer set search_path = public as $$
  select coalesce((select timezone from public.businesses where id = b), 'Asia/Kolkata')
$$;

create or replace function public.business_today(b uuid) returns date
language sql stable as $$
  select (now() at time zone public.business_tz(b))::date
$$;

-- ================= 2. business_id on every table =================
create or replace function public.fill_business() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.business_id is null and (to_jsonb(new) ? 'staff_id') and (to_jsonb(new) ->> 'staff_id') is not null then
    select business_id into new.business_id from public.staff where id = (to_jsonb(new) ->> 'staff_id')::uuid;
  end if;
  if new.business_id is null then
    new.business_id := public.my_business();
  end if;
  return new;
end $$;

do $$
declare t text;
begin
  foreach t in array array[
    'outlets', 'staff', 'payments', 'attendance_months', 'adjustments', 'salary_slips', 'salary_changes',
    'staff_locations', 'staff_alerts', 'staff_dp', 'daily_punches', 'etime_requests', 'staff_notices',
    'staff_consents', 'notices', 'pin_requests', 'app_settings']
  loop
    execute format('alter table public.%I add column if not exists business_id uuid '
                   'references public.businesses(id) on delete cascade', t);
  end loop;
  -- existing rows -> first business (linked rows follow their staff member)
  update public.outlets set business_id = public.default_business() where business_id is null;
  update public.staff set business_id = public.default_business() where business_id is null;
  foreach t in array array[
    'payments', 'attendance_months', 'adjustments', 'salary_slips', 'salary_changes', 'staff_locations',
    'staff_alerts', 'staff_dp', 'staff_notices', 'staff_consents', 'pin_requests']
  loop
    execute format('update public.%I x set business_id = s.business_id from public.staff s '
                   'where x.staff_id = s.id and x.business_id is null', t);
  end loop;
  foreach t in array array['daily_punches', 'etime_requests', 'notices', 'app_settings']
  loop
    execute format('update public.%I set business_id = public.default_business() where business_id is null', t);
  end loop;
  foreach t in array array[
    'outlets', 'staff', 'payments', 'attendance_months', 'adjustments', 'salary_slips', 'salary_changes',
    'staff_locations', 'staff_alerts', 'staff_dp', 'daily_punches', 'etime_requests', 'staff_notices',
    'staff_consents', 'notices', 'pin_requests', 'app_settings', 'app_users']
  loop
    execute format('alter table public.%I alter column business_id set default public.my_business()', t);
    execute format('drop trigger if exists fill_business on public.%I', t);
    execute format('create trigger fill_business before insert on public.%I '
                   'for each row execute function public.fill_business()', t);
    execute format('create index if not exists %I on public.%I (business_id)', t || '_business_idx', t);
  end loop;
  foreach t in array array[
    'outlets', 'staff', 'payments', 'attendance_months', 'adjustments', 'salary_slips', 'salary_changes',
    'staff_locations', 'staff_alerts', 'staff_dp', 'daily_punches', 'etime_requests', 'staff_notices',
    'staff_consents', 'notices', 'pin_requests', 'app_settings']
  loop
    execute format('alter table public.%I alter column business_id set not null', t);
  end loop;
end $$;

-- Names / codes only need to be unique inside one business
alter table public.outlets drop constraint if exists outlets_name_key;
create unique index if not exists outlets_business_name on public.outlets (business_id, name);

alter table public.daily_punches drop constraint if exists daily_punches_pkey;
alter table public.daily_punches add primary key (business_id, empcode, day);

-- Job roles become free text (each business can have its own roles later)
alter table public.staff drop constraint if exists staff_designation_check;

-- Settings: one row per business
alter table public.app_settings drop constraint if exists app_settings_id_check;
alter table public.app_settings drop constraint if exists app_settings_pkey;
alter table public.app_settings alter column id drop default;
alter table public.app_settings alter column id drop not null;
create unique index if not exists app_settings_business on public.app_settings (business_id);

create or replace function public.new_business_settings() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.app_settings (business_id) values (new.id) on conflict do nothing;
  return new;
end $$;
drop trigger if exists new_business_settings on public.businesses;
create trigger new_business_settings after insert on public.businesses
  for each row execute function public.new_business_settings();
insert into public.app_settings (business_id)
select id from public.businesses b
 where not exists (select 1 from public.app_settings s where s.business_id = b.id);

-- ================= 3. Security rules: only your own business =================
create or replace function public.can_see_staff(sid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.staff s
                  where s.id = sid and s.business_id = public.my_business()
                    and (public.is_owner() or s.outlet_id = public.my_outlet()))
$$;

create or replace function public.my_outlet() returns uuid
language sql stable security definer set search_path = public as $$
  select outlet_id from public.app_users
   where email = public.my_email() and role = 'manager' and business_id = public.my_business()
$$;

drop policy if exists "own business" on public.businesses;
drop policy if exists "admin all" on public.businesses;
create policy "own business" on public.businesses for select to authenticated
  using (id = public.my_business() or public.is_platform_admin());
create policy "admin all" on public.businesses for all to authenticated
  using (public.is_platform_admin()) with check (public.is_platform_admin());

drop policy if exists "self" on public.platform_admins;
create policy "self" on public.platform_admins for select to authenticated
  using (email = public.my_email());

drop policy if exists "logins read" on public.app_users;
drop policy if exists "logins write" on public.app_users;
create policy "logins read" on public.app_users for select to authenticated
  using ((business_id = public.my_business() and (public.is_owner() or email = public.my_email()))
         or public.is_platform_admin());
create policy "logins write" on public.app_users for all to authenticated
  using ((business_id = public.my_business() and public.is_owner()) or public.is_platform_admin())
  with check ((business_id = public.my_business() and public.is_owner()) or public.is_platform_admin());

drop policy if exists "outlets read" on public.outlets;
drop policy if exists "outlets write" on public.outlets;
create policy "outlets read" on public.outlets for select to authenticated
  using (business_id = public.my_business() and (public.is_owner() or id = public.my_outlet()));
create policy "outlets write" on public.outlets for all to authenticated
  using (business_id = public.my_business() and public.is_owner())
  with check (business_id = public.my_business() and public.is_owner());

drop policy if exists "outlet access" on public.staff;
create policy "outlet access" on public.staff for all to authenticated
  using (business_id = public.my_business() and (public.is_owner() or outlet_id = public.my_outlet()))
  with check (business_id = public.my_business() and (public.is_owner() or outlet_id = public.my_outlet()));

do $$
declare t text;
begin
  foreach t in array array['payments', 'attendance_months', 'adjustments', 'salary_slips', 'salary_changes']
  loop
    execute format('drop policy if exists "outlet access" on public.%I', t);
    execute format(
      'create policy "outlet access" on public.%I for all to authenticated '
      'using (business_id = public.my_business() and public.can_see_staff(staff_id)) '
      'with check (business_id = public.my_business() and public.can_see_staff(staff_id))', t);
  end loop;
  -- owner can only READ these (the app / server writes them)
  foreach t in array array['staff_alerts', 'daily_punches', 'staff_notices', 'staff_consents', 'pin_requests']
  loop
    execute format('drop policy if exists "owner reads" on public.%I', t);
    execute format(
      'create policy "owner reads" on public.%I for select to authenticated '
      'using (business_id = public.my_business() and public.is_owner())', t);
  end loop;
end $$;

drop policy if exists "owner reads" on public.staff_locations;
drop policy if exists "owner deletes" on public.staff_locations;
create policy "owner reads" on public.staff_locations for select to authenticated
  using (business_id = public.my_business() and public.is_owner());
create policy "owner deletes" on public.staff_locations for delete to authenticated
  using (business_id = public.my_business() and public.is_owner());

drop policy if exists "owner access" on public.staff_dp;
create policy "owner access" on public.staff_dp for all to authenticated
  using (business_id = public.my_business() and public.is_owner())
  with check (business_id = public.my_business() and public.is_owner());

drop policy if exists "owner all" on public.notices;
create policy "owner all" on public.notices for all to authenticated
  using (business_id = public.my_business() and public.is_owner())
  with check (business_id = public.my_business() and public.is_owner());

drop policy if exists "owner only" on public.app_settings;
create policy "owner only" on public.app_settings for all to authenticated
  using (business_id = public.my_business() and public.is_owner())
  with check (business_id = public.my_business() and public.is_owner());

-- App updates: only UJRAT admins publish; everyone can read
drop policy if exists "owner writes" on public.app_versions;
create policy "owner writes" on public.app_versions for all to authenticated
  using (public.is_platform_admin()) with check (public.is_platform_admin());
drop policy if exists "owner reads releases" on storage.objects;
drop policy if exists "owner uploads releases" on storage.objects;
drop policy if exists "owner updates releases" on storage.objects;
drop policy if exists "owner deletes releases" on storage.objects;
create policy "owner reads releases" on storage.objects for select to authenticated
  using (bucket_id = 'releases' and public.is_platform_admin());
create policy "owner uploads releases" on storage.objects for insert to authenticated
  with check (bucket_id = 'releases' and public.is_platform_admin());
create policy "owner updates releases" on storage.objects for update to authenticated
  using (bucket_id = 'releases' and public.is_platform_admin());
create policy "owner deletes releases" on storage.objects for delete to authenticated
  using (bucket_id = 'releases' and public.is_platform_admin());

-- Staff photos (file name = staff id): only that staff member's business
drop policy if exists "auth staff photos access" on storage.objects;
create policy "auth staff photos access" on storage.objects for all to authenticated
  using (bucket_id = 'staff-photos' and exists (
           select 1 from public.staff s
            where s.id::text = split_part(storage.objects.name, '.', 1) and s.business_id = public.my_business()))
  with check (bucket_id = 'staff-photos' and exists (
           select 1 from public.staff s
            where s.id::text = split_part(storage.objects.name, '.', 1) and s.business_id = public.my_business()));
-- old slip-PDF folder (not used any more): only files inside your business folder
drop policy if exists "auth slips access" on storage.objects;
create policy "auth slips access" on storage.objects for all to authenticated
  using (bucket_id = 'salary-slips' and split_part(storage.objects.name, '/', 1) = public.my_business()::text)
  with check (bucket_id = 'salary-slips' and split_part(storage.objects.name, '/', 1) = public.my_business()::text);

-- ================= 4. Login, account and client management =================
-- First ever login of a brand-new UJRAT (no owners at all) becomes owner + UJRAT admin.
-- Client owners never "claim": their login is created by a UJRAT admin.
create or replace function public.claim_owner() returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if public.my_email() = '' then return false; end if;
  if exists (select 1 from public.app_users where role = 'owner') then return false; end if;
  insert into public.app_users (email, role, business_id)
  values (public.my_email(), 'owner', public.default_business())
  on conflict (email) do update set role = 'owner', outlet_id = null, business_id = public.default_business();
  insert into public.platform_admins (email) values (public.my_email()) on conflict do nothing;
  return true;
end $$;

-- Everything the app needs to know about the person who logged in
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
                                   'weekly_off', b.weekly_off, 'plan', b.plan, 'active', b.active));
end $$;
revoke all on function public.my_account() from public, anon;
grant execute on function public.my_account() to authenticated;

-- Owner changes their own business details
create or replace function public.update_my_business(p_name text, p_timezone text, p_currency text, p_weekly_off int[])
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'Write the business name'; end if;
  if not exists (select 1 from pg_timezone_names where name = p_timezone) then
    raise exception 'Unknown time zone %', p_timezone;
  end if;
  update public.businesses
     set name = trim(p_name), timezone = p_timezone, currency = upper(trim(p_currency)),
         weekly_off = coalesce(p_weekly_off, '{}')
   where id = public.my_business();
end $$;
revoke all on function public.update_my_business(text, text, text, int[]) from public, anon;
grant execute on function public.update_my_business(text, text, text, int[]) to authenticated;

-- UJRAT admin: list of client businesses
create or replace function public.admin_businesses() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_platform_admin() then raise exception 'Only UJRAT admins'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', b.id, 'name', b.name, 'timezone', b.timezone, 'currency', b.currency,
             'plan', b.plan, 'active', b.active, 'notes', b.notes, 'created_at', b.created_at,
             'staff', (select count(*) from public.staff s where s.business_id = b.id and s.active),
             'owners', (select coalesce(jsonb_agg(u.email order by u.email), '[]'::jsonb)
                          from public.app_users u where u.business_id = b.id and u.role = 'owner'))
           order by b.created_at)
      from public.businesses b), '[]'::jsonb);
end $$;

-- UJRAT admin: new client business + its owner login (owner then taps "Create password")
create or replace function public.admin_create_business(p_name text, p_owner_email text, p_timezone text,
                                                        p_currency text, p_plan text)
returns uuid language plpgsql security definer set search_path = public as $$
declare bid uuid; em text := lower(trim(p_owner_email));
begin
  if not public.is_platform_admin() then raise exception 'Only UJRAT admins'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'Write the business name'; end if;
  if em !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Owner email is not valid'; end if;
  if exists (select 1 from public.app_users where email = em) then
    raise exception 'This email already has a UJRAT login';
  end if;
  if not exists (select 1 from pg_timezone_names where name = p_timezone) then
    raise exception 'Unknown time zone %', p_timezone;
  end if;
  insert into public.businesses (name, timezone, currency, plan)
  values (trim(p_name), p_timezone, upper(trim(p_currency)), coalesce(p_plan, 'pro'))
  returning id into bid;
  insert into public.app_users (email, role, business_id) values (em, 'owner', bid);
  return bid;
end $$;

create or replace function public.admin_update_business(p_id uuid, p_name text, p_plan text,
                                                        p_active boolean, p_notes text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_platform_admin() then raise exception 'Only UJRAT admins'; end if;
  update public.businesses
     set name = coalesce(nullif(trim(p_name), ''), name), plan = coalesce(p_plan, plan),
         active = coalesce(p_active, active), notes = p_notes
   where id = p_id;
end $$;

create or replace function public.admin_add_owner(p_business uuid, p_email text)
returns void language plpgsql security definer set search_path = public as $$
declare em text := lower(trim(p_email));
begin
  if not public.is_platform_admin() then raise exception 'Only UJRAT admins'; end if;
  if em !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Email is not valid'; end if;
  if exists (select 1 from public.app_users where email = em) then
    raise exception 'This email already has a UJRAT login';
  end if;
  insert into public.app_users (email, role, business_id) values (em, 'owner', p_business);
end $$;

revoke all on function public.admin_businesses() from public, anon;
revoke all on function public.admin_create_business(text, text, text, text, text) from public, anon;
revoke all on function public.admin_update_business(uuid, text, text, boolean, text) from public, anon;
revoke all on function public.admin_add_owner(uuid, text) from public, anon;
grant execute on function public.admin_businesses() to authenticated;
grant execute on function public.admin_create_business(text, text, text, text, text) to authenticated;
grant execute on function public.admin_update_business(uuid, text, text, boolean, text) to authenticated;
grant execute on function public.admin_add_owner(uuid, text) to authenticated;

create or replace function public.all_empcodes() returns setof text
language sql stable security definer set search_path = public as $$
  select empcode from public.staff where empcode is not null and business_id = public.my_business()
$$;

-- ================= 5. Staff PIN / staff app =================
create or replace function public.set_staff_pin(p_staff uuid, p_phone text, p_pin text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare ph text := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
begin
  if not public.is_owner() then raise exception 'Only the owner can set staff PINs'; end if;
  if length(ph) <> 10 then raise exception 'Mobile number must have 10 digits'; end if;
  if coalesce(p_pin, '') !~ '^\d{4}$' then raise exception 'PIN must be 4 digits'; end if;
  if exists (select 1 from public.staff where phone = ph and id <> p_staff) then
    raise exception 'This mobile number is already used by another staff member';
  end if;
  update public.staff
     set phone = ph, pin_hash = crypt(p_pin, gen_salt('bf')), pin_tries = 0, pin_locked_until = null
   where id = p_staff and business_id = public.my_business();
  update public.pin_requests set done_at = now()
   where staff_id = p_staff and done_at is null and business_id = public.my_business();
end $$;

create or replace function public.remove_staff_pin(p_staff uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner can remove staff PINs'; end if;
  update public.staff
     set phone = null, pin_hash = null, pin_tries = 0, pin_locked_until = null,
         sharing = false, app_token_hash = null
   where id = p_staff and business_id = public.my_business();
end $$;

-- staff of a paused business cannot log in
create or replace function public.staff_pin_check(p_phone text, p_pin text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  ph text := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
  s public.staff%rowtype;
begin
  if length(ph) <> 10 then return jsonb_build_object('error', 'wrong'); end if;
  select * into s from public.staff where phone = ph;
  if not found or s.pin_hash is null then return jsonb_build_object('error', 'wrong'); end if;
  if not exists (select 1 from public.businesses where id = s.business_id and active) then
    return jsonb_build_object('error', 'wrong');
  end if;
  if s.pin_locked_until is not null and s.pin_locked_until > now() then
    return jsonb_build_object('error', 'locked');
  end if;
  if s.pin_hash <> crypt(coalesce(p_pin, ''), s.pin_hash) then
    update public.staff
       set pin_tries = case when pin_tries + 1 >= 5 then 0 else pin_tries + 1 end,
           pin_locked_until = case when pin_tries + 1 >= 5 then now() + interval '30 minutes' else null end
     where id = s.id;
    return jsonb_build_object('error', 'wrong');
  end if;
  update public.staff set pin_tries = 0, pin_locked_until = null where id = s.id;
  return jsonb_build_object('id', s.id);
end $$;
revoke all on function public.staff_pin_check(text, text) from public, anon, authenticated;

-- feature switches per business
drop function if exists public.feature_on(text);
create or replace function public.feature_on(p text, b uuid default null) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select case p
            when 'location' then location_enabled
            when 'outside' then location_enabled and outside_alerts
            when 'silent' then location_enabled and silent_alerts
          end from public.app_settings where business_id = coalesce(b, public.my_business())), false)
$$;

-- old staff app (no number): first business; new staff app sends the number
create or replace function public.staff_location_enabled() returns boolean
language sql stable security definer set search_path = public as $$
  select public.feature_on('location', public.default_business())
$$;
create or replace function public.staff_location_enabled(p_phone text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.feature_on('location', coalesce(
    (select business_id from public.staff
      where phone = right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10)),
    public.default_business()))
$$;
grant execute on function public.staff_location_enabled() to anon, authenticated;
grant execute on function public.staff_location_enabled(text) to anon, authenticated;

create or replace function public.staff_location_on(p_phone text, p_pin text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r jsonb; tok text; b uuid;
begin
  r := public.staff_pin_check(p_phone, p_pin);
  if r ? 'error' then return r; end if;
  select business_id into b from public.staff where id = (r ->> 'id')::uuid;
  if not public.feature_on('location', b) then return jsonb_build_object('error', 'disabled'); end if;
  tok := encode(gen_random_bytes(24), 'hex');
  update public.staff
     set sharing = true,
         location_consent_at = coalesce(location_consent_at, now()),
         app_token_hash = encode(digest(tok, 'sha256'), 'hex')
   where id = (r ->> 'id')::uuid;
  return jsonb_build_object('token', tok);
end $$;

create or replace function public.staff_ping(p_token text, p_lat double precision,
                                             p_lng double precision, p_acc real)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare s public.staff%rowtype;
begin
  select * into s from public.staff
   where app_token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex');
  if not found or not s.sharing then return 'stop'; end if;
  if not public.feature_on('location', s.business_id) then return 'stop'; end if;
  if p_lat is null or p_lng is null or abs(p_lat) > 90 or abs(p_lng) > 180 then return 'ok'; end if;
  if s.last_seen is not null and s.last_seen > now() - interval '60 seconds' then return 'ok'; end if;
  insert into public.staff_locations (staff_id, business_id, lat, lng, accuracy)
  values (s.id, s.business_id, p_lat, p_lng, p_acc);
  update public.staff
     set last_lat = p_lat, last_lng = p_lng, last_accuracy = p_acc, last_seen = now()
   where id = s.id;
  delete from public.staff_locations where staff_id = s.id and at < now() - interval '30 days';
  return 'ok';
end $$;

-- ================= 6. Shop hours in each business's own time zone =================
create or replace function public.shop_window(d date, o_open time, o_close time, tz text,
                                              out w_start timestamptz, out w_end timestamptz)
language sql immutable as $$
  select (d + o_open) at time zone tz,
         (d + o_close + case when o_close <= o_open then interval '1 day' else interval '0' end) at time zone tz
$$;

drop function if exists public.current_outside();
create or replace function public.current_outside(p_business uuid default null)
returns table (staff_id uuid, name text, outlet text, outside_since timestamptz,
               last_seen timestamptz, last_lat double precision, last_lng double precision)
language plpgsql stable security definer set search_path = public as $$
declare b uuid; tz text; today date;
begin
  if auth.uid() is not null then
    if not public.is_owner() then return; end if;
    b := public.my_business();
  else
    b := p_business;
  end if;
  if b is null or not public.feature_on('outside', b) then return; end if;
  tz := public.business_tz(b);
  today := (now() at time zone tz)::date;
  return query
  with s as (
    select st.id, st.name, o.name as oname, st.last_seen, st.last_lat, st.last_lng,
           o.fence_lat, o.fence_lng, o.fence_radius, w.w_start, w.w_end
      from staff st
      join outlets o on o.id = st.outlet_id
      cross join lateral (
        select * from public.shop_window(today, o.open_time, o.close_time, tz)
        union all
        select * from public.shop_window(today - 1, o.open_time, o.close_time, tz)
      ) w
     where st.business_id = b and st.active and st.sharing and o.fence_lat is not null
       and now() between w.w_start and w.w_end
  ),
  last_in as (
    select s.id, max(l.at) as at
      from s join staff_locations l on l.staff_id = s.id
     where l.at >= s.w_start
       and public.dist_m(l.lat, l.lng, s.fence_lat, s.fence_lng)
           - least(coalesce(l.accuracy, 0), 100) <= s.fence_radius
     group by s.id
  )
  select s.id, s.name, s.oname,
         (select min(l.at) from staff_locations l
           where l.staff_id = s.id
             and l.at >= greatest(s.w_start, coalesce(li.at, s.w_start))
             and (li.at is null or l.at > li.at)) as since,
         s.last_seen, s.last_lat, s.last_lng
    from s left join last_in li on li.id = s.id
   where s.last_seen >= s.w_start
     and public.dist_m(s.last_lat, s.last_lng, s.fence_lat, s.fence_lng) > s.fence_radius;
end $$;

drop function if exists public.current_silent(int);
create or replace function public.current_silent(p_min int, p_business uuid default null)
returns table (staff_id uuid, name text, outlet text, silent_since timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare b uuid; tz text; today date;
begin
  if auth.uid() is not null then
    if not public.is_owner() then return; end if;
    b := public.my_business();
  else
    b := p_business;
  end if;
  if b is null or not public.feature_on('silent', b) then return; end if;
  tz := public.business_tz(b);
  today := (now() at time zone tz)::date;
  return query
  select st.id, st.name, o.name,
         greatest(coalesce(st.last_seen, w.w_start), w.w_start)
    from staff st
    join outlets o on o.id = st.outlet_id
    cross join lateral (
      select * from public.shop_window(today, o.open_time, o.close_time, tz)
      union all
      select * from public.shop_window(today - 1, o.open_time, o.close_time, tz)
    ) w
   where st.business_id = b and st.active and st.sharing and o.fence_lat is not null
     and now() between w.w_start and w.w_end
     and now() - greatest(coalesce(st.last_seen, w.w_start), w.w_start) >= make_interval(mins => p_min);
end $$;

create or replace function public.time_at_shop(p_from date, p_to date)
returns table (day date, staff_id uuid, name text, outlet text,
               at_shop_min int, outside_min int, no_signal_min int, shop_min int)
language plpgsql stable security definer set search_path = public as $$
declare b uuid := public.my_business(); tz text;
begin
  if not public.is_owner() then return; end if;
  tz := public.business_tz(b);
  return query
  with base as (
    select d::date as day, st.id as sid, st.name as sname, o.name as oname,
           o.fence_lat, o.fence_lng, o.fence_radius,
           w.w_start, least(w.w_end, now()) as w_end
      from generate_series(p_from, p_to, interval '1 day') d
      cross join staff st
      join outlets o on o.id = st.outlet_id
      cross join lateral public.shop_window(d::date, o.open_time, o.close_time, tz) w
     where st.business_id = b and o.fence_lat is not null
       and (st.sharing or exists (select 1 from staff_locations x where x.staff_id = st.id))
       and w.w_start < now()
  ),
  pts as (
    select bb.day, bb.sid, l.at,
           public.dist_m(l.lat, l.lng, bb.fence_lat, bb.fence_lng)
             - least(coalesce(l.accuracy, 0), 100) <= bb.fence_radius as inside,
           lead(l.at) over (partition by bb.day, bb.sid order by l.at) as next_at,
           bb.w_start, bb.w_end
      from base bb
      join staff_locations l on l.staff_id = bb.sid
       and l.at >= bb.w_start - interval '10 minutes' and l.at < bb.w_end
  ),
  seg as (
    select p.day, p.sid, p.inside,
           greatest(0, extract(epoch from (
             least(coalesce(p.next_at, p.w_end), p.at + interval '10 minutes', p.w_end)
             - greatest(p.at, p.w_start))) / 60) as mins
      from pts p
  ),
  tot as (
    select seg.day, seg.sid,
           sum(case when seg.inside then seg.mins else 0 end) as ins,
           sum(case when seg.inside then 0 else seg.mins end) as outs
      from seg group by seg.day, seg.sid
  )
  select bb.day, bb.sid, bb.sname, bb.oname,
         round(coalesce(t.ins, 0))::int,
         round(coalesce(t.outs, 0))::int,
         greatest(0, round(extract(epoch from (bb.w_end - bb.w_start)) / 60
                           - coalesce(t.ins, 0) - coalesce(t.outs, 0)))::int,
         greatest(0, round(extract(epoch from (bb.w_end - bb.w_start)) / 60))::int
    from base bb join tot t on t.day = bb.day and t.sid = bb.sid
   where bb.w_end > bb.w_start
   order by bb.day, bb.oname, bb.sname;
end $$;

revoke all on function public.current_outside(uuid) from public, anon;
revoke all on function public.current_silent(int, uuid) from public, anon;
grant execute on function public.current_outside(uuid) to authenticated;
grant execute on function public.current_silent(int, uuid) to authenticated;

-- ================= 7. Phone alerts per business =================
drop function if exists public.send_alert(text, text, text);
create or replace function public.send_alert(p_business uuid, p_title text, p_msg text, p_tag text default 'warning')
returns void language plpgsql security definer set search_path = public as $$
declare t text;
begin
  select alert_topic into t from public.app_settings where business_id = p_business;
  if t is null or t = '' then return; end if;
  perform net.http_post(
    url := 'https://ntfy.sh',
    body := jsonb_build_object('topic', t, 'title', p_title, 'message', p_msg,
                               'priority', 4, 'tags', jsonb_build_array(p_tag)),
    headers := '{"Content-Type": "application/json"}'::jsonb);
end $$;
revoke all on function public.send_alert(uuid, text, text, text) from public, anon, authenticated;

create or replace function public.check_alerts()
returns void language plpgsql security definer set search_path = public as $$
declare s public.app_settings%rowtype; r record; m int;
begin
  for s in select st.* from public.app_settings st join public.businesses b on b.id = st.business_id
            where b.active and coalesce(st.alert_topic, '') <> '' loop
    for r in select * from public.current_outside(s.business_id) c
              where c.outside_since is not null
                and now() - c.outside_since >= make_interval(mins => s.alert_after_min) loop
      insert into public.staff_alerts (staff_id, business_id, kind, since)
      values (r.staff_id, s.business_id, 'outside', r.outside_since) on conflict do nothing;
      if found then
        m := floor(extract(epoch from (now() - r.outside_since)) / 60);
        perform public.send_alert(s.business_id, r.name || ' is outside the shop',
          r.name || ' (' || r.outlet || ') has been outside the shop for ' || m || ' min.', 'warning');
      end if;
    end loop;

    if s.silent_after_min > 0 and public.feature_on('silent', s.business_id) then
      for r in select * from public.current_silent(s.silent_after_min, s.business_id) loop
        insert into public.staff_alerts (staff_id, business_id, kind, since)
        values (r.staff_id, s.business_id, 'silent', r.silent_since) on conflict do nothing;
        if found then
          perform public.send_alert(s.business_id, 'No location from ' || r.name,
            r.name || ' (' || r.outlet || '): no location for ' || s.silent_after_min
            || '+ min. Phone off, GPS off or no internet?', 'grey_question');
        end if;
      end loop;
    end if;
  end loop;
  delete from public.staff_alerts where sent_at < now() - interval '60 days';
end $$;
revoke all on function public.check_alerts() from public, anon, authenticated;

create or replace function public.send_test_alert()
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  perform public.send_alert(public.my_business(), 'UJRAT test',
    'Alerts are working. You will get a pop-up like this when someone is outside the shop too long.',
    'white_check_mark');
end $$;

-- ================= 8. Live punches + attendance messages per business =================
drop function if exists public.punch_fetch();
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
            where b.active and st.punch_notices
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

drop function if exists public.punch_save_row(jsonb, date);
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
revoke all on function public.punch_save_row(jsonb, date, uuid) from public, anon, authenticated;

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
      select st.id, o.open_time, o.close_time, dd.d, p.status, p.in_time, p.out_time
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
  delete from public.staff_notices where created_at < now() - interval '30 days';
end $$;
revoke all on function public.punch_collect() from public, anon, authenticated;

create or replace function public.punch_check_now()
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  perform public.punch_fetch(public.my_business());
end $$;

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
    'open', (select to_char(open_time, 'HH24:MI') from public.outlets where id = s.outlet_id),
    'close', (select to_char(close_time, 'HH24:MI') from public.outlets where id = s.outlet_id));
end $$;

create or replace function public.post_notice(p_outlet uuid, p_title text, p_body text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare nid bigint; n int; b uuid := public.my_business();
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  if coalesce(trim(p_title), '') = '' then raise exception 'Write a title'; end if;
  if p_outlet is not null and not exists (select 1 from public.outlets where id = p_outlet and business_id = b) then
    raise exception 'Unknown outlet';
  end if;
  insert into public.notices (business_id, outlet_id, title, body)
  values (b, p_outlet, trim(p_title), nullif(trim(p_body), ''))
  returning id into nid;
  insert into public.staff_notices (staff_id, business_id, day, kind, title, body)
  select st.id, b, public.business_today(b), 'notice_' || nid,
         '📢 ' || trim(p_title), coalesce(nullif(trim(p_body), ''), trim(p_title))
    from public.staff st
   where st.business_id = b and st.active and st.pin_hash is not null
     and (p_outlet is null or st.outlet_id = p_outlet)
  on conflict do nothing;
  get diagnostics n = row_count;
  return jsonb_build_object('id', nid, 'sent', n);
end $$;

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
             where business_id = s.business_id
               and (outlet_id is null or outlet_id = s.outlet_id)
               and created_at > now() - interval '60 days'
             order by created_at desc limit 20) x), '[]'::jsonb);
end $$;

create or replace function public.staff_forgot_pin(p_phone text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  ph text := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
  s public.staff%rowtype;
begin
  if length(ph) <> 10 then return jsonb_build_object('ok', true); end if;
  select * into s from public.staff where phone = ph;
  if not found then return jsonb_build_object('ok', true); end if;
  if exists (select 1 from public.pin_requests
              where staff_id = s.id and done_at is null and asked_at > now() - interval '1 hour') then
    return jsonb_build_object('ok', true);
  end if;
  insert into public.pin_requests (staff_id, business_id) values (s.id, s.business_id);
  begin
    perform public.send_alert(s.business_id, 'PIN reset request',
      s.name || ' forgot the staff app PIN (' || ph || ')', 'key');
  exception when others then null;
  end;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.resolve_pin_request(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  update public.pin_requests set done_at = now()
   where id = p_id and done_at is null and business_id = public.my_business();
end $$;

-- Factory reset: ONLY your own business
create or replace function public.factory_reset(p_confirm text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n_staff int; n_pay int; b uuid := public.my_business();
begin
  if not public.is_owner() then raise exception 'Only the owner can do this'; end if;
  if p_confirm is distinct from 'DELETE ALL' then raise exception 'Confirmation text is wrong'; end if;
  select count(*) into n_staff from public.staff where business_id = b;
  select count(*) into n_pay from public.payments where business_id = b;
  delete from public.notices where business_id = b;
  delete from public.daily_punches where business_id = b;
  delete from public.payments where business_id = b;
  delete from public.adjustments where business_id = b;
  delete from public.attendance_months where business_id = b;
  delete from public.salary_slips where business_id = b;
  delete from public.salary_changes where business_id = b;
  delete from public.staff where business_id = b;   -- also removes photos, locations, alerts, messages
  return jsonb_build_object('staff', n_staff, 'payments', n_pay);
end $$;
revoke all on function public.factory_reset(text) from public, anon;
grant execute on function public.factory_reset(text) to authenticated;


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


-- UJRAT database update v21: settings for UJRAT itself (Google Maps key)
-- Run AFTER v20. Supabase > SQL Editor > New query > paste > Run. Safe to run again.
create table if not exists public.platform_settings (
  key text primary key,
  value text,
  updated_at timestamptz not null default now()
);
alter table public.platform_settings enable row level security;
-- every logged-in owner needs the map key to show maps; only UJRAT admins change it
drop policy if exists "logged in read" on public.platform_settings;
create policy "logged in read" on public.platform_settings for select to authenticated using (true);
drop policy if exists "admin write" on public.platform_settings;
create policy "admin write" on public.platform_settings for all to authenticated
  using (public.is_platform_admin()) with check (public.is_platform_admin());
grant select, insert, update, delete on public.platform_settings to authenticated;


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


-- UJRAT database update v23: LITE and PRO plans
-- Run AFTER v22. Supabase > SQL Editor > New query > paste > Run. Safe to run again.
--
--   LITE: up to 15 active staff, 1 outlet, phone punch only (no biometric machine)
--   PRO : no limits, biometric machine / phone / both
--   LIVE STAFF LOCATION (staff map, time at shop, outside / no-location alerts) is switched on
--   per client by a UJRAT admin only (Clients > edit), on any plan. Off for new clients.
--   A UJRAT admin can also give any client its own staff limit (Clients > edit > Staff limit).

alter table public.businesses add column if not exists max_staff int;
alter table public.businesses add column if not exists location_allowed boolean not null default false;
-- clients already using live location keep it (runs only the first time)
do $$ begin
  if not exists (select 1 from public.platform_settings where key = 'v23_location_done') then
    update public.businesses set location_allowed = true
     where id in (select business_id from public.app_settings where location_enabled);
    insert into public.platform_settings (key, value) values ('v23_location_done', 'yes');
  end if;
end $$;
alter table public.businesses drop constraint if exists businesses_max_staff_check;
alter table public.businesses add constraint businesses_max_staff_check check (max_staff is null or max_staff > 0);

-- the staff limit of a business (null = no limit)
create or replace function public.plan_staff_limit(b uuid) returns int
language sql stable security definer set search_path = public as $$
  select coalesce(max_staff, case plan when 'lite' then 15 end) from public.businesses where id = b
$$;
create or replace function public.plan_outlet_limit(b uuid) returns int
language sql stable security definer set search_path = public as $$
  select case plan when 'lite' then 1 end from public.businesses where id = b
$$;
create or replace function public.is_lite(b uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select plan = 'lite' from public.businesses where id = b), false)
$$;

-- 1. staff limit (adding staff, or making a left / inactive person active again)
create or replace function public.check_staff_limit() returns trigger
language plpgsql security definer set search_path = public as $$
declare lim int; n int; b uuid := coalesce(new.business_id, public.my_business());
begin
  if not new.active then return new; end if;
  if tg_op = 'UPDATE' and old.active and old.business_id is not distinct from new.business_id then return new; end if;
  lim := public.plan_staff_limit(b);
  if lim is null then return new; end if;
  select count(*) into n from public.staff where business_id = b and active and id <> new.id;
  if n >= lim then
    raise exception 'Your UJRAT plan allows up to % active staff. Mark someone as Left, or ask UJRAT to upgrade to Pro.', lim;
  end if;
  return new;
end $$;
drop trigger if exists zz_staff_limit on public.staff;
create trigger zz_staff_limit before insert or update of active, business_id on public.staff
  for each row execute function public.check_staff_limit();

-- 2. outlet limit
create or replace function public.check_outlet_limit() returns trigger
language plpgsql security definer set search_path = public as $$
declare lim int; n int; b uuid := coalesce(new.business_id, public.my_business());
begin
  lim := public.plan_outlet_limit(b);
  if lim is null then return new; end if;
  select count(*) into n from public.outlets where business_id = b;
  if n >= lim then
    raise exception 'Your UJRAT plan allows up to % outlets. Ask UJRAT to upgrade to Pro.', lim;
  end if;
  return new;
end $$;
drop trigger if exists zz_outlet_limit on public.outlets;
create trigger zz_outlet_limit before insert on public.outlets
  for each row execute function public.check_outlet_limit();

-- 3. Lite = phone punch only; live location only when a UJRAT admin allows it
create or replace function public.location_allowed(b uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select location_allowed from public.businesses where id = b), false)
$$;
create or replace function public.plan_settings() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if public.is_lite(new.business_id) then
    new.attendance_mode := 'phone';
  end if;
  if not public.location_allowed(new.business_id) then
    new.location_enabled := false;
    new.outside_alerts := false;
    new.silent_alerts := false;
  end if;
  return new;
end $$;
drop trigger if exists zz_plan_settings on public.app_settings;
create trigger zz_plan_settings before insert or update on public.app_settings
  for each row execute function public.plan_settings();

-- when a client moves to Lite, switch their settings right away
create or replace function public.plan_changed() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.plan is distinct from old.plan or new.location_allowed is distinct from old.location_allowed then
    update public.app_settings set attendance_mode = attendance_mode where business_id = new.id;
  end if;
  return new;
end $$;
drop trigger if exists zz_plan_changed on public.businesses;
create trigger zz_plan_changed after update of plan, location_allowed on public.businesses
  for each row execute function public.plan_changed();

-- apply to existing clients
update public.app_settings set attendance_mode = attendance_mode;

-- feature switches also respect the plan
create or replace function public.feature_on(p text, b uuid default null) returns boolean
language sql stable security definer set search_path = public as $$
  select public.location_allowed(coalesce(b, public.my_business())) and coalesce((select case p
            when 'location' then location_enabled
            when 'outside' then location_enabled and outside_alerts
            when 'silent' then location_enabled and silent_alerts
          end from public.app_settings where business_id = coalesce(b, public.my_business())), false)
$$;

-- app: plan + limits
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
                                   'location_allowed', b.location_allowed,
                                   'staff_limit', public.plan_staff_limit(b.id),
                                   'outlet_limit', public.plan_outlet_limit(b.id),
                                   'staff_count', (select count(*) from public.staff s
                                                    where s.business_id = b.id and s.active)));
end $$;
revoke all on function public.my_account() from public, anon;
grant execute on function public.my_account() to authenticated;

create or replace function public.admin_businesses() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_platform_admin() then raise exception 'Only UJRAT admins'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', b.id, 'name', b.name, 'timezone', b.timezone, 'currency', b.currency,
             'plan', b.plan, 'active', b.active, 'notes', b.notes, 'created_at', b.created_at,
             'max_staff', b.max_staff, 'location_allowed', b.location_allowed, 'staff_limit', public.plan_staff_limit(b.id),
             'staff', (select count(*) from public.staff s where s.business_id = b.id and s.active),
             'owners', (select coalesce(jsonb_agg(u.email order by u.email), '[]'::jsonb)
                          from public.app_users u where u.business_id = b.id and u.role = 'owner'))
           order by b.created_at)
      from public.businesses b), '[]'::jsonb);
end $$;
revoke all on function public.admin_businesses() from public, anon;
grant execute on function public.admin_businesses() to authenticated;

-- edit a client: own staff limit (0 or empty = plan default) + live location on/off
drop function if exists public.admin_update_business(uuid, text, text, boolean, text, int);
create or replace function public.admin_update_business(p_id uuid, p_name text, p_plan text,
                                                        p_active boolean, p_notes text, p_max_staff int,
                                                        p_location boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_platform_admin() then raise exception 'Only UJRAT admins'; end if;
  update public.businesses
     set name = coalesce(nullif(trim(p_name), ''), name), plan = coalesce(p_plan, plan),
         active = coalesce(p_active, active), notes = p_notes,
         max_staff = nullif(p_max_staff, 0),
         location_allowed = coalesce(p_location, location_allowed)
   where id = p_id;
end $$;
revoke all on function public.admin_update_business(uuid, text, text, boolean, text, int, boolean) from public, anon;
grant execute on function public.admin_update_business(uuid, text, text, boolean, text, int, boolean) to authenticated;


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


-- UJRAT database update v27: OWNER ALERT when staff log out or turn location off
-- Run AFTER v26. Supabase > SQL Editor > New query > paste > Run. Safe to run again.

create table if not exists public.staff_events (
  id bigserial primary key,
  business_id uuid not null references public.businesses(id) on delete cascade,
  staff_id uuid not null references public.staff(id) on delete cascade,
  at timestamptz not null default now(),
  kind text not null check (kind in ('logout', 'location_off', 'perm_off')),
  resolved_at timestamptz,          -- staff logged in again / location back on
  seen boolean not null default false -- owner tapped OK
);
create index if not exists staff_events_business_at on public.staff_events (business_id, at desc);
create index if not exists staff_events_staff on public.staff_events (staff_id, kind) where resolved_at is null;
alter table public.staff_events enable row level security;
drop policy if exists "owner reads" on public.staff_events;
create policy "owner reads" on public.staff_events for select to authenticated
  using (business_id = public.my_business() and public.is_owner());

-- Staff app reports: logout / location_off / perm_off, and login / location_on (which clear them)
create or replace function public.staff_event(p_phone text, p_pin text, p_kind text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  r jsonb;
  s public.staff%rowtype;
begin
  r := public.staff_pin_check(p_phone, p_pin);
  if r ? 'error' then return r; end if;
  select * into s from public.staff where id = (r ->> 'id')::uuid;
  if p_kind = 'login' then
    update public.staff_events set resolved_at = now()
     where staff_id = s.id and resolved_at is null and kind in ('logout', 'perm_off');
  elsif p_kind = 'location_on' then
    update public.staff_events set resolved_at = now()
     where staff_id = s.id and resolved_at is null and kind in ('location_off', 'perm_off');
  elsif p_kind in ('logout', 'location_off', 'perm_off') then
    -- one open alert of each kind per person
    if not exists (select 1 from public.staff_events
                    where staff_id = s.id and kind = p_kind and resolved_at is null
                      and at > now() - interval '12 hours') then
      insert into public.staff_events (business_id, staff_id, kind) values (s.business_id, s.id, p_kind);
    end if;
  else
    return jsonb_build_object('error', 'bad');
  end if;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.staff_event(text, text, text) from public;
grant execute on function public.staff_event(text, text, text) to anon, authenticated;

-- Owner Home: alerts of the last 24 hours not yet tapped OK
create or replace function public.owner_staff_events() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', e.id, 'name', st.name, 'outlet', o.name, 'phone', st.phone,
                                        'kind', e.kind, 'at', e.at, 'resolved_at', e.resolved_at)
                     order by e.at desc)
      from public.staff_events e
      join public.staff st on st.id = e.staff_id
      left join public.outlets o on o.id = st.outlet_id
     where e.business_id = public.my_business() and not e.seen and e.at > now() - interval '24 hours'
  ), '[]'::jsonb);
end $$;
revoke all on function public.owner_staff_events() from public, anon;
grant execute on function public.owner_staff_events() to authenticated;

create or replace function public.owner_staff_events_seen(p_ids bigint[]) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  update public.staff_events set seen = true where business_id = public.my_business() and id = any (p_ids);
end $$;
revoke all on function public.owner_staff_events_seen(bigint[]) from public, anon;
grant execute on function public.owner_staff_events_seen(bigint[]) to authenticated;


-- UJRAT database update v28: NEW PHONE NEEDS OWNER APPROVAL
-- Each staff member can use UJRAT Staff on ONE approved phone. A login on any other phone
-- waits until the owner approves it (Home screen). Approving a new phone switches the old one off.
-- Switch: Settings > "New phones need my approval" (off until you turn it on).
-- Run AFTER v27. Supabase > SQL Editor > New query > paste > Run. Safe to run again.

alter table public.app_settings add column if not exists device_approval boolean not null default false;
alter table public.staff add column if not exists device_id text;
alter table public.staff add column if not exists device_model text;
alter table public.staff add column if not exists device_approved_at timestamptz;

create table if not exists public.staff_device_requests (
  id bigserial primary key,
  business_id uuid not null references public.businesses(id) on delete cascade,
  staff_id uuid not null references public.staff(id) on delete cascade,
  device_id text not null,
  device_model text,
  asked_at timestamptz not null default now(),
  unique (staff_id, device_id)
);
alter table public.staff_device_requests enable row level security;
drop policy if exists "owner reads" on public.staff_device_requests;
create policy "owner reads" on public.staff_device_requests for select to authenticated
  using (business_id = public.my_business() and public.is_owner());

-- Is this phone allowed for this staff member?
create or replace function public.device_ok(p_staff uuid, p_device text) returns boolean
language sql stable security definer set search_path = public as $$
  select not coalesce((select a.device_approval from public.app_settings a
                        join public.staff s on s.business_id = a.business_id where s.id = p_staff), false)
      or exists (select 1 from public.staff where id = p_staff and device_id is not null
                    and device_id = coalesce(p_device, ''))
$$;
revoke all on function public.device_ok(uuid, text) from public, anon, authenticated;

-- Staff app, after the PIN: {ok} or {pending}
create or replace function public.staff_device_check(p_phone text, p_pin text, p_device text, p_model text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r jsonb; s public.staff%rowtype;
begin
  r := public.staff_pin_check(p_phone, p_pin);
  if r ? 'error' then return r; end if;
  select * into s from public.staff where id = (r ->> 'id')::uuid;
  if coalesce(p_device, '') = '' then return jsonb_build_object('error', 'bad'); end if;
  -- approval switched off: remember the phone in use, so turning approval on later
  -- locks every staff member to the phone they already use (no mass approvals needed)
  if not coalesce((select device_approval from public.app_settings where business_id = s.business_id), false) then
    if s.device_id is distinct from p_device then
      update public.staff set device_id = p_device, device_model = left(p_model, 80), device_approved_at = now()
       where id = s.id;
    end if;
    return jsonb_build_object('ok', true);
  end if;
  if public.device_ok(s.id, p_device) then
    if s.device_id = p_device and p_model is not null and s.device_model is distinct from p_model then
      update public.staff set device_model = p_model where id = s.id;
    end if;
    return jsonb_build_object('ok', true);
  end if;
  insert into public.staff_device_requests (business_id, staff_id, device_id, device_model)
  values (s.business_id, s.id, p_device, left(p_model, 80))
  on conflict (staff_id, device_id) do update set device_model = excluded.device_model;
  return jsonb_build_object('pending', true, 'has_phone', s.device_id is not null);
end $$;
revoke all on function public.staff_device_check(text, text, text, text) from public;
grant execute on function public.staff_device_check(text, text, text, text) to anon, authenticated;

-- ---------- owner ----------
create or replace function public.device_requests() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', q.id, 'staff_id', st.id, 'name', st.name, 'outlet', o.name,
                                        'model', q.device_model, 'asked_at', q.asked_at,
                                        'old_model', st.device_model, 'has_phone', st.device_id is not null)
                     order by q.asked_at desc)
      from public.staff_device_requests q
      join public.staff st on st.id = q.staff_id
      left join public.outlets o on o.id = st.outlet_id
     where q.business_id = public.my_business() and st.active
       and q.asked_at > now() - interval '14 days'
  ), '[]'::jsonb);
end $$;
revoke all on function public.device_requests() from public, anon;
grant execute on function public.device_requests() to authenticated;

-- approve (p_ok) or reject; p_id null = all waiting requests (approve all)
create or replace function public.answer_device_request(p_id bigint, p_ok boolean)
returns void language plpgsql security definer set search_path = public as $$
declare q public.staff_device_requests%rowtype;
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  for q in select * from public.staff_device_requests
            where business_id = public.my_business() and (p_id is null or id = p_id)
            order by asked_at loop
    if p_ok then
      -- one phone per person: the old phone stops sharing location
      update public.staff
         set device_id = q.device_id, device_model = q.device_model, device_approved_at = now(),
             app_token_hash = case when device_id is distinct from q.device_id then null else app_token_hash end
       where id = q.staff_id;
      delete from public.staff_device_requests where staff_id = q.staff_id;
    else
      delete from public.staff_device_requests where id = q.id;
    end if;
  end loop;
end $$;
revoke all on function public.answer_device_request(bigint, boolean) from public, anon;
grant execute on function public.answer_device_request(bigint, boolean) to authenticated;

-- Staff page: "Remove phone" (the next login on any phone needs approval again)
create or replace function public.remove_staff_device(p_staff uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  update public.staff set device_id = null, device_model = null, device_approved_at = null, app_token_hash = null
   where id = p_staff and business_id = public.my_business();
end $$;
revoke all on function public.remove_staff_device(uuid) from public, anon;
grant execute on function public.remove_staff_device(uuid) to authenticated;

-- ---------- punch + location only from the approved phone ----------
drop function if exists public.staff_punch(text, text, text, double precision, double precision, real, boolean, text);
create or replace function public.staff_punch(p_phone text, p_pin text, p_kind text, p_lat double precision,
                                              p_lng double precision, p_acc real, p_mocked boolean, p_selfie text,
                                              p_device text default null)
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
  if not public.device_ok(s.id, p_device) then return jsonb_build_object('error', 'device'); end if;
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
revoke all on function public.staff_punch(text, text, text, double precision, double precision, real, boolean, text, text) from public;
grant execute on function public.staff_punch(text, text, text, double precision, double precision, real, boolean, text, text) to anon, authenticated;

drop function if exists public.staff_location_on(text, text);
create or replace function public.staff_location_on(p_phone text, p_pin text, p_device text default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r jsonb; tok text; b uuid;
begin
  r := public.staff_pin_check(p_phone, p_pin);
  if r ? 'error' then return r; end if;
  select business_id into b from public.staff where id = (r ->> 'id')::uuid;
  if not public.device_ok((r ->> 'id')::uuid, p_device) then return jsonb_build_object('error', 'device'); end if;
  if not public.feature_on('location', b) then return jsonb_build_object('error', 'disabled'); end if;
  tok := encode(gen_random_bytes(24), 'hex');
  update public.staff
     set sharing = true,
         location_consent_at = coalesce(location_consent_at, now()),
         app_token_hash = encode(digest(tok, 'sha256'), 'hex')
   where id = (r ->> 'id')::uuid;
  return jsonb_build_object('token', tok);
end $$;
revoke all on function public.staff_location_on(text, text, text) from public;
grant execute on function public.staff_location_on(text, text, text) to anon, authenticated;


-- UJRAT database update v29: FREE TRIAL + PAID-UNTIL DATE for clients
-- New clients get a 7-day free trial. When the trial (or a paid period) ends, the owner app shows
-- "Your trial has ended - buy Lite / Pro" and staff cannot log in. Data is kept, nothing is deleted.
-- UJRAT admin: Clients > edit > Subscription: +7 days trial, Paid 1 month / 3 months / 1 year, No end date.
-- Existing businesses (yours included) have no end date: nothing changes for them.
-- Run AFTER v28. Supabase > SQL Editor > New query > paste > Run. Safe to run again.

alter table public.businesses add column if not exists valid_until date;      -- last day it works; null = no end
alter table public.businesses add column if not exists is_trial boolean not null default false;

-- Can this business use UJRAT today?
create or replace function public.business_usable(b uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select active and (valid_until is null or valid_until >= public.business_today(id))
                     from public.businesses where id = b), false)
$$;

create or replace function public.is_owner() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.app_users u
                  where u.email = public.my_email() and u.role = 'owner' and public.business_usable(u.business_id))
$$;

create or replace function public.my_business() returns uuid
language sql stable security definer set search_path = public as $$
  select u.business_id from public.app_users u
   where u.email = public.my_email() and public.business_usable(u.business_id)
$$;

create or replace function public.staff_pin_check(p_phone text, p_pin text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  ph text := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
  s public.staff%rowtype;
begin
  if length(ph) <> 10 then return jsonb_build_object('error', 'wrong'); end if;
  select * into s from public.staff where phone = ph;
  if not found or s.pin_hash is null then return jsonb_build_object('error', 'wrong'); end if;
  if not public.business_usable(s.business_id) then
    return jsonb_build_object('error', 'expired');
  end if;
  if s.pin_locked_until is not null and s.pin_locked_until > now() then
    return jsonb_build_object('error', 'locked');
  end if;
  if s.pin_hash <> crypt(coalesce(p_pin, ''), s.pin_hash) then
    update public.staff
       set pin_tries = case when pin_tries + 1 >= 5 then 0 else pin_tries + 1 end,
           pin_locked_until = case when pin_tries + 1 >= 5 then now() + interval '30 minutes' else null end
     where id = s.id;
    return jsonb_build_object('error', 'wrong');
  end if;
  update public.staff set pin_tries = 0, pin_locked_until = null where id = s.id;
  return jsonb_build_object('id', s.id);
end $$;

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
                                   'valid_until', b.valid_until, 'is_trial', b.is_trial,
                                   'days_left', case when b.valid_until is null then null else b.valid_until - public.business_today(b.id) end,
                                   'expired', not public.business_usable(b.id),
                                   'location_allowed', b.location_allowed,
                                   'staff_limit', public.plan_staff_limit(b.id),
                                   'outlet_limit', public.plan_outlet_limit(b.id),
                                   'staff_count', (select count(*) from public.staff s
                                                    where s.business_id = b.id and s.active)));
end $$;
revoke all on function public.my_account() from public, anon;
grant execute on function public.my_account() to authenticated;

create or replace function public.admin_businesses() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_platform_admin() then raise exception 'Only UJRAT admins'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', b.id, 'name', b.name, 'timezone', b.timezone, 'currency', b.currency,
             'plan', b.plan, 'active', b.active, 'notes', b.notes, 'created_at', b.created_at,
             'max_staff', b.max_staff, 'valid_until', b.valid_until, 'is_trial', b.is_trial,
             'days_left', case when b.valid_until is null then null else b.valid_until - public.business_today(b.id) end, 'location_allowed', b.location_allowed, 'staff_limit', public.plan_staff_limit(b.id),
             'staff', (select count(*) from public.staff s where s.business_id = b.id and s.active),
             'owners', (select coalesce(jsonb_agg(u.email order by u.email), '[]'::jsonb)
                          from public.app_users u where u.business_id = b.id and u.role = 'owner'))
           order by b.created_at)
      from public.businesses b), '[]'::jsonb);
end $$;
revoke all on function public.admin_businesses() from public, anon;
grant execute on function public.admin_businesses() to authenticated;

drop function if exists public.admin_create_business(text, text, text, text, text);
create or replace function public.admin_create_business(p_name text, p_owner_email text, p_timezone text,
                                                        p_currency text, p_plan text,
                                                        p_trial_days int default 7)
returns uuid language plpgsql security definer set search_path = public as $$
declare bid uuid; em text := lower(trim(p_owner_email));
begin
  if not public.is_platform_admin() then raise exception 'Only UJRAT admins'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'Write the business name'; end if;
  if em !~ '^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$' then raise exception 'Owner email is not valid'; end if;
  if exists (select 1 from public.app_users where email = em) then
    raise exception 'This email already has a UJRAT login';
  end if;
  if not exists (select 1 from pg_timezone_names where name = p_timezone) then
    raise exception 'Unknown time zone %', p_timezone;
  end if;
  insert into public.businesses (name, timezone, currency, plan, valid_until, is_trial)
  values (trim(p_name), p_timezone, upper(trim(p_currency)), coalesce(p_plan, 'pro'),
          case when coalesce(p_trial_days, 0) > 0 then (now() at time zone p_timezone)::date + p_trial_days end,
          coalesce(p_trial_days, 0) > 0)
  returning id into bid;
  insert into public.app_users (email, role, business_id) values (em, 'owner', bid);
  return bid;
end $$;
revoke all on function public.admin_create_business(text, text, text, text, text, int) from public, anon;
grant execute on function public.admin_create_business(text, text, text, text, text, int) to authenticated;

-- Clients > Subscription buttons: p_until null = no end date
create or replace function public.admin_set_validity(p_id uuid, p_until date, p_trial boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_platform_admin() then raise exception 'Only UJRAT admins'; end if;
  update public.businesses set valid_until = p_until, is_trial = coalesce(p_trial, false) where id = p_id;
end $$;
revoke all on function public.admin_set_validity(uuid, date, boolean) from public, anon;
grant execute on function public.admin_set_validity(uuid, date, boolean) to authenticated;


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


-- UJRAT database update v31: a NOTE for each staff member
-- (shown on the staff page; can also come from the Excel import)
-- Run AFTER v30. Supabase > SQL Editor > New query > paste > Run. Safe to run again.
alter table public.staff add column if not exists note text;
