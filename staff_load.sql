-- Load all staff with outlet, salary and October closing balance
-- Paste into Supabase > SQL Editor > New query, then click Run. Safe to run again.
-- opening_balance: + = Due (you owe staff), - = Advance (staff owe you). Starts November 2026.

drop table if exists _load;
create temp table _load (outlet text, name text, empcode text, salary numeric, bal numeric, active boolean);
insert into _load values
  ('Store & Workshop', 'Chetan Accountant', null, 21000, 21000, true),
  ('Store & Workshop', 'Mahmood ji (Driver)', null, 17000, 17000, true),
  ('Store & Workshop', 'Aahad Bengal', '0010', 18000, -145860, true),
  ('Store & Workshop', 'Damar Gulekhan Sharma', '0132', 13000, 0, false),
  ('Store & Workshop', 'Rubaid Bengal', null, 18000, 3000, true),
  ('Store & Workshop', 'Johel Rajat', null, 15000, 0, false),
  ('Kondhwa', 'Lokesh Pune', null, 20000, -5000, true),
  ('Kondhwa', 'Subesh Pune', null, 14000, -14170, true),
  ('Kondhwa', 'Raja Pune', null, 17000, -9735, true),
  ('Kondhwa', 'Dilkhush Bihar', null, 16000, 16000, true),
  ('Kondhwa', 'Tulsi Pune', null, 11000, 6000, true),
  ('Kondhwa', 'Rahul Chandu Sahani', null, 12000, 5200, true),
  ('Kondhwa', 'Abdulla Pune', null, 14000, -15165, false),
  ('Camp', 'Rukhsat Pune', null, 23000, -208940, true),
  ('Camp', 'Sohel Godhra', null, 19000, -5400, true),
  ('Camp', 'Subhash Gulman', null, 13000, 2000, true),
  ('Camp', 'Roshan Nepal', null, 12000, 8700, true),
  ('Wrapstick 1 No.', 'Sandeep Rico', null, 12000, 11200, true),
  ('Wrapstick 1 No.', 'Taj Warsi', '0206', 15000, 5685, true),
  ('Wrapstick 1 No.', 'Ramdev', '0012', 15000, -18000, true),
  ('Wrapstick 1 No.', 'Pappu Kumar', '0081', 13000, 5500, true),
  ('Wrapstick 1 No.', 'Talim / Salim', null, 12000, 12000, true),
  ('Wrapstick 1 No.', 'Akram Pune', '0114', 11000, 5000, true),
  ('Wrapstick 1 No.', 'Raja Manoj Paswan', '0148', 12000, 2865, true),
  ('Wrapstick 1 No.', 'Nitesh Laldev Sahani', '0090', 11000, 10635, true),
  ('Wrapstick 1 No.', 'Nitish Arvind Paswan', '0152', 10000, -4835, false),
  ('Wrapstick 1 No.', 'Mithilesh Kumar', '0142', 10000, 3000, false),
  ('Wrapstick 1 No.', 'Shatrughan Sharma Johan Sharma', null, 10000, -500, false),
  ('Wrapstick 1 No.', 'Imam', null, 12000, 6080, false),
  ('QSR', 'Hanis Nawalgarh', '0065', 17000, 14130, true),
  ('QSR', 'Nadeem Jhunjhunu', '0205', 17000, 14000, true),
  ('QSR', 'Mustafa Diloi', '0112', 14500, 12500, true),
  ('QSR', 'Shivam Pramod Yadav', '0125', 12000, 8100, true),
  ('QSR', 'Alfaz Bengal', '0008', 21000, -149400, true),
  ('QSR', 'Dinesh Bihar', '0203', 16000, 12000, true),
  ('QSR', 'Sohnilal', '0035', 17000, -66000, true),
  ('QSR', 'Mantu Kumar', '0102', 17000, -83700, true),
  ('QSR', 'Manjar Nurul Islam', '0134', 11000, 3765, true),
  ('QSR', 'Manish Silip Sahani', '0105', 16500, -16100, true),
  ('QSR', 'Faisal / Sajid', null, 12000, 12000, true),
  ('QSR', 'Shahid / Jabid', '0147', 12000, 12000, true),
  ('QSR', 'Gulzar Bengal', '0030', 17000, 11300, true),
  ('QSR', 'Jitendra Langar Sahani', '0128', 13000, 5100, true),
  ('QSR', 'Nurul Bengal', null, 12000, -18900, true),
  ('QSR', 'Shivam Mukesh Paswan', '0153', 10000, 1100, true),
  ('QSR', 'Pankaj Langar Sahani', '0151', 12000, 5900, true),
  ('QSR', 'Vipin Sudama Sahani', '0150', 12000, 1700, true),
  ('QSR', 'Saddam Amin', null, 0, 0, true),
  ('QSR', 'Imran Ariful', '0054', 0, 0, true),
  ('QSR', 'Vishwajeet Sahani', '0149', 0, 0, true),
  ('QSR', 'Mohammed Salam', null, 0, 0, true),
  ('QSR', 'Anwar Alam (old)', '0110', 0, 0, true),
  ('QSR', 'Maqsad Shahabuddin', null, 0, 0, true),
  ('QSR', 'Arvind Kameshwar Dungarpur', null, 0, 0, true),
  ('QSR', 'Suresh Jitulal', null, 0, 0, true),
  ('QSR', 'Shekh Ali Bengal', null, 11000, 5900, false),
  ('QSR', 'Jagannath', null, 10000, -835, false),
  ('QSR', 'Murtuz Bengal', null, 12000, -9400, false),
  ('QSR', 'Manraj Abad', null, 11000, 7370, false),
  ('QSR', 'Atul Moopsingh', null, 10000, 1000, false),
  ('QSR', 'Awadhesh Sahani', null, 0, -500, false);

-- 1. Staff already in the app (matched by Empcode from the PDF import)
update public.staff s set
  name = l.name,
  outlet_id = o.id,
  monthly_salary = l.salary,
  opening_balance = l.bal,
  opening_month = date '2026-11-01',
  active = l.active
from _load l join public.outlets o on o.name = l.outlet
where l.empcode is not null and s.empcode = l.empcode;

-- 2. Staff not on the machine (Kondhwa, Camp and others): add them once
insert into public.staff (name, empcode, outlet_id, monthly_salary, opening_balance, opening_month, active)
select l.name, null, o.id, l.salary, l.bal, date '2026-11-01', l.active
from _load l join public.outlets o on o.name = l.outlet
where l.empcode is null
  and not exists (select 1 from public.staff s where s.empcode is null and s.name = l.name);

-- 3. Not staff any more: Neeraj Bholan Yadav (0100) and the test entry Naeem (0001)
update public.staff set active = false where empcode in ('0100', '0001');

drop table if exists _load;

-- 4. Check: count per outlet
select coalesce(o.name, '(no outlet)') as outlet, count(*) as staff,
       count(*) filter (where s.active) as working
from public.staff s left join public.outlets o on o.id = s.outlet_id
group by 1 order by 1;
