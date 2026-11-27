-- UJRAT update 11: feature switches, shop area (geofence), shop hours, time at shop, phone alerts
-- Run AFTER v8, v9, v10. Supabase > SQL Editor > New query > paste > Run. Safe to run again.
-- Everything starts OFF. Turn features on in UJRAT: ⋮ → Settings.

-- ---------- Shop area (geofence), shop hours, time-at-shop and phone alerts ----------
alter table public.outlets
  add column if not exists fence_lat double precision,
  add column if not exists fence_lng double precision,
  add column if not exists fence_radius int not null default 120,
  add column if not exists open_time time not null default '10:00',
  add column if not exists close_time time not null default '23:00';

-- One row of settings for alerts
create table if not exists public.app_settings (
  id int primary key default 1 check (id = 1),
  alert_topic text,                       -- ntfy topic (secret name) for phone pop-ups
  alert_after_min int not null default 10, -- outside the shop this long = alert
  silent_after_min int not null default 30 -- no location this long in shop hours = alert (0 = off)
);
-- Feature switches (owner turns them on/off in the app). All start OFF.
alter table public.app_settings
  add column if not exists location_enabled boolean not null default false,  -- staff live location
  add column if not exists outside_alerts boolean not null default false,    -- outside-shop (geofence) alerts
  add column if not exists silent_alerts boolean not null default false;     -- no-location alerts
insert into public.app_settings (id) values (1) on conflict do nothing;

create or replace function public.feature_on(p text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select case p
            when 'location' then location_enabled
            when 'outside' then location_enabled and outside_alerts
            when 'silent' then location_enabled and silent_alerts
          end from public.app_settings where id = 1), false)
$$;

-- Staff phones ask this before asking for location permission
create or replace function public.staff_location_enabled() returns boolean
language sql stable security definer set search_path = public as $$
  select public.feature_on('location')
$$;
grant execute on function public.staff_location_enabled() to anon, authenticated;

