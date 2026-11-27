-- UJRAT update 14: app self-update (version list + download folder)
-- Run AFTER v13. Supabase > SQL Editor > New query > paste > Run. Safe to run again.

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
