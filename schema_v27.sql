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