-- Location switched OFF by the owner = phones are told to stop
create or replace function public.staff_location_on(p_phone text, p_pin text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r jsonb; tok text;
begin
  if not public.feature_on('location') then return jsonb_build_object('error', 'disabled'); end if;
  r := public.staff_pin_check(p_phone, p_pin);
  if r ? 'error' then return r; end if;
  tok := encode(gen_random_bytes(24), 'hex');
  update public.staff
     set sharing = true,
         location_consent_at = coalesce(location_consent_at, now()),
         app_token_hash = encode(digest(tok, 'sha256'), 'hex')
   where id = (r ->> 'id')::uuid;
  return jsonb_build_object('token', tok);
end $$;

create or replace function public.staff_ping(p_token text, p_lat double precision,
                                             p_lng double precision, p_acc real)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare s public.staff%rowtype;
begin
  if not public.feature_on('location') then return 'stop'; end if;
  select * into s from public.staff
   where app_token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex');
  if not found or not s.sharing then return 'stop'; end if;
  if p_lat is null or p_lng is null or abs(p_lat) > 90 or abs(p_lng) > 180 then return 'ok'; end if;
  if s.last_seen is not null and s.last_seen > now() - interval '60 seconds' then return 'ok'; end if;
  insert into public.staff_locations (staff_id, lat, lng, accuracy)
  values (s.id, p_lat, p_lng, p_acc);
  update public.staff
     set last_lat = p_lat, last_lng = p_lng, last_accuracy = p_acc, last_seen = now()
   where id = s.id;
  delete from public.staff_locations where staff_id = s.id and at < now() - interval '30 days';
  return 'ok';
end $$;
alter table public.app_settings enable row level security;
drop policy if exists "owner only" on public.app_settings;
create policy "owner only" on public.app_settings for all to authenticated
  using (public.is_owner()) with check (public.is_owner());

create table if not exists public.staff_alerts (
  id bigserial primary key,
  staff_id uuid not null references public.staff(id) on delete cascade,
  kind text not null,                -- 'outside' or 'silent'
  since timestamptz not null,        -- when it started
  sent_at timestamptz not null default now(),
  unique (staff_id, kind, since)
);
alter table public.staff_alerts enable row level security;
drop policy if exists "owner reads" on public.staff_alerts;
create policy "owner reads" on public.staff_alerts for select to authenticated
  using (public.is_owner());

-- Distance in metres between two points
create or replace function public.dist_m(lat1 double precision, lng1 double precision,
                                         lat2 double precision, lng2 double precision)
returns double precision language sql immutable as $$
  select 6371000 * 2 * asin(sqrt(
    power(sin(radians(lat2 - lat1) / 2), 2) +
    cos(radians(lat1)) * cos(radians(lat2)) * power(sin(radians(lng2 - lng1) / 2), 2)))
$$;

-- Shop-hours window (Indian time) of a given day for an outlet. Handles shops open past midnight.
create or replace function public.shop_window(d date, o_open time, o_close time,
                                              out w_start timestamptz, out w_end timestamptz)
language sql immutable as $$
  select (d + o_open) at time zone 'Asia/Kolkata',
         (d + o_close + case when o_close <= o_open then interval '1 day' else interval '0' end)
           at time zone 'Asia/Kolkata'
$$;

-- Who is outside their shop right now (in shop hours), and since when
create or replace function public.current_outside()
returns table (staff_id uuid, name text, outlet text, outside_since timestamptz,
               last_seen timestamptz, last_lat double precision, last_lng double precision)
language plpgsql stable security definer set search_path = public as $$
declare today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  if auth.uid() is not null and not public.is_owner() then return; end if;
  if not public.feature_on('outside') then return; end if;
  return query
  with s as (
    select st.id, st.name, o.name as oname, st.last_seen, st.last_lat, st.last_lng,
           o.fence_lat, o.fence_lng, o.fence_radius, w.w_start, w.w_end
      from staff st
      join outlets o on o.id = st.outlet_id
      cross join lateral (
        select * from public.shop_window(today, o.open_time, o.close_time)
        union all
        select * from public.shop_window(today - 1, o.open_time, o.close_time)
      ) w
     where st.active and st.sharing and o.fence_lat is not null
       and now() between w.w_start and w.w_end
  ),
  last_in as (
    select s.id, max(l.at) as at
      from s join staff_locations l on l.staff_id = s.id
     where l.at >= s.w_start
       and public.dist_m(l.lat, l.lng, s.fence_lat, s.fence_lng)
           - least(coalesce(l.accuracy, 0), 100) <= s.fence_radius
     group by s.id
  )
  select s.id, s.name, s.oname,
         (select min(l.at) from staff_locations l
           where l.staff_id = s.id
             and l.at >= greatest(s.w_start, coalesce(li.at, s.w_start))
             and (li.at is null or l.at > li.at)) as since,
         s.last_seen, s.last_lat, s.last_lng
    from s left join last_in li on li.id = s.id
   where s.last_seen >= s.w_start
     and public.dist_m(s.last_lat, s.last_lng, s.fence_lat, s.fence_lng) > s.fence_radius;
end $$;

-- Staff who sent no location for a while during shop hours
create or replace function public.current_silent(p_min int)
returns table (staff_id uuid, name text, outlet text, silent_since timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  if auth.uid() is not null and not public.is_owner() then return; end if;
  if not public.feature_on('silent') then return; end if;
  return query
  select st.id, st.name, o.name,
         greatest(coalesce(st.last_seen, w.w_start), w.w_start)
    from staff st
    join outlets o on o.id = st.outlet_id
    cross join lateral (
      select * from public.shop_window(today, o.open_time, o.close_time)
      union all
      select * from public.shop_window(today - 1, o.open_time, o.close_time)
    ) w
   where st.active and st.sharing and o.fence_lat is not null
     and now() between w.w_start and w.w_end
     and now() - greatest(coalesce(st.last_seen, w.w_start), w.w_start)
         >= make_interval(mins => p_min);
end $$;

-- Hours at shop / outside / no signal, per staff per day, only inside shop hours
create or replace function public.time_at_shop(p_from date, p_to date)
returns table (day date, staff_id uuid, name text, outlet text,
               at_shop_min int, outside_min int, no_signal_min int, shop_min int)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_owner() then return; end if;
  return query
  with base as (
    select d::date as day, st.id as sid, st.name as sname, o.name as oname,
           o.fence_lat, o.fence_lng, o.fence_radius,
           w.w_start, least(w.w_end, now()) as w_end
      from generate_series(p_from, p_to, interval '1 day') d
      cross join staff st
      join outlets o on o.id = st.outlet_id
      cross join lateral public.shop_window(d::date, o.open_time, o.close_time) w
     where o.fence_lat is not null
       and (st.sharing or exists (select 1 from staff_locations x where x.staff_id = st.id))
       and w.w_start < now()
  ),
  pts as (
    select b.day, b.sid, l.at,
           public.dist_m(l.lat, l.lng, b.fence_lat, b.fence_lng)
             - least(coalesce(l.accuracy, 0), 100) <= b.fence_radius as inside,
           lead(l.at) over (partition by b.day, b.sid order by l.at) as next_at,
           b.w_start, b.w_end
      from base b
      join staff_locations l on l.staff_id = b.sid
       and l.at >= b.w_start - interval '10 minutes' and l.at < b.w_end
  ),
  seg as (
    select p.day, p.sid, p.inside,
           greatest(0, extract(epoch from (
             least(coalesce(p.next_at, p.w_end), p.at + interval '10 minutes', p.w_end)
             - greatest(p.at, p.w_start))) / 60) as mins
      from pts p
  ),
  tot as (
    select seg.day, seg.sid,
           sum(case when seg.inside then seg.mins else 0 end) as ins,
           sum(case when seg.inside then 0 else seg.mins end) as outs
      from seg group by seg.day, seg.sid
  )
  select b.day, b.sid, b.sname, b.oname,
         round(coalesce(t.ins, 0))::int,
         round(coalesce(t.outs, 0))::int,
         greatest(0, round(extract(epoch from (b.w_end - b.w_start)) / 60
                           - coalesce(t.ins, 0) - coalesce(t.outs, 0)))::int,
         greatest(0, round(extract(epoch from (b.w_end - b.w_start)) / 60))::int
    from base b join tot t on t.day = b.day and t.sid = b.sid
   where b.w_end > b.w_start
   order by b.day, b.oname, b.sname;
end $$;

revoke all on function public.current_outside() from public, anon;
revoke all on function public.current_silent(int) from public, anon;
revoke all on function public.time_at_shop(date, date) from public, anon;
grant execute on function public.current_outside() to authenticated;
grant execute on function public.current_silent(int) to authenticated;
grant execute on function public.time_at_shop(date, date) to authenticated;

-- ---------- Phone pop-ups (free "ntfy" app) every 5 minutes ----------
create extension if not exists pg_net with schema extensions;
create extension if not exists pg_cron with schema pg_catalog;

create or replace function public.send_alert(p_title text, p_msg text, p_tag text default 'warning')
returns void language plpgsql security definer set search_path = public as $$
declare t text;
begin
  select alert_topic into t from public.app_settings where id = 1;
  if t is null or t = '' then return; end if;
  perform net.http_post(
    url := 'https://ntfy.sh',
    body := jsonb_build_object('topic', t, 'title', p_title, 'message', p_msg,
                               'priority', 4, 'tags', jsonb_build_array(p_tag)),
    headers := '{"Content-Type": "application/json"}'::jsonb);
end $$;

create or replace function public.check_alerts()
returns void language plpgsql security definer set search_path = public as $$
declare s public.app_settings%rowtype; r record; m int;
begin
  select * into s from public.app_settings where id = 1;
  if s.alert_topic is null or s.alert_topic = '' then return; end if;

  for r in select * from public.current_outside() c
            where c.outside_since is not null
              and now() - c.outside_since >= make_interval(mins => s.alert_after_min) loop
    insert into public.staff_alerts (staff_id, kind, since)
    values (r.staff_id, 'outside', r.outside_since) on conflict do nothing;
    if found then
      m := floor(extract(epoch from (now() - r.outside_since)) / 60);
      perform public.send_alert(r.name || ' is outside the shop',
        r.name || ' (' || r.outlet || ') has been outside the shop for ' || m || ' min.', 'warning');
    end if;
  end loop;

  if s.silent_after_min > 0 and public.feature_on('silent') then
    for r in select * from public.current_silent(s.silent_after_min) loop
      insert into public.staff_alerts (staff_id, kind, since)
      values (r.staff_id, 'silent', r.silent_since) on conflict do nothing;
      if found then
        perform public.send_alert('No location from ' || r.name,
          r.name || ' (' || r.outlet || '): no location for ' || s.silent_after_min
          || '+ min. Phone off, GPS off or no internet?', 'grey_question');
      end if;
    end loop;
  end if;

  delete from public.staff_alerts where sent_at < now() - interval '60 days';
end $$;

-- "Send test" button in the app
create or replace function public.send_test_alert()
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner'; end if;
  perform public.send_alert('UJRAT test', 'Alerts are working. You will get a pop-up like this when someone is outside the shop too long.', 'white_check_mark');
end $$;

revoke all on function public.send_alert(text, text, text) from public, anon, authenticated;
revoke all on function public.check_alerts() from public, anon, authenticated;
revoke all on function public.send_test_alert() from public, anon;
grant execute on function public.send_test_alert() to authenticated;

-- Run the check every 5 minutes
select cron.unschedule(jobid) from cron.job where jobname = 'ujrat-alerts';
select cron.schedule('ujrat-alerts', '*/5 * * * *', 'select public.check_alerts()');
