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
