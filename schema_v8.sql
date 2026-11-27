-- UJRAT update 8: outlet managers (each manager sees only their own outlet)
-- Paste into Supabase > SQL Editor > New query, then click Run. Safe to run again.
-- After this, everyone who can log in today is an "Owner" and sees everything, like before.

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

-- Check: you should see your own email(s) here as owner
select email, role from public.app_users order by email;
