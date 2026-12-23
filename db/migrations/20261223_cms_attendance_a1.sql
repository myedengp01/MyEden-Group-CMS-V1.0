-- MyEden Group CMS V1.0 · PRI-012 phase A1 · Attendance: clock in / out on the phone
-- CLC's decisions (23 Dec 2026): all staff clock in except directors; outside the centre area is blocked (default, changeable per
-- site); phone location + device binding (a new phone needs HR approval; QR at a centre can be added later); fixed hours per
-- centre with exceptions per person (editable); no grace minutes by default (editable); the current attendance app runs alongside
-- and its Excel is imported later (A2); CMS leave is switched on alongside the other leave system until stable.
-- Server time is the official time. Location is read only at clock in / out (no tracking). Records are never overwritten:
-- a correction adds a new record and marks the old one void, with the reason.

-- ------------------------------------------------------------------ self-service part "attendance"
alter table public.cms_self_access drop constraint if exists cms_self_access_part_check;
alter table public.cms_self_access add constraint cms_self_access_part_check check (part = any (array['profile','payslips','ea','salary','leave','claims',
  'items','handbook','certs','claims_co','claims_scf','claims_otcf','claims_mtcf','claims_tec','rewards','attendance']));

-- ------------------------------------------------------------------ permission module
insert into public.cms_modules (code, label, grp, phase, sort_order, kind, parent, acts, description, from_phase, locked)
values ('attendance', 'Attendance', 'Time & Leave', 6, 32, 'section', null, 'VCEA',
        'Staff clock in / out: live board, records, corrections, phones, centre locations and hours', null, false)
on conflict (code) do nothing;
insert into public.cms_role_permissions (role_code, module_code, actions) values
  ('super_admin', 'attendance', 'VCEADX'), ('admin', 'attendance', 'VCEADX'), ('director', 'attendance', 'VA'), ('hr', 'attendance', 'VCEA'),
  ('approver', 'attendance', 'VA'), ('payroll', 'attendance', 'V'), ('payroll_viewer', 'attendance', 'V'), ('staff', 'attendance', '')
on conflict (role_code, module_code) do nothing;
insert into public.cms_role_permission_defaults (role_code, module_code, actions) values
  ('super_admin', 'attendance', 'VCEADX'), ('admin', 'attendance', 'VCEADX'), ('director', 'attendance', 'VA'), ('hr', 'attendance', 'VCEA'),
  ('approver', 'attendance', 'VA'), ('payroll', 'attendance', 'V'), ('payroll_viewer', 'attendance', 'V'), ('staff', 'attendance', '')
on conflict (role_code, module_code) do nothing;

-- ------------------------------------------------------------------ settings
create table if not exists public.cms_att_settings (key text primary key, value jsonb not null, updated_at timestamptz not null default now(), updated_by uuid);
alter table public.cms_att_settings enable row level security;
insert into public.cms_att_settings (key, value) values
  ('grace_minutes', '0'::jsonb),                 -- minutes after the start time before a clock-in counts as late (CLC: none by default)
  ('new_device', '"block"'::jsonb),              -- block: a new phone cannot clock in until HR approves it · allow: allowed and flagged
  ('accuracy_flag_m', '100'::jsonb),             -- GPS accuracy worse than this is flagged
  ('accuracy_tolerance_m', '50'::jsonb),         -- up to this much of the reported accuracy is allowed when checking the area
  ('directors_exempt', 'true'::jsonb),
  ('notice', jsonb_build_object('version', '1.0', 'text',
     'Attendance and your location' || chr(10) ||
     'When you tap Clock in or Clock out, MyEden Group records the time (from our server), your phone''s location at that moment and its accuracy, and an identifier for this phone. ' ||
     'Your location is read only when you tap the button: the app does not track you at any other time.' || chr(10) ||
     'Why: to record your working time for attendance, overtime, part-time hours and payroll, and to check that you clocked in at your workplace.' || chr(10) ||
     'Who sees it: HR, payroll, the people you report to and the directors, limited to what their role needs.' || chr(10) ||
     'How long: attendance records are kept with your employment records (at least 7 years, as payroll records); the exact location of each clock-in is kept for 24 months.' || chr(10) ||
     'Your rights: you may see your own records in My Attendance, ask HR to correct a wrong record, and ask our Data Protection Officer (myedengroup@myeden.group) about your data.' || chr(10) ||
     'By tapping I agree you consent to this processing under the Personal Data Protection Act 2010.'))
on conflict (key) do nothing;
create or replace function private.cms_att_set(p_key text) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select value from public.cms_att_settings where key = p_key $$;

-- ------------------------------------------------------------------ sites (centres) with map pin, area and hours
create table if not exists public.cms_att_sites (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  name text not null,
  address text,
  unit_codes text[] not null default '{}',          -- payroll department codes working here (E1, E6, E7 …)
  lat double precision not null, lng double precision not null,
  pin_set boolean not null default false,            -- false until HR places the pin; clock-ins are then allowed and flagged
  radius_m int not null default 150 check (radius_m between 20 and 2000),
  outside_policy text not null default 'block' check (outside_policy in ('block','allow')),
  work_start time not null default '08:00', work_end time not null default '18:00',
  work_days int[] not null default '{1,2,3,4,5}',    -- ISO weekdays (1 = Monday)
  break_min int not null default 60 check (break_min between 0 and 240),
  qr_enabled boolean not null default false,        -- A4: rotating QR at the centre
  is_active boolean not null default true,
  sort_order int not null default 100,
  updated_at timestamptz not null default now(), updated_by uuid);
