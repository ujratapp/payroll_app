-- UJRAT database update v31: a NOTE for each staff member
-- (shown on the staff page; can also come from the Excel import)
-- Run AFTER v30. Supabase > SQL Editor > New query > paste > Run. Safe to run again.
alter table public.staff add column if not exists note text;
