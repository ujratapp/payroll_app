-- Payroll app update 3: Local / Outer staff, paid leave on slips
-- Paste into Supabase > SQL Editor > New query, then click Run. Safe to run again.

-- Staff type. Local staff get 2 paid leaves a month; Outer staff get none.
alter table public.staff
  add column if not exists category text not null default 'Outer'
  check (category in ('Local','Outer'));

-- Salary slips: days actually worked and paid leave added
alter table public.salary_slips
  add column if not exists actual_days numeric(5,1),
  add column if not exists paid_leave numeric(5,1) not null default 0,
  add column if not exists adjustment_note text,
  add column if not exists updated_at timestamptz default now();