alter table public.cms_att_sites enable row level security;
-- addresses from CLC (23 Dec 2026); pins start at Taman Bukit Indah's centre point until HR places them
insert into public.cms_att_sites (code, name, address, unit_codes, lat, lng, work_start, work_end, sort_order) values
  ('TASKA_GE', 'Taska Genius Eden', 'No 63, Jalan Indah 19/1, Taman Bukit Indah, 81200 Johor Bahru, Johor', '{E1,E6,E7}', 1.479995, 103.659586, '08:00', '18:00', 10),
  ('TADIKA_GE', 'Tadika Genius Eden', 'No 83, Jalan Indah 19/3, Taman Bukit Indah, 81200 Johor Bahru, Johor', '{E3}', 1.479995, 103.659586, '08:00', '18:00', 20),
  ('TADIKA_HD', 'Tadika Happy Dino', 'No 1, Jalan Indah 10/1, Taman Bukit Indah, 81200 Johor Bahru, Johor', '{E3+}', 1.479995, 103.659586, '08:00', '18:00', 30),
  ('EDEN_CC', 'Eden Childcare Center', 'No 22A & No 24A, Jalan Indah 16/5, Taman Bukit Indah, 81200 Johor Bahru, Johor', '{E10,E11}', 1.479995, 103.659586, '08:00', '20:00', 40),
  ('HQ', 'HQ', 'No 14A & 14B, Jalan Indah 15/1, Taman Bukit Indah, 81200 Johor Bahru, Johor', '{HQ,E8,E9}', 1.479995, 103.659586, '09:00', '18:00', 50)
on conflict (code) do nothing;

-- ------------------------------------------------------------------ who clocks in, where, and their own hours
create table if not exists public.cms_att_people (
  person_id uuid primary key references public.employee_master(id) on delete cascade,
  required boolean not null default true,            -- false: does not clock in (exempt)
  site_id uuid references public.cms_att_sites(id),   -- override; otherwise the site of their department
  work_start time, work_end time, work_days int[],   -- exceptions to the site hours (shift workers, part-timers)
  note text,
  updated_at timestamptz not null default now(), updated_by uuid);
alter table public.cms_att_people enable row level security;

-- ------------------------------------------------------------------ phones (device binding)
create table if not exists public.cms_att_devices (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references public.employee_master(id) on delete cascade,
  device_key text not null check (length(device_key) between 16 and 80),
  label text,                                         -- phone / browser, from the browser itself
  status text not null default 'pending' check (status in ('active','pending','revoked')),
  first_seen timestamptz not null default now(), last_seen timestamptz not null default now(),
  decided_by uuid, decided_by_name text, decided_at timestamptz, decision_note text,
  unique (person_id, device_key));
alter table public.cms_att_devices enable row level security;

-- ------------------------------------------------------------------ clock records (never overwritten)
create table if not exists public.cms_att_records (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references public.employee_master(id) on delete cascade,
  work_date date not null,
  kind text not null check (kind in ('in','out')),
  at timestamptz not null default now(),             -- server time
  site_id uuid references public.cms_att_sites(id),
  lat double precision, lng double precision, accuracy_m numeric, distance_m numeric, inside boolean,
  device_id uuid references public.cms_att_devices(id),
  flags text[] not null default '{}',                -- outside, low_accuracy, pin_not_set, new_device, correction
  reason text,                                       -- staff reason (outside the area) or correction reason
  source text not null default 'phone' check (source in ('phone','correction','import')),
  correction_id uuid,
  voided boolean not null default false, voided_at timestamptz, voided_by uuid, voided_reason text,
  created_at timestamptz not null default now());
alter table public.cms_att_records enable row level security;
create index if not exists cms_att_records_person_idx on public.cms_att_records (person_id, work_date, at);
create index if not exists cms_att_records_date_idx on public.cms_att_records (work_date);

-- ------------------------------------------------------------------ corrections (forgotten clock-out, wrong time …)
create table if not exists public.cms_att_corrections (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references public.employee_master(id) on delete cascade,
  work_date date not null,
  kind text not null check (kind in ('in','out')),
  proposed_at timestamptz not null,
  replaces_record_id uuid references public.cms_att_records(id),
  reason text not null,
  status text not null default 'pending' check (status in ('pending','approved','rejected','cancelled')),
  requested_by uuid, requested_by_name text, requested_at timestamptz not null default now(), by_hr boolean not null default false,
  decided_by uuid, decided_by_name text, decided_at timestamptz, decision_note text,
  record_id uuid references public.cms_att_records(id));
alter table public.cms_att_corrections enable row level security;
create index if not exists cms_att_corrections_person_idx on public.cms_att_corrections (person_id, status);

-- ------------------------------------------------------------------ privacy notice consents
create table if not exists public.cms_att_consents (
  person_id uuid not null references public.employee_master(id) on delete cascade,
  version text not null,
  accepted_at timestamptz not null default now(),
  device_label text,
  primary key (person_id, version));
alter table public.cms_att_consents enable row level security;

-- ================================================================== helpers
create or replace function private.cms_att_today() returns date language sql stable as $$ select (now() at time zone 'Asia/Kuala_Lumpur')::date $$;
create or replace function private.cms_att_local(p timestamptz) returns timestamp language sql immutable as $$ select p at time zone 'Asia/Kuala_Lumpur' $$;

-- distance in metres between two points (haversine)
create or replace function private.cms_att_dist(a_lat double precision, a_lng double precision, b_lat double precision, b_lng double precision)
returns double precision language sql immutable as $$
  select 2 * 6371000 * asin(sqrt(power(sin(radians(b_lat - a_lat) / 2), 2) + cos(radians(a_lat)) * cos(radians(b_lat)) * power(sin(radians(b_lng - a_lng) / 2), 2)))
$$;

-- a director (active role) does not clock in when directors_exempt is on
create or replace function private.cms_att_is_director(p uuid) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from public.cms_user_links l join public.cms_user_roles r on r.user_id = l.user_id
                 where l.employee_master_id = p and r.role_code = 'director' and r.is_active and r.revoked_at is null)
$$;

