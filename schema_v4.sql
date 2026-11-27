-- Payroll app update 4: staff photos
-- Paste into Supabase > SQL Editor > New query, then click Run. Safe to run again.

alter table public.staff add column if not exists photo_path text;

-- Private storage folder for staff photos (only logged-in users can see them)
insert into storage.buckets (id, name, public)
values ('staff-photos', 'staff-photos', false)
on conflict (id) do nothing;

drop policy if exists "auth staff photos access" on storage.objects;
create policy "auth staff photos access" on storage.objects
  for all to authenticated
  using (bucket_id = 'staff-photos')
  with check (bucket_id = 'staff-photos');
