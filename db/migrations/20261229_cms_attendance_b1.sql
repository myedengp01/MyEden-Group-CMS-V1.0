-- PRI-012 · phase B (v2026.12.29) — part 1: tables, settings, permissions, expected hours, the day
-- CLC 29 Dec 2026:
--  B1 clock in at other centres: admins / directors any centre by default; others by permission (per role "attendance.anycentre" or per person,
--     with a reason and an optional period from whoever opens it); staff give a reason at each clock-in at another centre (admins / directors skip)
--  B2 buttons green / light red / red; a light-red or red tap needs a reason and becomes a request to the HOD / PIC (reporting line, then the
--     centre's PIC, then HR), bell + email; early clock-out needs a reason too; approved = excused, rejected = stands
--  B3 a working day with no clock-in and no leave is tagged at midnight: annual leave if there is a balance, else unpaid leave, for HR to confirm
--     at payroll; the staff member is told and can say it is wrong. Half-day leave moves the start / end; pending leave is not absence;
--     leave by the hour reduces the lateness
--  B4 going out on duty: location (on) at out, each "Tag my location" and back; photo of a signboard / landmark (off; when on: each tag,
--     out / back off), kept 90 days
--  B5 mileage claim prompt (off), receipt prompt after a purchase outing (off), expected return time (+15 min grace), photo when clocking in
--     outside the area / at another centre (off), saving on the phone when offline, team outings view (permission)

-- ------------------------------------------------------------------ columns and tables
alter table public.cms_att_records drop constraint if exists cms_att_records_kind_check;
alter table public.cms_att_records add constraint cms_att_records_kind_check check (kind in ('in','out','lunch_out','lunch_in','duty_out','duty_back','duty_tag'));
alter table public.cms_att_records add column if not exists expected_back timestamptz;
alter table public.cms_att_records add column if not exists photo_path text;
alter table public.cms_att_records add column if not exists client_at timestamptz;
alter table public.cms_att_records add column if not exists request_id uuid;
alter table public.cms_att_sites add column if not exists pic_person_id uuid references public.employee_master(id) on delete set null;
alter table public.cms_att_sites add column if not exists duty_photo boolean;
alter table public.cms_att_people add column if not exists duty_photo boolean;

create table if not exists public.cms_att_requests (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references public.employee_master(id) on delete cascade,
  work_date date not null,
  kind text not null check (kind in ('late_in','early_out','late_out','absent')),
  record_id uuid,
  absence_id uuid,
  minutes int,
  reason text not null,
  status text not null default 'pending' check (status in ('pending','approved','rejected','cancelled')),
  approver_id uuid references public.employee_master(id) on delete set null,
  approver_kind text,
  decided_by uuid, decided_by_name text, decided_at timestamptz, decision_note text,
  created_at timestamptz not null default now(),
  notified_at timestamptz, decided_notified_at timestamptz,
  is_test boolean not null default false
);
create index if not exists cms_att_requests_person on public.cms_att_requests (person_id, work_date);
create index if not exists cms_att_requests_pending on public.cms_att_requests (status) where status = 'pending';
alter table public.cms_att_requests enable row level security;

create table if not exists public.cms_att_absences (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references public.employee_master(id) on delete cascade,
  work_date date not null,
  days numeric not null default 1,
  status text not null default 'proposed' check (status in ('proposed','disputed','excused')),
  reply text, replied_at timestamptz, request_id uuid,
  notified_at timestamptz,
  created_at timestamptz not null default now(),
  is_test boolean not null default false,
  unique (person_id, work_date)
);
alter table public.cms_att_absences enable row level security;

create table if not exists public.cms_att_centre_grants (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references public.employee_master(id) on delete cascade,
  site_ids uuid[],                       -- null = any centre
  date_from date not null,
  date_to date,
  reason text not null,
  granted_by uuid, granted_by_name text, granted_at timestamptz not null default now(),
  revoked_at timestamptz, revoked_by uuid, revoke_reason text
);
create index if not exists cms_att_centre_grants_person on public.cms_att_centre_grants (person_id);
alter table public.cms_att_centre_grants enable row level security;

drop trigger if exists cms_att_requests_test on public.cms_att_requests;
create trigger cms_att_requests_test before insert on public.cms_att_requests for each row execute function private.cms_att_mark_test();
drop trigger if exists cms_att_absences_test on public.cms_att_absences;
create trigger cms_att_absences_test before insert on public.cms_att_absences for each row execute function private.cms_att_mark_test();

insert into public.cms_att_settings (key, value) values
  ('out_grace_min', '0'::jsonb),
  ('duty_gps_required', 'true'::jsonb),
  ('duty_photo', '{"on": false, "tag": true, "out": false, "back": false}'::jsonb),
  ('photo_keep_days', '90'::jsonb),
  ('clockin_photo_outside', 'false'::jsonb),
  ('duty_mileage_prompt', 'false'::jsonb),
  ('duty_receipt_prompt', 'false'::jsonb),
  ('duty_back_grace_min', '15'::jsonb),
  ('offline_queue', 'true'::jsonb),
  ('offline_max_min', '120'::jsonb)
on conflict (key) do nothing;

-- permissions: clock in at any centre (special, by role); team outings view (special)
insert into public.cms_modules (code, label, grp, phase, sort_order, kind, parent, acts, description, from_phase, locked) values
  ('attendance.anycentre', 'Clock in at any centre', 'Time & Leave', 6, 1030, 'special', 'attendance', 'V', 'Clock in / out at any centre, not only the person''s own (no reason asked for admins and directors)', null, false),
  ('attendance.team_outings', 'See who is out on duty', 'Time & Leave', 6, 1031, 'special', 'attendance', 'V', 'See the people below you (or everyone, with Attendance view) who are out on duty now, with their tagged locations', null, false)
on conflict (code) do nothing;
insert into public.cms_role_permissions (role_code, module_code, actions) values
  ('super_admin', 'attendance.anycentre', 'V'), ('admin', 'attendance.anycentre', 'V'), ('director', 'attendance.anycentre', 'V'),
  ('super_admin', 'attendance.team_outings', 'V'), ('admin', 'attendance.team_outings', 'V'), ('director', 'attendance.team_outings', 'V'), ('hr', 'attendance.team_outings', 'V')
on conflict (role_code, module_code) do nothing;
insert into public.cms_role_permission_defaults (role_code, module_code, actions) values
  ('super_admin', 'attendance.anycentre', 'V'), ('admin', 'attendance.anycentre', 'V'), ('director', 'attendance.anycentre', 'V'),
  ('super_admin', 'attendance.team_outings', 'V'), ('admin', 'attendance.team_outings', 'V'), ('director', 'attendance.team_outings', 'V'), ('hr', 'attendance.team_outings', 'V')
on conflict (role_code, module_code) do nothing;

-- ------------------------------------------------------------------ helpers
-- roles of a person (through their login)
create or replace function private.cms_att_has_role(p uuid, roles text[]) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from public.cms_user_links l join public.cms_user_roles ur on ur.user_id = l.user_id
                 where l.employee_master_id = p and ur.is_active and ur.revoked_at is null and ur.role_code = any (roles))