-- the person's attendance plan: required?, site, hours, work days
create or replace function private.cms_att_plan(p uuid) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  with em as (select * from public.employee_master where id = p),
  ap as (select * from public.cms_att_people where person_id = p),
  st as (select s.* from public.cms_att_sites s where s.is_active and s.id = coalesce((select site_id from ap),
           (select s2.id from public.cms_att_sites s2, em where s2.is_active and em.department = any (s2.unit_codes) order by s2.sort_order limit 1)))
  select jsonb_build_object(
    'required', coalesce((select required from ap), not (coalesce((private.cms_att_set('directors_exempt'))::boolean, true) and private.cms_att_is_director(p))),
    'site_id', (select id from st), 'site', (select name from st), 'site_code', (select code from st),
    'lat', (select lat from st), 'lng', (select lng from st), 'radius_m', (select radius_m from st), 'pin_set', (select pin_set from st),
    'outside_policy', (select outside_policy from st), 'address', (select address from st),
    'work_start', to_char(coalesce((select work_start from ap), (select working_from from em), (select work_start from st)), 'HH24:MI'),
    'work_end', to_char(coalesce((select work_end from ap), (select working_to from em), (select work_end from st)), 'HH24:MI'),
    'work_days', to_jsonb(coalesce((select work_days from ap), (select work_days from st), '{1,2,3,4,5}'::int[])),
    'hours_from', case when (select work_start from ap) is not null then 'person' when (select working_from from em) is not null then 'employee record' else 'centre' end)
$$;

-- one day for one person: status, first in, last out, late minutes, flags
create or replace function private.cms_att_day(p uuid, d date) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare pl jsonb := private.cms_att_plan(p); recs jsonb; first_in timestamptz; last_rec record; st text; late int := 0;
  start_ts timestamptz; grace int := coalesce((private.cms_att_set('grace_minutes'))::int, 0); on_leave text; hol text; workday boolean;
begin
  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'kind', r.kind, 'at', r.at, 'flags', r.flags, 'reason', r.reason, 'source', r.source,
           'distance_m', round(r.distance_m), 'accuracy_m', round(r.accuracy_m), 'inside', r.inside) order by r.at), '[]'::jsonb),
         min(r.at) filter (where r.kind = 'in')
    into recs, first_in from public.cms_att_records r where r.person_id = p and r.work_date = d and not r.voided;
  select r.kind, r.at into last_rec from public.cms_att_records r where r.person_id = p and r.work_date = d and not r.voided order by r.at desc limit 1;
  select coalesce(l.leave_type, 'Leave') into on_leave from public.eppd_leave_records l join public.eppd_employees ee on ee.id = l.employee_id
    where ee.employee_master_id = p and coalesce(l.status, 'taken') = 'taken' and d between l.date_from and coalesce(l.date_to, l.date_from) limit 1;
  if on_leave is null then
    select coalesce(q.leave_type, 'Leave') into on_leave from public.cms_leave_requests q where q.person_id = p and q.status = 'approved' and d between q.date_from and q.date_to limit 1;
  end if;
  select h.name into hol from public.eppd_holidays h where h.holiday_date = d and h.is_active and coalesce(h.scope, 'Johor') in ('Johor', 'National', 'All', 'national', 'all') limit 1;
  workday := extract(isodow from d)::int in (select jsonb_array_elements_text(pl->'work_days')::int);
  if pl->>'work_start' is not null then
    start_ts := (d + (pl->>'work_start')::time) at time zone 'Asia/Kuala_Lumpur';
    if first_in is not null and first_in > start_ts + make_interval(mins => grace) then late := ceil(extract(epoch from (first_in - start_ts)) / 60)::int; end if;
  end if;
  st := case
    when last_rec.kind = 'in' and d < private.cms_att_today() then 'no_out'
    when last_rec.kind = 'in' then 'in'
    when last_rec.kind = 'out' then 'out'
    when on_leave is not null then 'leave'
    when hol is not null then 'holiday'
    when not workday then 'off'
    when d > private.cms_att_today() then 'future'
    when d = private.cms_att_today() and start_ts is not null and now() < start_ts then 'not_yet'
    else 'absent' end;
  return jsonb_build_object('date', d, 'status', st, 'late_min', late, 'first_in', first_in,
    'last_out', (select max(r.at) from public.cms_att_records r where r.person_id = p and r.work_date = d and not r.voided and r.kind = 'out'),
    'leave', on_leave, 'holiday', hol, 'workday', workday, 'records', recs,
    'flagged', exists (select 1 from jsonb_array_elements(recs) x where jsonb_array_length(x->'flags') > 0),
    'work_start', pl->>'work_start', 'work_end', pl->>'work_end');
end $$;

-- the line of people above p (reports-to chain)
create or replace function private.cms_att_is_above(p_person uuid, p_me uuid) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  with recursive up(id, depth) as (select reports_to_id, 0 from public.employee_master where id = p_person
    union all select m.reports_to_id, up.depth + 1 from public.employee_master m join up on m.id = up.id where m.reports_to_id is not null and up.depth < 50)
  select p_me is not null and exists (select 1 from up where id = p_me)
$$;

-- ================================================================== staff: My Attendance
create or replace function public.cms_att_me(p_device text default null, p_month date default null)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance'); n jsonb := private.cms_att_set('notice'); m date := date_trunc('month', coalesce(p_month, private.cms_att_today()))::date;
  dev public.cms_att_devices;
begin
  select * into dev from public.cms_att_devices where person_id = v and device_key = p_device;
  return jsonb_build_object(
    'now', now(), 'today', private.cms_att_today(),
    'plan', private.cms_att_plan(v),
    'consent_needed', not exists (select 1 from public.cms_att_consents c where c.person_id = v and c.version = n->>'version'),
    'notice', n,
    'device', case when dev.id is null then jsonb_build_object('status', case when exists (select 1 from public.cms_att_devices where person_id = v and status = 'active') then 'new' else 'first' end)
                   else jsonb_build_object('status', dev.status, 'label', dev.label) end,
    'new_device_policy', private.cms_att_set('new_device'),
    'today_day', private.cms_att_day(v, private.cms_att_today()),
    'month', m,
    'days', (select coalesce(jsonb_agg(private.cms_att_day(v, d::date) order by d desc), '[]'::jsonb)
             from generate_series(m, least((m + interval '1 month - 1 day')::date, private.cms_att_today()), interval '1 day') d),
    'corrections', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'work_date', c.work_date, 'kind', c.kind, 'proposed_at', c.proposed_at, 'reason', c.reason,
                      'status', c.status, 'decided_by_name', c.decided_by_name, 'decision_note', c.decision_note) order by c.requested_at desc), '[]'::jsonb)
                    from (select * from public.cms_att_corrections where person_id = v order by requested_at desc limit 20) c),
    'to_approve', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', em.employee_name, 'employee_id', em.employee_id, 'work_date', c.work_date,
                      'kind', c.kind, 'proposed_at', c.proposed_at, 'reason', c.reason) order by c.requested_at), '[]'::jsonb)
                   from public.cms_att_corrections c join public.employee_master em on em.id = c.person_id
                   where c.status = 'pending' and c.person_id <> v and private.cms_att_is_above(c.person_id, v)));
