-- Payroll app update 5: how each outlet gets its days
-- 'machine' = days come from the biometric PDF, 'manual' = days typed by hand
-- Paste into Supabase > SQL Editor > New query, then click Run. Safe to run again.

alter table public.outlets
  add column if not exists attendance_mode text not null default 'machine'
  check (attendance_mode in ('machine','manual'));

-- Kondhwa and Camp: biometric not set up yet, so days are typed by hand
update public.outlets set attendance_mode = 'manual' where name in ('Kondhwa', 'Camp');

-- When their machine starts working later, run this instead:
-- update public.outlets set attendance_mode = 'machine' where name in ('Kondhwa', 'Camp');

select name, attendance_mode from public.outlets order by sort_order;