$$;
-- admins and directors: no reason at another centre
create or replace function private.cms_att_exempt(p uuid) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select private.cms_att_has_role(p, array['super_admin','admin','director'])
$$;
-- any centre through a role (super admin always)
create or replace function private.cms_att_role_any(p uuid) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select private.cms_att_has_role(p, array['super_admin'])
      or exists (select 1 from public.cms_user_links l join public.cms_user_roles ur on ur.user_id = l.user_id
                 join public.cms_role_permissions rp on rp.role_code = ur.role_code and rp.module_code = 'attendance.anycentre' and position('V' in rp.actions) > 0
                 where l.employee_master_id = p and ur.is_active and ur.revoked_at is null)
$$;
-- other centres allowed on a day: {any: bool, sites: uuid[]}
create or replace function private.cms_att_centres(p uuid, d date) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  with g as (select * from public.cms_att_centre_grants where person_id = p and revoked_at is null and date_from <= d and (date_to is null or date_to >= d))
  select jsonb_build_object('any', private.cms_att_role_any(p) or exists (select 1 from g where site_ids is null),
    'by_role', private.cms_att_role_any(p),
    'sites', coalesce((select jsonb_agg(distinct s) from g, unnest(g.site_ids) s), '[]'::jsonb))
$$;
-- the HOD / PIC who approves a person's requests: reporting line, then the centre's PIC, else HR (null)
create or replace function private.cms_att_approver(p uuid) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare r uuid; pic uuid;
begin
  select em.reports_to_id into r from public.employee_master em where em.id = p;
  if r is not null and r <> p and exists (select 1 from public.employee_master x where x.id = r and x.employment_status = 'active') then
    return jsonb_build_object('person_id', r, 'kind', 'reports_to', 'name', (select employee_name from public.employee_master where id = r));
  end if;
  select s.pic_person_id into pic from public.cms_att_sites s where s.id = (private.cms_att_plan(p)->>'site_id')::uuid;
  if pic is not null and pic <> p then
    return jsonb_build_object('person_id', pic, 'kind', 'pic', 'name', (select employee_name from public.employee_master where id = pic));
  end if;
  return jsonb_build_object('person_id', null, 'kind', 'hr', 'name', 'HR');
