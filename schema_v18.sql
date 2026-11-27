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