end $$;

create or replace function public.cms_att_consent(p_version text, p_device_label text default null)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance');
begin
  if p_version is distinct from (private.cms_att_set('notice')->>'version') then raise exception 'The notice has changed. Reload the page.'; end if;
  insert into public.cms_att_consents (person_id, version, device_label) values (v, p_version, left(p_device_label, 200)) on conflict do nothing;
end $$;

-- clock in / out: server time, area check, phone check
create or replace function public.cms_att_clock(p_kind text, p_lat double precision, p_lng double precision, p_accuracy numeric,
  p_device text, p_device_label text default null, p_reason text default null)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance'); pl jsonb := private.cms_att_plan(v); dev public.cms_att_devices; flags text[] := '{}';
  dist double precision; inside boolean; tol numeric := coalesce((private.cms_att_set('accuracy_tolerance_m'))::numeric, 50);
  last_r public.cms_att_records; wd date := private.cms_att_today(); rid uuid; reason text := nullif(btrim(p_reason), '');
begin
  if p_kind not in ('in','out') then raise exception 'Clock in or clock out?'; end if;
  if not (pl->>'required')::boolean then raise exception 'You do not need to clock in. Ask HR if this is wrong.'; end if;
  if pl->>'site_id' is null then raise exception 'No workplace is set for you yet. Ask HR to set your centre in Attendance.'; end if;
  if not exists (select 1 from public.cms_att_consents c where c.person_id = v and c.version = private.cms_att_set('notice')->>'version') then
    raise exception 'Please read and agree to the attendance notice first.'; end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then
    raise exception 'Your location could not be read. Turn on location for this browser and try again.'; end if;
  if p_device is null or length(p_device) < 16 then raise exception 'This phone could not be identified. Reload the page.'; end if;

  -- phone check
  select * into dev from public.cms_att_devices where person_id = v and device_key = p_device;
  if dev.id is null then
    insert into public.cms_att_devices (person_id, device_key, label, status)
    values (v, p_device, left(p_device_label, 200), case when exists (select 1 from public.cms_att_devices where person_id = v and status = 'active') then 'pending' else 'active' end)
    returning * into dev;
  else
    update public.cms_att_devices set last_seen = now(), label = coalesce(left(p_device_label, 200), label) where id = dev.id;
  end if;
  if dev.status = 'revoked' then raise exception 'This phone has been removed from your attendance. Ask HR.'; end if;
  if dev.status = 'pending' then
    if private.cms_att_set('new_device') = '"block"'::jsonb then
      -- answered, not raised, so the phone stays on HR's list to approve
      return jsonb_build_object('blocked', 'new_device', 'message',
        'This is a new phone for your attendance. HR has been asked to approve it; you can clock in from it once approved (or use your usual phone).');
    end if;
    flags := array_append(flags, 'new_device');
  end if;

  -- order: in, out, in, out …
  select * into last_r from public.cms_att_records where person_id = v and not voided and at > now() - interval '18 hours' order by at desc limit 1;
  if p_kind = 'in' and last_r.kind = 'in' then raise exception 'You are already clocked in (since %).', to_char(private.cms_att_local(last_r.at), 'HH12:MI am'); end if;
  if p_kind = 'out' then
    if last_r.id is null or last_r.kind = 'out' then raise exception 'You are not clocked in. Clock in first, or ask for a correction if you forgot.'; end if;
    wd := last_r.work_date;      -- a clock-out belongs to the day of its clock-in (late shifts)
  end if;
  if p_kind = 'in' and last_r.kind = 'out' and last_r.at > now() - interval '1 minute' then raise exception 'You clocked out a moment ago.'; end if;

  -- area check
  dist := private.cms_att_dist(p_lat, p_lng, (pl->>'lat')::double precision, (pl->>'lng')::double precision);
  inside := dist - least(coalesce(p_accuracy, 0), tol) <= (pl->>'radius_m')::int;
  if coalesce(p_accuracy, 0) > coalesce((private.cms_att_set('accuracy_flag_m'))::numeric, 100) then flags := array_append(flags, 'low_accuracy'); end if;
  if not (pl->>'pin_set')::boolean then
    flags := array_append(flags, 'pin_not_set');
  elsif not inside then
    if pl->>'outside_policy' = 'block' then
      raise exception 'You are about % m from %. Clock in at your workplace (within % m). If you are working somewhere else today, ask the person you report to or HR to record it.',
        round(dist), pl->>'site', pl->>'radius_m';
    end if;
    if reason is null then raise exception 'You are outside %. Say why (for example: outing with the children, training).', pl->>'site'; end if;
    flags := array_append(flags, 'outside');
  end if;

  insert into public.cms_att_records (person_id, work_date, kind, site_id, lat, lng, accuracy_m, distance_m, inside, device_id, flags, reason)
  values (v, wd, p_kind, (pl->>'site_id')::uuid, p_lat, p_lng, p_accuracy, dist, inside, dev.id, flags, left(reason, 300))
  returning id into rid;
  return jsonb_build_object('id', rid, 'kind', p_kind, 'at', now(), 'flags', flags, 'distance_m', round(dist), 'site', pl->>'site', 'day', private.cms_att_day(v, wd));
end $$;