end $$;

-- what is expected of a person on a day: working day, holiday, full / half-day leave, leave by the hour, pending leave, start and end
create or replace function private.cms_att_expect(p uuid, d date) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare pl jsonb := private.cms_att_plan(p); hol text; workday boolean; full_leave text; half text; half_type text; hrs numeric := 0; pend text;
  s timestamptz; e timestamptz; mid timestamptz;
begin
  select h.name into hol from public.eppd_holidays h where h.holiday_date = d and h.is_active and coalesce(h.scope, 'Johor') in ('Johor', 'National', 'All', 'national', 'all') limit 1;
  workday := extract(isodow from d)::int in (select jsonb_array_elements_text(pl->'work_days')::int);
  -- payroll leave records: a whole day (or a range) = on leave; a half day = am / pm; hours = leave by the hour (e.g. unpaid hours)
  select l.leave_type into full_leave from public.eppd_leave_records l join public.eppd_employees ee on ee.id = l.employee_id
   where ee.employee_master_id = p and coalesce(l.status, 'taken') = 'taken' and d between l.date_from and coalesce(l.date_to, l.date_from)
     and coalesce(l.half_day, 'none') = 'none' and l.hours is null and coalesce(l.days, 1) > 0 order by l.id limit 1;
  if full_leave is null then
    select l.half_day, l.leave_type into half, half_type from public.eppd_leave_records l join public.eppd_employees ee on ee.id = l.employee_id
     where ee.employee_master_id = p and coalesce(l.status, 'taken') = 'taken' and d between l.date_from and coalesce(l.date_to, l.date_from)
       and l.half_day in ('am', 'pm') order by l.id limit 1;
  end if;
  select coalesce(sum(l.hours), 0) into hrs from public.eppd_leave_records l join public.eppd_employees ee on ee.id = l.employee_id
   where ee.employee_master_id = p and coalesce(l.status, 'taken') = 'taken' and l.date_from = d and l.hours is not null and coalesce(l.source, '') <> 'attendance';
  -- CMS leave requests: approved = leave (half day = side unknown), pending = leave pending
  if full_leave is null and half is null then
    select q.leave_type, case when q.half_day then 'half' end into full_leave, half from public.cms_leave_requests q
     where q.person_id = p and q.status = 'approved' and d between q.date_from and q.date_to order by q.requested_at limit 1;
    if half = 'half' then half_type := full_leave; full_leave := null; end if;
  end if;
  if full_leave is null then
    select q.leave_type into pend from public.cms_leave_requests q where q.person_id = p and q.status = 'pending' and d between q.date_from and q.date_to limit 1;
  end if;
  if pl->>'work_start' is not null and pl->>'work_end' is not null then
    s := (d + (pl->>'work_start')::time) at time zone 'Asia/Kuala_Lumpur';
    e := (d + (pl->>'work_end')::time) at time zone 'Asia/Kuala_Lumpur';
    mid := s + (e - s) / 2;
    if half = 'am' then s := mid; elsif half = 'pm' then e := mid; end if;
  end if;
  return jsonb_build_object('workday', workday, 'holiday', hol, 'leave', full_leave, 'half', half, 'half_type', half_type, 'hours_off', hrs,
    'pending', pend, 'start_ts', s, 'end_ts', e, 'mid_ts', mid, 'required', (pl->>'required')::boolean,
    'counts', workday and hol is null and full_leave is null);
end $$;

-- minutes late for a clock-in time (after grace, leave by the hour and an approved request); 0 when not counted
create or replace function private.cms_att_late_calc(p uuid, d date, fi timestamptz, p_ignore_excuse boolean default false) returns int language plpgsql stable security definer set search_path = public, pg_temp as $$
declare x jsonb := private.cms_att_expect(p, d); s timestamptz; m int; grace int := coalesce((private.cms_att_set('grace_minutes'))::int, 0);
begin
  if fi is null or not (x->>'counts')::boolean or x->>'start_ts' is null then return 0; end if;
  s := (x->>'start_ts')::timestamptz;
  if x->>'half' = 'half' and fi <= (x->>'mid_ts')::timestamptz then return 0; end if;     -- approved half day, side unknown: in by mid-day is fine
  if x->>'half' = 'half' then s := (x->>'mid_ts')::timestamptz; end if;
  if fi <= s + make_interval(mins => grace) then return 0; end if;
  m := ceil(extract(epoch from (fi - s)) / 60)::int - round(coalesce((x->>'hours_off')::numeric, 0) * 60)::int;
  if m <= 0 then return 0; end if;
  if not p_ignore_excuse and exists (select 1 from public.cms_att_requests q where q.person_id = p and q.work_date = d and q.kind = 'late_in' and q.status = 'approved') then return 0; end if;
  return m;
