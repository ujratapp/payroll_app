-- Payroll app update 7: increments can start on an exact date (e.g. 12th of the month)
-- Run AFTER schema_v6.sql. Paste into Supabase > SQL Editor > New query, then click Run.

alter table public.salary_changes add column if not exists effective_date date;
update public.salary_changes set effective_date = effective_month where effective_date is null;