-- staff asks for a correction (forgot to clock out, wrong time …); the person they report to (or anyone above) or HR approves
create or replace function public.cms_att_correction_request(p_date date, p_kind text, p_time time, p_reason text, p_replaces uuid default null)
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance'); cid uuid; ts timestamptz;
begin
  if p_kind not in ('in','out') then raise exception 'Clock in or clock out?'; end if;
  if p_date is null or p_date > private.cms_att_today() or p_date < private.cms_att_today() - 31 then raise exception 'Pick a day within the last 31 days.'; end if;
  if nullif(btrim(p_reason), '') is null then raise exception 'Say why the record needs correcting.'; end if;
  ts := (p_date + p_time) at time zone 'Asia/Kuala_Lumpur';
  if p_kind = 'out' and p_time < '06:00' then ts := ts + interval '1 day'; end if;   -- after midnight belongs to the previous day's shift
  if ts > now() then raise exception 'That time is in the future.'; end if;
  if p_replaces is not null and not exists (select 1 from public.cms_att_records where id = p_replaces and person_id = v and not voided) then raise exception 'Record not found.'; end if;
  if exists (select 1 from public.cms_att_corrections where person_id = v and work_date = p_date and kind = p_kind and status = 'pending') then
    raise exception 'You already asked for a correction for that day. Wait for it to be decided, or cancel it.'; end if;
  insert into public.cms_att_corrections (person_id, work_date, kind, proposed_at, replaces_record_id, reason, requested_by, requested_by_name)
  values (v, p_date, p_kind, ts, p_replaces, left(btrim(p_reason), 300), auth.uid(), private.cms_my_name()) returning id into cid;
  return cid;
end $$;

create or replace function public.cms_att_correction_cancel(p_id uuid)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance');
begin
  update public.cms_att_corrections set status = 'cancelled', decided_at = now(), decided_by = auth.uid(), decided_by_name = private.cms_my_name()
  where id = p_id and person_id = v and status = 'pending';
  if not found then raise exception 'Nothing to cancel.'; end if;
end $$;

-- apply an approved correction: a new record, the replaced one voided (never overwritten)
create or replace function private.cms_att_apply_correction(c public.cms_att_corrections, p_note text)
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare pl jsonb := private.cms_att_plan(c.person_id); rid uuid;
begin
  insert into public.cms_att_records (person_id, work_date, kind, at, site_id, flags, reason, source, correction_id)
  values (c.person_id, c.work_date, c.kind, c.proposed_at, (pl->>'site_id')::uuid, '{correction}', c.reason, 'correction', c.id) returning id into rid;
  if c.replaces_record_id is not null then
    update public.cms_att_records set voided = true, voided_at = now(), voided_by = auth.uid(), voided_reason = 'Corrected: ' || c.reason
    where id = c.replaces_record_id and person_id = c.person_id and not voided;
  end if;
  update public.cms_att_corrections set status = 'approved', decided_by = auth.uid(), decided_by_name = private.cms_my_name(), decided_at = now(),
    decision_note = nullif(btrim(p_note), ''), record_id = rid where id = c.id;
  return rid;
end $$;

-- the person they report to (or above), or HR / Admin with Attendance approve, decides
create or replace function public.cms_att_correction_decide(p_id uuid, p_approve boolean, p_note text default null)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare c public.cms_att_corrections; me uuid := private.cms_me(); em public.employee_master;
begin
  select * into c from public.cms_att_corrections where id = p_id for update;
  if c.id is null or c.status <> 'pending' then raise exception 'This correction has already been decided.'; end if;
  select * into em from public.employee_master where id = c.person_id;
  if c.person_id = me then raise exception 'You cannot decide your own correction.'; end if;
  if not (private.cms_att_is_above(c.person_id, me) or public.cms_can('attendance', 'A', private.cms_canon(em.company_code))) then
    raise exception 'Only the people above them in the reporting line, or HR, can decide this.'; end if;
  if p_approve then perform private.cms_att_apply_correction(c, p_note);
  else
    if nullif(btrim(p_note), '') is null then raise exception 'Say why it is rejected.'; end if;
    update public.cms_att_corrections set status = 'rejected', decided_by = auth.uid(), decided_by_name = private.cms_my_name(), decided_at = now(), decision_note = btrim(p_note) where id = c.id;
  end if;
  perform private.cms_log(case when p_approve then 'approve' else 'reject' end, 'attendance_correction', c.id::text, private.cms_canon(em.company_code),
    format('Attendance correction for %s, %s %s', em.employee_name, c.work_date, c.kind), jsonb_build_object('note', p_note));
end $$;

-- ================================================================== HR
create or replace function public.cms_att_board(p_date date default null, p_site uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare d date := coalesce(p_date, private.cms_att_today());
begin
  perform private.cms_require('attendance', 'V');
  return jsonb_build_object('date', d, 'today', private.cms_att_today(), 'now', now(),
    'can_edit', public.cms_can('attendance', 'E'), 'can_approve', public.cms_can('attendance', 'A'),
    'sites', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'code', s.code, 'name', s.name, 'pin_set', s.pin_set) order by s.sort_order), '[]'::jsonb) from public.cms_att_sites s where s.is_active),
    'people', (select coalesce(jsonb_agg(x order by x->>'site', x->>'name'), '[]'::jsonb) from (
       select jsonb_build_object('person_id', em.id, 'name', em.employee_name, 'employee_id', em.employee_id, 'department', em.department,
         'company', private.cms_canon(em.company_code), 'position', em.approved_job_title, 'site', pl->>'site', 'site_id', pl->>'site_id', 'self_on', private.cms_self_on(em.id, 'attendance'),
         'day', private.cms_att_day(em.id, d)) x
       from public.employee_master em, lateral (select private.cms_att_plan(em.id) pl) p
       where em.employment_status = 'active' and (pl->>'required')::boolean
         and (p_site is null or pl->>'site_id' = p_site::text)
         and public.cms_can('attendance', 'V', private.cms_canon(em.company_code))) q),
    'pending', jsonb_build_object(
       'devices', (select count(*) from public.cms_att_devices dv join public.employee_master em on em.id = dv.person_id where dv.status = 'pending' and public.cms_can('attendance', 'V', private.cms_canon(em.company_code))),
       'corrections', (select count(*) from public.cms_att_corrections c join public.employee_master em on em.id = c.person_id where c.status = 'pending' and public.cms_can('attendance', 'V', private.cms_canon(em.company_code)))));
end $$;

