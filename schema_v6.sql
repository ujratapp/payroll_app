-- Payroll app update 6: increments with a start month (back date or future)
-- Paste into Supabase > SQL Editor > New query, then click Run. Safe to run again.

create table if not exists public.salary_changes (
  id uuid primary key default gen_random_uuid(),
  staff_id uuid not null references public.staff(id) on delete cascade,
  effective_month date not null,          -- 1st of the month the new salary starts
  old_salary numeric(12,2) not null,
  new_salary numeric(12,2) not null,
  arrears numeric(12,2) not null default 0,
  entered_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists salary_changes_staff_idx on public.salary_changes (staff_id, effective_month);

alter table public.salary_changes enable row level security;
drop policy if exists "auth full access" on public.salary_changes;
create policy "auth full access" on public.salary_changes
  for all to authenticated using (true) with check (true);
