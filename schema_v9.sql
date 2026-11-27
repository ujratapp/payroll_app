-- UJRAT update 9: staff app (staff see their own salary with mobile number + 4-digit PIN)
-- Run AFTER schema_v8.sql. Paste into Supabase > SQL Editor > New query, then click Run.
-- Safe to run again.

-- ---------- Staff app: mobile number + 4-digit PIN ----------
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

alter table public.staff
  add column if not exists phone text,
  add column if not exists pin_hash text,
  add column if not exists pin_tries int not null default 0,
  add column if not exists pin_locked_until timestamptz;
create unique index if not exists staff_phone_uniq on public.staff (phone) where phone is not null;

-- Owner sets or changes a staff member's mobile + PIN (the PIN is stored scrambled)
create or replace function public.set_staff_pin(p_staff uuid, p_phone text, p_pin text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare ph text := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
begin
  if not public.is_owner() then raise exception 'Only the owner can set staff PINs'; end if;
  if length(ph) <> 10 then raise exception 'Mobile number must have 10 digits'; end if;
  if coalesce(p_pin, '') !~ '^\d{4}$' then raise exception 'PIN must be 4 digits'; end if;
  update public.staff
     set phone = ph, pin_hash = crypt(p_pin, gen_salt('bf')),
         pin_tries = 0, pin_locked_until = null
   where id = p_staff;
end $$;

create or replace function public.remove_staff_pin(p_staff uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner can remove staff PINs'; end if;
  update public.staff set phone = null, pin_hash = null, pin_tries = 0, pin_locked_until = null
   where id = p_staff;
end $$;

-- What a staff member sees after typing mobile + PIN: only their own money.
-- 5 wrong PINs in a row = locked for 30 minutes.
create or replace function public.staff_view(p_phone text, p_pin text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  ph text := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
  s public.staff%rowtype;
  last_month date;
  last_close numeric;
  bal numeric;
  since date;
begin
  if length(ph) <> 10 then return jsonb_build_object('error', 'wrong'); end if;
  select * into s from public.staff where phone = ph;
  if not found or s.pin_hash is null then return jsonb_build_object('error', 'wrong'); end if;

  if s.pin_locked_until is not null and s.pin_locked_until > now() then
    return jsonb_build_object('error', 'locked',
      'minutes', ceil(extract(epoch from (s.pin_locked_until - now())) / 60));
  end if;

  if s.pin_hash <> crypt(coalesce(p_pin, ''), s.pin_hash) then
    update public.staff
       set pin_tries = case when pin_tries + 1 >= 5 then 0 else pin_tries + 1 end,
           pin_locked_until = case when pin_tries + 1 >= 5 then now() + interval '30 minutes'
                                   else null end
     where id = s.id;
    return jsonb_build_object('error', 'wrong');
  end if;

  update public.staff set pin_tries = 0, pin_locked_until = null where id = s.id;

  -- Balance today = last saved salary's closing balance (or opening balance) minus money taken since
  select month, closing_balance into last_month, last_close
    from public.salary_slips where staff_id = s.id order by month desc limit 1;
  if last_month is not null then
    bal := coalesce(last_close, 0);
    since := (last_month + interval '1 month')::date;
  else
    bal := coalesce(s.opening_balance, 0);
    since := coalesce(s.opening_month, date '1900-01-01');
  end if;
  bal := bal - coalesce((select sum(amount) from public.payments
                          where staff_id = s.id and paid_on >= since), 0);

  return jsonb_build_object(
    'name', s.name,
    'outlet', (select name from public.outlets where id = s.outlet_id),
    'salary', s.monthly_salary,
    'balance', bal,
    'payments', coalesce((
      select jsonb_agg(jsonb_build_object('date', paid_on, 'amount', amount,
                                          'purpose', purpose, 'note', note)
                       order by paid_on desc, created_at desc)
        from public.payments
       where staff_id = s.id
         and paid_on >= (date_trunc('month', now()) - interval '5 months')::date), '[]'::jsonb),
    'slips', coalesce((
      select jsonb_agg(jsonb_build_object(
               'month', month, 'actual_days', actual_days, 'paid_leave', paid_leave,
               'days', days_worked, 'salary', monthly_salary, 'earned', earned,
               'previous', previous_balance, 'paid', payments_total,
               'adjustment', adjustment, 'adjustment_note', adjustment_note,
               'closing', closing_balance) order by month desc)
        from (select * from public.salary_slips where staff_id = s.id
              order by month desc limit 12) x), '[]'::jsonb)
  );
end $$;

revoke all on function public.set_staff_pin(uuid, text, text) from public, anon;
revoke all on function public.remove_staff_pin(uuid) from public, anon;
revoke all on function public.staff_view(text, text) from public;
grant execute on function public.set_staff_pin(uuid, text, text) to authenticated;
grant execute on function public.remove_staff_pin(uuid) to authenticated;
grant execute on function public.staff_view(text, text) to anon, authenticated;