-- records of one person (or everyone) over a period, voided ones included
create or replace function public.cms_att_records_list(p_from date, p_to date, p_person uuid default null, p_site uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  perform private.cms_require('attendance', 'V');
  if p_to < p_from or p_to - p_from > 62 then raise exception 'Pick up to 2 months.'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'person_id', r.person_id, 'name', em.employee_name, 'employee_id', em.employee_id,
      'work_date', r.work_date, 'kind', r.kind, 'at', r.at, 'site', s.name, 'distance_m', round(r.distance_m), 'accuracy_m', round(r.accuracy_m), 'inside', r.inside,
      'lat', r.lat, 'lng', r.lng, 'flags', r.flags, 'reason', r.reason, 'source', r.source, 'device', dv.label, 'device_status', dv.status,
      'voided', r.voided, 'voided_reason', r.voided_reason) order by r.at desc), '[]'::jsonb)
    from public.cms_att_records r join public.employee_master em on em.id = r.person_id
    left join public.cms_att_sites s on s.id = r.site_id left join public.cms_att_devices dv on dv.id = r.device_id
    where r.work_date between p_from and p_to and (p_person is null or r.person_id = p_person) and (p_site is null or r.site_id = p_site)
      and public.cms_can('attendance', 'V', private.cms_canon(em.company_code)));
end $$;

-- HR records a correction directly (approved at once)
create or replace function public.cms_att_hr_correct(p_person uuid, p_date date, p_kind text, p_time time, p_reason text, p_replaces uuid default null)
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare em public.employee_master; c public.cms_att_corrections; ts timestamptz;
begin
  select * into em from public.employee_master where id = p_person;
  if em.id is null then raise exception 'Person not found.'; end if;
  perform private.cms_require('attendance', 'E', private.cms_canon(em.company_code));
  if p_person = private.cms_me() then raise exception 'Ask someone else to correct your own record.'; end if;
  if p_kind not in ('in','out') then raise exception 'Clock in or clock out?'; end if;
  if nullif(btrim(p_reason), '') is null then raise exception 'Give the reason for the correction.'; end if;
  ts := (p_date + p_time) at time zone 'Asia/Kuala_Lumpur';
  if p_kind = 'out' and p_time < '06:00' then ts := ts + interval '1 day'; end if;
  if ts > now() then raise exception 'That time is in the future.'; end if;
  insert into public.cms_att_corrections (person_id, work_date, kind, proposed_at, replaces_record_id, reason, requested_by, requested_by_name, by_hr)
  values (p_person, p_date, p_kind, ts, p_replaces, left(btrim(p_reason), 300), auth.uid(), private.cms_my_name(), true) returning * into c;
  perform private.cms_att_apply_correction(c, 'Recorded by HR');
  perform private.cms_log('create', 'attendance_correction', c.id::text, private.cms_canon(em.company_code),
    format('Attendance record added for %s, %s %s %s', em.employee_name, p_date, p_kind, p_time), jsonb_build_object('reason', p_reason, 'replaces', p_replaces));
  return c.id;
end $$;

-- HR voids a record (duplicate, test) with a reason
create or replace function public.cms_att_void(p_record uuid, p_reason text)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare r public.cms_att_records; em public.employee_master;
begin
  select * into r from public.cms_att_records where id = p_record;
  if r.id is null or r.voided then raise exception 'Record not found.'; end if;
  select * into em from public.employee_master where id = r.person_id;
  perform private.cms_require('attendance', 'E', private.cms_canon(em.company_code));
  if nullif(btrim(p_reason), '') is null then raise exception 'Give the reason.'; end if;
  update public.cms_att_records set voided = true, voided_at = now(), voided_by = auth.uid(), voided_reason = btrim(p_reason) where id = r.id;
  perform private.cms_log('void', 'attendance_record', r.id::text, private.cms_canon(em.company_code), format('Attendance record voided for %s, %s %s', em.employee_name, r.work_date, r.kind), jsonb_build_object('reason', p_reason));
end $$;

create or replace function public.cms_att_corrections_list(p_status text default 'pending')
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  perform private.cms_require('attendance', 'V');
  return (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'person_id', c.person_id, 'name', em.employee_name, 'employee_id', em.employee_id,
      'work_date', c.work_date, 'kind', c.kind, 'proposed_at', c.proposed_at, 'reason', c.reason, 'status', c.status, 'by_hr', c.by_hr,
      'requested_by_name', c.requested_by_name, 'requested_at', c.requested_at, 'decided_by_name', c.decided_by_name, 'decided_at', c.decided_at,
      'decision_note', c.decision_note, 'replaces_at', (select at from public.cms_att_records where id = c.replaces_record_id)) order by c.requested_at desc), '[]'::jsonb)
    from (select * from public.cms_att_corrections where (p_status is null or status = p_status) order by requested_at desc limit 300) c
    join public.employee_master em on em.id = c.person_id
    where public.cms_can('attendance', 'V', private.cms_canon(em.company_code)));
end $$;

create or replace function public.cms_att_devices_list(p_status text default null)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  perform private.cms_require('attendance', 'V');
  return (select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'person_id', d.person_id, 'name', em.employee_name, 'employee_id', em.employee_id, 'label', d.label,
      'status', d.status, 'first_seen', d.first_seen, 'last_seen', d.last_seen, 'decided_by_name', d.decided_by_name, 'decided_at', d.decided_at, 'decision_note', d.decision_note)
      order by (d.status = 'pending') desc, em.employee_name, d.last_seen desc), '[]'::jsonb)
    from public.cms_att_devices d join public.employee_master em on em.id = d.person_id
    where (p_status is null or d.status = p_status) and public.cms_can('attendance', 'V', private.cms_canon(em.company_code)));
end $$;

