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
