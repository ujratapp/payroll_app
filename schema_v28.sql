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