-- approve a new phone (optionally removing the old ones) or remove a phone
create or replace function public.cms_att_device_decide(p_id uuid, p_action text, p_note text default null)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare d public.cms_att_devices; em public.employee_master;
begin
  select * into d from public.cms_att_devices where id = p_id for update;
  if d.id is null then raise exception 'Phone not found.'; end if;
  select * into em from public.employee_master where id = d.person_id;
  perform private.cms_require('attendance', 'E', private.cms_canon(em.company_code));
  if p_action not in ('approve','approve_replace','revoke') then raise exception 'Unknown action.'; end if;
  if p_action = 'approve_replace' then
    update public.cms_att_devices set status = 'revoked', decided_by = auth.uid(), decided_by_name = private.cms_my_name(), decided_at = now(), decision_note = 'Replaced by a new phone'
    where person_id = d.person_id and status = 'active' and id <> d.id;
  end if;
  update public.cms_att_devices set status = case when p_action = 'revoke' then 'revoked' else 'active' end,
    decided_by = auth.uid(), decided_by_name = private.cms_my_name(), decided_at = now(), decision_note = nullif(btrim(p_note), '') where id = d.id;
  perform private.cms_log(p_action, 'attendance_device', d.id::text, private.cms_canon(em.company_code), format('Attendance phone %s for %s', replace(p_action, '_', ' and '), em.employee_name), '{}'::jsonb);
end $$;

-- sites, people and settings
create or replace function public.cms_att_setup()
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  perform private.cms_require('attendance', 'V');
  return jsonb_build_object('can_edit', public.cms_can('attendance', 'E'),
    'sites', (select coalesce(jsonb_agg(to_jsonb(s) - 'updated_by' || jsonb_build_object('work_start', to_char(s.work_start, 'HH24:MI'), 'work_end', to_char(s.work_end, 'HH24:MI'),
                'staff', (select count(*) from public.employee_master em where em.employment_status = 'active' and private.cms_att_plan(em.id)->>'site_id' = s.id::text)) order by s.sort_order), '[]'::jsonb)
              from public.cms_att_sites s),
    'settings', (select jsonb_object_agg(key, value) from public.cms_att_settings),
    'people', (select coalesce(jsonb_agg(jsonb_build_object('person_id', em.id, 'name', em.employee_name, 'employee_id', em.employee_id, 'department', em.department,
                'company', private.cms_canon(em.company_code), 'position', em.approved_job_title, 'employment_type', em.employment_type,
                'plan', private.cms_att_plan(em.id), 'override', (select to_jsonb(ap) - 'updated_by' from public.cms_att_people ap where ap.person_id = em.id),
                'director', private.cms_att_is_director(em.id), 'self_on', private.cms_self_on(em.id, 'attendance'), 'leave_on', private.cms_self_on(em.id, 'leave'),
                'linked', exists (select 1 from public.cms_user_links l where l.employee_master_id = em.id),
                'consent', (select max(accepted_at) from public.cms_att_consents c where c.person_id = em.id),
                'phones', (select count(*) from public.cms_att_devices dv where dv.person_id = em.id and dv.status = 'active')) order by em.department nulls last, em.employee_name), '[]'::jsonb)
               from public.employee_master em where em.employment_status = 'active' and public.cms_can('attendance', 'V', private.cms_canon(em.company_code))));
end $$;

create or replace function public.cms_att_site_save(p_id uuid, p jsonb)
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare sid uuid := p_id; old public.cms_att_sites;
begin
  perform private.cms_require('attendance', 'E');
  if nullif(btrim(p->>'name'), '') is null then raise exception 'Give the site a name.'; end if;
  if (p->>'lat') is null or (p->>'lng') is null then raise exception 'Place the pin on the map.'; end if;
  if (p->>'work_end')::time <= (p->>'work_start')::time then raise exception 'The end time must be after the start time.'; end if;
  if sid is null then
    insert into public.cms_att_sites (code, name, address, unit_codes, lat, lng, pin_set, radius_m, outside_policy, work_start, work_end, work_days, break_min, is_active, sort_order, updated_by)
    values (upper(regexp_replace(coalesce(nullif(p->>'code', ''), p->>'name'), '[^A-Za-z0-9]+', '_', 'g')), btrim(p->>'name'), p->>'address',
      coalesce(array(select jsonb_array_elements_text(p->'unit_codes')), '{}'), (p->>'lat')::double precision, (p->>'lng')::double precision, coalesce((p->>'pin_set')::boolean, true),
      coalesce((p->>'radius_m')::int, 150), coalesce(p->>'outside_policy', 'block'), (p->>'work_start')::time, (p->>'work_end')::time,
      coalesce(array(select jsonb_array_elements_text(p->'work_days')::int), '{1,2,3,4,5}'), coalesce((p->>'break_min')::int, 60), coalesce((p->>'is_active')::boolean, true), 100, auth.uid())
    returning id into sid;
  else
    select * into old from public.cms_att_sites where id = sid;
    if old.id is null then raise exception 'Site not found.'; end if;
    update public.cms_att_sites set name = btrim(p->>'name'), address = p->>'address', unit_codes = coalesce(array(select jsonb_array_elements_text(p->'unit_codes')), '{}'),
      lat = (p->>'lat')::double precision, lng = (p->>'lng')::double precision, pin_set = coalesce((p->>'pin_set')::boolean, pin_set),
      radius_m = coalesce((p->>'radius_m')::int, radius_m), outside_policy = coalesce(p->>'outside_policy', outside_policy),
      work_start = (p->>'work_start')::time, work_end = (p->>'work_end')::time, work_days = coalesce(array(select jsonb_array_elements_text(p->'work_days')::int), work_days),
      break_min = coalesce((p->>'break_min')::int, break_min), is_active = coalesce((p->>'is_active')::boolean, is_active), updated_at = now(), updated_by = auth.uid()
    where id = sid;
  end if;
  perform private.cms_log(case when p_id is null then 'create' else 'update' end, 'attendance_site', sid::text, null, format('Attendance site %s saved', p->>'name'), p);
  return sid;
end $$;

