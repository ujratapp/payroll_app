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
