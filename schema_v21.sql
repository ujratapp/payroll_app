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