create or replace function public.cms_att_person_save(p_person uuid, p jsonb)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare em public.employee_master;
begin
  select * into em from public.employee_master where id = p_person;
  if em.id is null then raise exception 'Person not found.'; end if;
  perform private.cms_require('attendance', 'E', private.cms_canon(em.company_code));
  if (p->>'work_start') is not null and (p->>'work_end') is not null and (p->>'work_end')::time <= (p->>'work_start')::time then raise exception 'The end time must be after the start time.'; end if;
  insert into public.cms_att_people (person_id, required, site_id, work_start, work_end, work_days, note, updated_at, updated_by)
  values (p_person, coalesce((p->>'required')::boolean, true), nullif(p->>'site_id', '')::uuid, nullif(p->>'work_start', '')::time, nullif(p->>'work_end', '')::time,
          case when jsonb_typeof(p->'work_days') = 'array' and jsonb_array_length(p->'work_days') > 0 then array(select jsonb_array_elements_text(p->'work_days')::int) end,
          nullif(btrim(p->>'note'), ''), now(), auth.uid())
  on conflict (person_id) do update set required = excluded.required, site_id = excluded.site_id, work_start = excluded.work_start, work_end = excluded.work_end,
    work_days = excluded.work_days, note = excluded.note, updated_at = now(), updated_by = auth.uid();
  perform private.cms_log('update', 'attendance_person', p_person::text, private.cms_canon(em.company_code), format('Attendance plan for %s saved', em.employee_name), p);
end $$;

create or replace function public.cms_att_settings_save(p jsonb)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare k text;
begin
  perform private.cms_require('attendance', 'A');
  for k in select jsonb_object_keys(p) loop
    if k not in ('grace_minutes','new_device','accuracy_flag_m','accuracy_tolerance_m','directors_exempt') then raise exception 'Unknown setting %.', k; end if;
    update public.cms_att_settings set value = p->k, updated_at = now(), updated_by = auth.uid() where key = k;
  end loop;
  perform private.cms_log('update', 'attendance_settings', null, null, 'Attendance settings saved', p);
end $$;

-- switch My Attendance (and optionally My Leave) on for everyone who clocks in and has a CMS login
create or replace function public.cms_att_enable_all(p_leave boolean default true)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare n_att int := 0; n_leave int := 0; r record;
begin
  perform private.cms_require('attendance', 'A');
  perform private.cms_require('selfservice.parts', 'V');
  for r in select em.id from public.employee_master em where em.employment_status = 'active' and (private.cms_att_plan(em.id)->>'required')::boolean
             and public.cms_can('attendance', 'E', private.cms_canon(em.company_code)) loop
    if not private.cms_self_on(r.id, 'attendance') then
      insert into public.cms_self_access (person_id, part, enabled, changed_by, changed_at) values (r.id, 'attendance', true, auth.uid(), now())
      on conflict (person_id, part) do update set enabled = true, changed_by = auth.uid(), changed_at = now();
      n_att := n_att + 1;
    end if;
    if p_leave and not private.cms_self_on(r.id, 'leave') then
      insert into public.cms_self_access (person_id, part, enabled, changed_by, changed_at) values (r.id, 'leave', true, auth.uid(), now())
      on conflict (person_id, part) do update set enabled = true, changed_by = auth.uid(), changed_at = now();
      n_leave := n_leave + 1;
    end if;
  end loop;
  perform private.cms_log('update', 'self_access', null, null, format('Attendance switched on for %s people, leave for %s', n_att, n_leave), '{}'::jsonb);
  return jsonb_build_object('attendance', n_att, 'leave', n_leave);
end $$;

-- bell / dashboard counts
create or replace function public.cms_att_pending()
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare me uuid := private.cms_me(); hr boolean := public.cms_can('attendance', 'V');
begin
  return jsonb_build_object(
    'my_open', case when me is not null and private.cms_self_on(me, 'attendance') then
       (select kind = 'in' from public.cms_att_records where person_id = me and not voided and at > now() - interval '18 hours' order by at desc limit 1) end,
    'to_approve', (select count(*) from public.cms_att_corrections c where c.status = 'pending' and c.person_id <> me and private.cms_att_is_above(c.person_id, me)),
    'hr_corrections', case when hr then (select count(*) from public.cms_att_corrections c join public.employee_master em on em.id = c.person_id
                         where c.status = 'pending' and public.cms_can('attendance', 'A', private.cms_canon(em.company_code))) else 0 end,
    'hr_devices', case when hr then (select count(*) from public.cms_att_devices d join public.employee_master em on em.id = d.person_id
                     where d.status = 'pending' and public.cms_can('attendance', 'E', private.cms_canon(em.company_code))) else 0 end);
end $$;

-- ------------------------------------------------------------------ grants: functions only (no table access from the browser)
do $g$ declare f text;
begin
  foreach f in array array['cms_att_me(text, date)', 'cms_att_consent(text, text)', 'cms_att_clock(text, double precision, double precision, numeric, text, text, text)',
    'cms_att_correction_request(date, text, time, text, uuid)', 'cms_att_correction_cancel(uuid)', 'cms_att_correction_decide(uuid, boolean, text)',
    'cms_att_board(date, uuid)', 'cms_att_records_list(date, date, uuid, uuid)', 'cms_att_hr_correct(uuid, date, text, time, text, uuid)', 'cms_att_void(uuid, text)',
    'cms_att_corrections_list(text)', 'cms_att_devices_list(text)', 'cms_att_device_decide(uuid, text, text)', 'cms_att_setup()', 'cms_att_site_save(uuid, jsonb)',
    'cms_att_person_save(uuid, jsonb)', 'cms_att_settings_save(jsonb)', 'cms_att_enable_all(boolean)', 'cms_att_pending()'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $g$;

-- ------------------------------------------------------------------ the two functions that list self-service parts accept "attendance"
-- (patched in place from their current definitions)
do $m$
declare d text;
begin
  select pg_get_functiondef('public.cms_self_set(uuid[], text, boolean)'::regprocedure) into d;
  if position('''claims_tec'',''rewards'') then raise' in d) > 0 then
    execute replace(d, '''claims_tec'',''rewards'') then raise', '''claims_tec'',''rewards'',''attendance'') then raise'); end if;
  select pg_get_functiondef('public.cms_invite_defaults_set(jsonb)'::regprocedure) into d;
  if position('''claims_tec'', ''rewards'') limit 1' in d) > 0 then
    execute replace(d, '''claims_tec'', ''rewards'') limit 1', '''claims_tec'', ''rewards'', ''attendance'') limit 1'); end if;
end $m$;