end $$;

-- ------------------------------------------------------------------ the day
create or replace function private.cms_att_day(p uuid, d date) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare pl jsonb := private.cms_att_plan(p); x jsonb := private.cms_att_expect(p, d); recs jsonb; first_in timestamptz; last_out timestamptz; last_rec record; st text;
  late int := 0; late_raw int := 0; early int := 0; early_raw int := 0; worked int; brk int := coalesce((pl->>'break_min')::int, 60);
  brk_after int := coalesce((private.cms_att_set('break_after_min'))::int, 300); lunch_min int := 0; lunch_open boolean := false;
  duty jsonb := '[]'::jsonb; duty_open boolean := false; duty_overdue boolean := false; tags jsonb := '[]'::jsonb;
  overdue int := coalesce((private.cms_att_set('duty_overdue_min'))::int, 120); back_grace int := coalesce((private.cms_att_set('duty_back_grace_min'))::int, 15);
  r record; lo timestamptz; dout record; e_ts timestamptz; reqs jsonb; at_site text;
begin
  select coalesce(jsonb_agg(jsonb_build_object('id', r2.id, 'kind', r2.kind, 'at', r2.at, 'flags', r2.flags, 'reason', r2.reason, 'source', r2.source,
           'distance_m', round(r2.distance_m), 'accuracy_m', round(r2.accuracy_m), 'inside', r2.inside, 'site', s2.name, 'site_id', r2.site_id,
           'lat', r2.lat, 'lng', r2.lng, 'photo', r2.photo_path, 'expected_back', r2.expected_back, 'request_id', r2.request_id) order by r2.at), '[]'::jsonb),
         min(r2.at) filter (where r2.kind = 'in'), max(r2.at) filter (where r2.kind = 'out')
    into recs, first_in, last_out from public.cms_att_records r2 left join public.cms_att_sites s2 on s2.id = r2.site_id
   where r2.person_id = p and r2.work_date = d and not r2.voided;
  select x2.kind, x2.at into last_rec from public.cms_att_records x2 where x2.person_id = p and x2.work_date = d and not x2.voided and x2.kind in ('in','out') order by x2.at desc limit 1;
  for r in select y.kind, y.at, y.reason, y.lat, y.lng, y.expected_back, y.photo_path from public.cms_att_records y where y.person_id = p and y.work_date = d and not y.voided
           and y.kind in ('lunch_out','lunch_in','duty_out','duty_back','duty_tag') order by y.at loop
    if r.kind = 'lunch_out' then lo := r.at; lunch_open := true;
    elsif r.kind = 'lunch_in' and lo is not null then lunch_min := lunch_min + ceil(extract(epoch from (r.at - lo)) / 60)::int; lo := null; lunch_open := false;
    elsif r.kind = 'duty_out' then dout := r; duty_open := true; tags := '[]'::jsonb;
    elsif r.kind = 'duty_tag' and duty_open then tags := tags || jsonb_build_object('at', r.at, 'lat', r.lat, 'lng', r.lng, 'note', r.reason, 'photo', r.photo_path);
    elsif r.kind = 'duty_back' and duty_open then
      duty := duty || jsonb_build_object('out', dout.at, 'back', r.at, 'reason', dout.reason, 'minutes', ceil(extract(epoch from (r.at - dout.at)) / 60)::int,
        'expected_back', dout.expected_back, 'out_lat', dout.lat, 'out_lng', dout.lng, 'back_lat', r.lat, 'back_lng', r.lng, 'tags', tags,
        'late_back', dout.expected_back is not null and r.at > dout.expected_back + make_interval(mins => back_grace));
      duty_open := false; tags := '[]'::jsonb;
    end if;
  end loop;
  if duty_open then
    duty := duty || jsonb_build_object('out', dout.at, 'back', null, 'reason', dout.reason, 'minutes', ceil(extract(epoch from (now() - dout.at)) / 60)::int,
      'expected_back', dout.expected_back, 'out_lat', dout.lat, 'out_lng', dout.lng, 'tags', tags);
    duty_overdue := case when dout.expected_back is not null then now() > dout.expected_back + make_interval(mins => back_grace) else now() - dout.at > make_interval(mins => overdue) end;
  end if;
  if last_rec.kind is distinct from 'in' then lunch_open := false; duty_open := false; duty_overdue := false; end if;
  if first_in is not null and last_out is not null and last_out > first_in then
    worked := ceil(extract(epoch from (last_out - first_in)) / 60)::int;
    if worked >= brk_after then worked := worked - brk; end if;
  end if;
  late_raw := private.cms_att_late_calc(p, d, first_in, true);
  late := private.cms_att_late_calc(p, d, first_in, false);
  e_ts := (x->>'end_ts')::timestamptz;
  if x->>'half' = 'half' then e_ts := (x->>'mid_ts')::timestamptz; end if;
  if last_rec.kind = 'out' and (x->>'counts')::boolean and e_ts is not null and last_out < e_ts then
    early_raw := ceil(extract(epoch from (e_ts - last_out)) / 60)::int;
    early := case when exists (select 1 from public.cms_att_requests q where q.person_id = p and q.work_date = d and q.kind = 'early_out' and q.status = 'approved') then 0 else early_raw end;
  end if;
  select s3.name into at_site from public.cms_att_records r3 join public.cms_att_sites s3 on s3.id = r3.site_id
   where r3.person_id = p and r3.work_date = d and not r3.voided and r3.kind = 'in' and r3.site_id is distinct from (pl->>'site_id')::uuid order by r3.at limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'kind', q.kind, 'status', q.status, 'minutes', q.minutes, 'reason', q.reason) order by q.created_at), '[]'::jsonb)
    into reqs from public.cms_att_requests q where q.person_id = p and q.work_date = d and q.status <> 'cancelled';
  st := case
    when last_rec.kind = 'in' and d < private.cms_att_today() then 'no_out'
    when last_rec.kind = 'in' and duty_open then 'duty'
    when last_rec.kind = 'in' and lunch_open then 'lunch'
    when last_rec.kind = 'in' then 'in'
    when last_rec.kind = 'out' then 'out'
    when x->>'leave' is not null then 'leave'
    when x->>'holiday' is not null then 'holiday'
    when not (x->>'workday')::boolean then 'off'
    when d > private.cms_att_today() then 'future'
    when d = private.cms_att_today() and x->>'start_ts' is not null and now() < (x->>'start_ts')::timestamptz then 'not_yet'
    when x->>'pending' is not null then 'leave_pending'
    else 'absent' end;
  return jsonb_build_object('date', d, 'status', st, 'late_min', late, 'late_raw', late_raw, 'late_excused', late_raw > 0 and late = 0,
    'early_min', early, 'early_raw', early_raw, 'first_in', first_in, 'last_out', last_out,
    'worked_min', worked, 'break_min', case when worked is not null and extract(epoch from (last_out - first_in)) / 60 >= brk_after then brk else 0 end,
    'lunch_min', lunch_min, 'duty', duty, 'duty_open', duty_open, 'duty_overdue', duty_overdue,
    'leave', x->>'leave', 'half', x->>'half', 'half_type', x->>'half_type', 'hours_off', x->'hours_off', 'pending_leave', x->>'pending',
    'holiday', x->>'holiday', 'workday', (x->>'workday')::boolean, 'records', recs, 'requests', reqs, 'at_site', at_site,
    'absent_days', case when st = 'absent' then case when x->>'half' is not null then 0.5 else 1 end end,
    'flagged', duty_overdue or exists (select 1 from jsonb_array_elements(recs) z where jsonb_array_length(z->'flags') > 0
                 and not (z->'flags' ? 'not_required' and jsonb_array_length(z->'flags') = 1)),
    'work_start', to_char(((x->>'start_ts')::timestamptz) at time zone 'Asia/Kuala_Lumpur', 'HH24:MI'),
    'work_end', to_char(((x->>'end_ts')::timestamptz) at time zone 'Asia/Kuala_Lumpur', 'HH24:MI'),
    'start_ts', x->'start_ts', 'end_ts', x->'end_ts');
end $$;

-- lateness of a month: the same rule as the day (half days, hours off, approved requests)
create or replace function private.cms_att_month_late(p uuid, m date) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  with days as (select r.work_date d, min(r.at) fi from public.cms_att_records r where r.person_id = p and not r.voided and r.kind = 'in'
                  and r.work_date between date_trunc('month', m)::date and least((date_trunc('month', m) + interval '1 month - 1 day')::date, private.cms_att_today())
                group by r.work_date),
  late as (select d, private.cms_att_late_calc(p, d, fi) mins from days)
  select jsonb_build_object('count', count(*) filter (where mins > 0), 'minutes', coalesce(sum(mins) filter (where mins > 0), 0)) from late
$$;
