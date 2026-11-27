-- UJRAT update 10: staff live location (Android staff app, with consent)
-- Run AFTER schema_v8.sql and schema_v9.sql. Supabase > SQL Editor > New query > paste > Run.
-- Safe to run again.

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
