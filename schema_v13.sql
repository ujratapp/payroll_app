-- UJRAT update 13: absent / punch dates from the machine, and the Local staff leave account
-- Run AFTER v12. Supabase > SQL Editor > New query > paste > Run. Safe to run again.

-- ---------- Punch details (absent / 1 punch / 2+ punches dates) and leave account ----------
alter table public.attendance_months
  add column if not exists single_days int[],
  add column if not exists full_days int[],
  add column if not exists absent_days int[];

alter table public.salary_slips
  add column if not exists leave_before numeric(6,2) not null default 0,
  add column if not exists leave_earned numeric(6,2) not null default 0,
  add column if not exists leave_used numeric(6,2) not null default 0,
  add column if not exists leave_balance numeric(6,2) not null default 0;
