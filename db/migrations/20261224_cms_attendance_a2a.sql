-- MyEden Group CMS V1.0 · PRI-012 phase A2a · lunch log, going out on duty, worked hours, lateness totals, test access
-- CLC (24 Dec 2026): a fixed break is deducted automatically; staff who tap lunch out / back are only logged. "Going out on duty"
-- with a reason (suggested reasons, addable / editable), location at out and back; counts as working time. Lateness warning every
-- day with the month's total. Admins and directors may use My Attendance to test; directors still do not have to clock in.

alter table public.cms_att_records drop constraint if exists cms_att_records_kind_check;
alter table public.cms_att_records add constraint cms_att_records_kind_check check (kind in ('in','out','lunch_out','lunch_in','duty_out','duty_back'));
alter table public.cms_att_people add column if not exists break_min int check (break_min between 0 and 240);

insert into public.cms_att_settings (key, value) values
  ('duty_reasons', '["Purchase","Bank","Outing with the children","HQ / other centre","Training","Other"]'::jsonb),
  ('duty_overdue_min', '120'::jsonb),             -- out on duty longer than this is marked for HR
  ('break_after_min', '300'::jsonb),              -- the fixed break is deducted when the day is at least this long (5 hours)
  ('late_warning_daily', 'true'::jsonb),          -- staff see a warning on each late day with the month's total
  ('reminder_before_start_min', '5'::jsonb),      -- A2c: reminder before the start time
  ('reminder_before_end_min', '5'::jsonb)         -- A2c: reminder before the end time
on conflict (key) do nothing;

-- the plan now carries the break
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
    'break_min', coalesce((select break_min from ap), (select break_min from st), 60),
    'hours_from', case when (select work_start from ap) is not null then 'person' when (select working_from from em) is not null then 'employee record' else 'centre' end)
$$;

-- one day: status (in, lunch, duty …), first in, last out, worked minutes after the fixed break, lunch log, outings, late minutes
create or replace function private.cms_att_day(p uuid, d date) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare pl jsonb := private.cms_att_plan(p); recs jsonb; first_in timestamptz; last_out timestamptz; last_rec record; st text; late int := 0;
  start_ts timestamptz; grace int := coalesce((private.cms_att_set('grace_minutes'))::int, 0); on_leave text; hol text; workday boolean;
  worked int; brk int := coalesce((pl->>'break_min')::int, 60); brk_after int := coalesce((private.cms_att_set('break_after_min'))::int, 300);
  lunch_min int := 0; lunch_open boolean := false; duty jsonb := '[]'::jsonb; duty_open boolean := false; duty_overdue boolean := false;
  overdue int := coalesce((private.cms_att_set('duty_overdue_min'))::int, 120); r record; lo timestamptz; dout record;
begin
  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'kind', x.kind, 'at', x.at, 'flags', x.flags, 'reason', x.reason, 'source', x.source,
           'distance_m', round(x.distance_m), 'accuracy_m', round(x.accuracy_m), 'inside', x.inside) order by x.at), '[]'::jsonb),
         min(x.at) filter (where x.kind = 'in'), max(x.at) filter (where x.kind = 'out')
    into recs, first_in, last_out from public.cms_att_records x where x.person_id = p and x.work_date = d and not x.voided;
  select x.kind, x.at into last_rec from public.cms_att_records x where x.person_id = p and x.work_date = d and not x.voided and x.kind in ('in','out') order by x.at desc limit 1;
  -- lunch log and outings (in time order)
  for r in select x.kind, x.at, x.reason, x.lat, x.lng from public.cms_att_records x where x.person_id = p and x.work_date = d and not x.voided
           and x.kind in ('lunch_out','lunch_in','duty_out','duty_back') order by x.at loop
    if r.kind = 'lunch_out' then lo := r.at; lunch_open := true;
    elsif r.kind = 'lunch_in' and lo is not null then lunch_min := lunch_min + ceil(extract(epoch from (r.at - lo)) / 60)::int; lo := null; lunch_open := false;
    elsif r.kind = 'duty_out' then dout := r; duty_open := true;
    elsif r.kind = 'duty_back' and duty_open then
      duty := duty || jsonb_build_object('out', dout.at, 'back', r.at, 'reason', dout.reason, 'minutes', ceil(extract(epoch from (r.at - dout.at)) / 60)::int); duty_open := false;
    end if;
  end loop;
  if duty_open then
    duty := duty || jsonb_build_object('out', dout.at, 'back', null, 'reason', dout.reason, 'minutes', ceil(extract(epoch from (now() - dout.at)) / 60)::int);
    duty_overdue := now() - dout.at > make_interval(mins => overdue);
  end if;
  if last_rec.kind is distinct from 'in' then lunch_open := false; duty_open := false; end if;   -- clocked out: nothing is still open
  if first_in is not null and last_out is not null and last_out > first_in then
    worked := ceil(extract(epoch from (last_out - first_in)) / 60)::int;
    if worked >= brk_after then worked := worked - brk; end if;
  end if;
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
    when last_rec.kind = 'in' and duty_open then 'duty'
    when last_rec.kind = 'in' and lunch_open then 'lunch'
    when last_rec.kind = 'in' then 'in'
    when last_rec.kind = 'out' then 'out'
    when on_leave is not null then 'leave'
    when hol is not null then 'holiday'
    when not workday then 'off'
    when d > private.cms_att_today() then 'future'
    when d = private.cms_att_today() and start_ts is not null and now() < start_ts then 'not_yet'
    else 'absent' end;
  return jsonb_build_object('date', d, 'status', st, 'late_min', late, 'first_in', first_in, 'last_out', last_out,
    'worked_min', worked, 'break_min', case when worked is not null and extract(epoch from (last_out - first_in)) / 60 >= brk_after then brk else 0 end,
    'lunch_min', lunch_min, 'duty', duty, 'duty_open', duty_open, 'duty_overdue', duty_overdue,
    'leave', on_leave, 'holiday', hol, 'workday', workday, 'records', recs,
    'flagged', duty_overdue or exists (select 1 from jsonb_array_elements(recs) x where jsonb_array_length(x->'flags') > 0 and not (x->'flags' ? 'not_required' and jsonb_array_length(x->'flags') = 1)),
    'work_start', pl->>'work_start', 'work_end', pl->>'work_end');
end $$;

-- lateness in a month (set-based: first clock-in of each day against the start time)
create or replace function private.cms_att_month_late(p uuid, m date) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  with pl as (select private.cms_att_plan(p) j), g as (select coalesce((private.cms_att_set('grace_minutes'))::int, 0) gm),
  days as (select r.work_date d, min(r.at) fi from public.cms_att_records r where r.person_id = p and not r.voided and r.kind = 'in'
             and r.work_date between date_trunc('month', m)::date and least((date_trunc('month', m) + interval '1 month - 1 day')::date, private.cms_att_today()) group by r.work_date),
  late as (select d, ceil(extract(epoch from (fi - ((d + (pl.j->>'work_start')::time) at time zone 'Asia/Kuala_Lumpur'))) / 60)::int mins
           from days, pl, g where pl.j->>'work_start' is not null and fi > ((d + (pl.j->>'work_start')::time) at time zone 'Asia/Kuala_Lumpur') + make_interval(mins => g.gm))
  select jsonb_build_object('count', count(*), 'minutes', coalesce(sum(mins), 0)) from late
$$;

-- clock in / out: people who do not have to clock in (directors) may still clock in to test; their records are marked
create or replace function public.cms_att_clock(p_kind text, p_lat double precision, p_lng double precision, p_accuracy numeric,
  p_device text, p_device_label text default null, p_reason text default null)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance'); pl jsonb := private.cms_att_plan(v); dev public.cms_att_devices; flags text[] := '{}';
  dist double precision; inside boolean; tol numeric := coalesce((private.cms_att_set('accuracy_tolerance_m'))::numeric, 50);
  last_r public.cms_att_records; wd date := private.cms_att_today(); rid uuid; reason text := nullif(btrim(p_reason), ''); dy jsonb;
begin
  if p_kind not in ('in','out') then raise exception 'Clock in or clock out?'; end if;
  if not (pl->>'required')::boolean then flags := array_append(flags, 'not_required'); end if;
  if pl->>'site_id' is null then raise exception 'No workplace is set for you yet. Ask HR to set your centre in Attendance.'; end if;
  if not exists (select 1 from public.cms_att_consents c where c.person_id = v and c.version = private.cms_att_set('notice')->>'version') then
    raise exception 'Please read and agree to the attendance notice first.'; end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then
    raise exception 'Your location could not be read. Turn on location for this browser and try again.'; end if;
  if p_device is null or length(p_device) < 16 then raise exception 'This phone could not be identified. Reload the page.'; end if;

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
      return jsonb_build_object('blocked', 'new_device', 'message',
        'This is a new phone for your attendance. HR has been asked to approve it; you can clock in from it once approved (or use your usual phone).');
    end if;
    flags := array_append(flags, 'new_device');
  end if;

  select * into last_r from public.cms_att_records where person_id = v and not voided and kind in ('in','out') and at > now() - interval '18 hours' order by at desc limit 1;
  if p_kind = 'in' and last_r.kind = 'in' then raise exception 'You are already clocked in (since %).', to_char(private.cms_att_local(last_r.at), 'HH12:MI am'); end if;
  if p_kind = 'out' then
    if last_r.id is null or last_r.kind = 'out' then raise exception 'You are not clocked in. Clock in first, or ask for a correction if you forgot.'; end if;
    wd := last_r.work_date;
    dy := private.cms_att_day(v, wd);
    if (dy->>'duty_open')::boolean then flags := array_append(flags, 'duty_not_back'); end if;
  end if;
  if p_kind = 'in' and last_r.kind = 'out' and last_r.at > now() - interval '1 minute' then raise exception 'You clocked out a moment ago.'; end if;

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
  return jsonb_build_object('id', rid, 'kind', p_kind, 'at', now(), 'flags', flags, 'distance_m', round(dist), 'site', pl->>'site', 'day', private.cms_att_day(v, wd),
    'month_late', private.cms_att_month_late(v, wd));
end $$;

-- lunch out / back (a log only) and going out on duty / back (with a reason; counts as working time)
create or replace function public.cms_att_event(p_kind text, p_lat double precision, p_lng double precision, p_accuracy numeric,
  p_device text, p_reason text default null)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance'); pl jsonb := private.cms_att_plan(v); dev public.cms_att_devices; last_r public.cms_att_records;
  dy jsonb; flags text[] := '{}'; dist double precision; reason text := nullif(btrim(p_reason), ''); rid uuid; lunch_open boolean;
begin
  if p_kind not in ('lunch_out','lunch_in','duty_out','duty_back') then raise exception 'Unknown action.'; end if;
  select * into dev from public.cms_att_devices where person_id = v and device_key = p_device;
  if dev.id is null or dev.status <> 'active' then raise exception 'Use the phone you clock in with (this phone is not registered for your attendance).'; end if;
  select * into last_r from public.cms_att_records where person_id = v and not voided and kind in ('in','out') and at > now() - interval '18 hours' order by at desc limit 1;
  if last_r.id is null or last_r.kind <> 'in' then raise exception 'Clock in first.'; end if;
  dy := private.cms_att_day(v, last_r.work_date);
  lunch_open := dy->>'status' = 'lunch';
  if p_kind = 'lunch_out' and lunch_open then raise exception 'You are already out for lunch.'; end if;
  if p_kind = 'lunch_in' and not lunch_open then raise exception 'You are not out for lunch.'; end if;
  if p_kind = 'duty_out' and (dy->>'duty_open')::boolean then raise exception 'You are already out on duty. Tap I''m back first.'; end if;
  if p_kind = 'duty_back' and not (dy->>'duty_open')::boolean then raise exception 'You are not out on duty.'; end if;
  if p_kind = 'duty_out' and reason is null then raise exception 'Choose where you are going.'; end if;
  if p_kind in ('lunch_out','duty_out') and dy->>'status' in ('lunch','duty') then raise exception 'Finish your lunch or outing first.'; end if;
  if p_lat is not null and p_lng is not null and pl->>'lat' is not null then
    dist := private.cms_att_dist(p_lat, p_lng, (pl->>'lat')::double precision, (pl->>'lng')::double precision);
  end if;
  update public.cms_att_devices set last_seen = now() where id = dev.id;
  insert into public.cms_att_records (person_id, work_date, kind, site_id, lat, lng, accuracy_m, distance_m, inside, device_id, flags, reason)
  values (v, last_r.work_date, p_kind, (pl->>'site_id')::uuid, p_lat, p_lng, p_accuracy, dist,
          case when dist is null then null else dist - least(coalesce(p_accuracy, 0), 50) <= (pl->>'radius_m')::int end, dev.id, flags, left(reason, 300))
  returning id into rid;
  return jsonb_build_object('id', rid, 'kind', p_kind, 'at', now(), 'day', private.cms_att_day(v, last_r.work_date));
end $$;

-- My Attendance: + duty reasons, the month's lateness, the team (people who report to me), whether clocking in is required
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
    'duty_reasons', private.cms_att_set('duty_reasons'),
    'late_warning_daily', private.cms_att_set('late_warning_daily'),
    'today_day', private.cms_att_day(v, private.cms_att_today()),
    'month', m,
    'month_late', private.cms_att_month_late(v, m),
    'days', (select coalesce(jsonb_agg(private.cms_att_day(v, d::date) order by d desc), '[]'::jsonb)
             from generate_series(m, least((m + interval '1 month - 1 day')::date, private.cms_att_today()), interval '1 day') d),
    'corrections', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'work_date', c.work_date, 'kind', c.kind, 'proposed_at', c.proposed_at, 'reason', c.reason,
                      'status', c.status, 'decided_by_name', c.decided_by_name, 'decision_note', c.decision_note) order by c.requested_at desc), '[]'::jsonb)
                    from (select * from public.cms_att_corrections where person_id = v order by requested_at desc limit 20) c),
    'to_approve', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', em.employee_name, 'employee_id', em.employee_id, 'work_date', c.work_date,
                      'kind', c.kind, 'proposed_at', c.proposed_at, 'reason', c.reason) order by c.requested_at), '[]'::jsonb)
                   from public.cms_att_corrections c join public.employee_master em on em.id = c.person_id
                   where c.status = 'pending' and c.person_id <> v and private.cms_att_is_above(c.person_id, v)),
    'team', (select coalesce(jsonb_agg(jsonb_build_object('person_id', em.id, 'name', em.employee_name, 'employee_id', em.employee_id, 'department', em.department,
                'day', private.cms_att_day(em.id, private.cms_att_today()), 'month_late', private.cms_att_month_late(em.id, private.cms_att_today())) order by em.employee_name), '[]'::jsonb)
             from public.employee_master em where em.employment_status = 'active' and em.id <> v and (private.cms_att_plan(em.id)->>'required')::boolean
               and private.cms_att_is_above(em.id, v)));
end $$;

-- HR board: + the month's lateness per person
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
         'day', private.cms_att_day(em.id, d), 'month_late', private.cms_att_month_late(em.id, d)) x
       from public.employee_master em, lateral (select private.cms_att_plan(em.id) pl) p
       where em.employment_status = 'active' and (pl->>'required')::boolean
         and (p_site is null or pl->>'site_id' = p_site::text)
         and public.cms_can('attendance', 'V', private.cms_canon(em.company_code))) q),
    'pending', jsonb_build_object(
       'devices', (select count(*) from public.cms_att_devices dv join public.employee_master em on em.id = dv.person_id where dv.status = 'pending' and public.cms_can('attendance', 'V', private.cms_canon(em.company_code))),
       'corrections', (select count(*) from public.cms_att_corrections c join public.employee_master em on em.id = c.person_id where c.status = 'pending' and public.cms_can('attendance', 'V', private.cms_canon(em.company_code)))));
end $$;

-- bell: + today's lateness warning with the month's total, and an outing that is overdue
create or replace function public.cms_att_pending()
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare me uuid := private.cms_me(); hr boolean := public.cms_can('attendance', 'V'); mine boolean; dy jsonb;
begin
  mine := me is not null and private.cms_self_on(me, 'attendance');
  if mine then dy := private.cms_att_day(me, private.cms_att_today()); end if;
  return jsonb_build_object(
    'my_open', case when mine then dy->>'status' in ('in','lunch','duty') end,
    'my_status', dy->>'status',
    'my_late_today', case when mine and coalesce((private.cms_att_set('late_warning_daily'))::boolean, true) then (dy->>'late_min')::int else 0 end,
    'my_month_late', case when mine then private.cms_att_month_late(me, private.cms_att_today()) end,
    'my_duty_overdue', case when mine then (dy->>'duty_overdue')::boolean else false end,
    'to_approve', (select count(*) from public.cms_att_corrections c where c.status = 'pending' and c.person_id <> me and private.cms_att_is_above(c.person_id, me)),
    'hr_corrections', case when hr then (select count(*) from public.cms_att_corrections c join public.employee_master em on em.id = c.person_id
                         where c.status = 'pending' and public.cms_can('attendance', 'A', private.cms_canon(em.company_code))) else 0 end,
    'hr_devices', case when hr then (select count(*) from public.cms_att_devices d join public.employee_master em on em.id = d.person_id
                     where d.status = 'pending' and public.cms_can('attendance', 'E', private.cms_canon(em.company_code))) else 0 end);
end $$;

create or replace function public.cms_att_settings_save(p jsonb)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare k text;
begin
  perform private.cms_require('attendance', 'A');
  for k in select jsonb_object_keys(p) loop
    if k not in ('grace_minutes','new_device','accuracy_flag_m','accuracy_tolerance_m','directors_exempt','duty_reasons','duty_overdue_min','break_after_min',
                 'late_warning_daily','reminder_before_start_min','reminder_before_end_min') then raise exception 'Unknown setting %.', k; end if;
    if k = 'duty_reasons' and (jsonb_typeof(p->k) <> 'array' or jsonb_array_length(p->k) = 0) then raise exception 'Give at least one reason for going out.'; end if;
    update public.cms_att_settings set value = p->k, updated_at = now(), updated_by = auth.uid() where key = k;
  end loop;
  perform private.cms_log('update', 'attendance_settings', null, null, 'Attendance settings saved', p);
end $$;

create or replace function public.cms_att_person_save(p_person uuid, p jsonb)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare em public.employee_master;
begin
  select * into em from public.employee_master where id = p_person;
  if em.id is null then raise exception 'Person not found.'; end if;
  perform private.cms_require('attendance', 'E', private.cms_canon(em.company_code));
  if (p->>'work_start') is not null and (p->>'work_end') is not null and (p->>'work_end')::time <= (p->>'work_start')::time then raise exception 'The end time must be after the start time.'; end if;
  insert into public.cms_att_people (person_id, required, site_id, work_start, work_end, work_days, break_min, note, updated_at, updated_by)
  values (p_person, coalesce((p->>'required')::boolean, true), nullif(p->>'site_id', '')::uuid, nullif(p->>'work_start', '')::time, nullif(p->>'work_end', '')::time,
          case when jsonb_typeof(p->'work_days') = 'array' and jsonb_array_length(p->'work_days') > 0 then array(select jsonb_array_elements_text(p->'work_days')::int) end,
          nullif(p->>'break_min', '')::int, nullif(btrim(p->>'note'), ''), now(), auth.uid())
  on conflict (person_id) do update set required = excluded.required, site_id = excluded.site_id, work_start = excluded.work_start, work_end = excluded.work_end,
    work_days = excluded.work_days, break_min = excluded.break_min, note = excluded.note, updated_at = now(), updated_by = auth.uid();
  perform private.cms_log('update', 'attendance_person', p_person::text, private.cms_canon(em.company_code), format('Attendance plan for %s saved', em.employee_name), p);
end $$;

-- switch on: everyone who clocks in (attendance + leave) and the admins and directors (attendance only, to test)
create or replace function public.cms_att_enable_all(p_leave boolean default true)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare n_att int := 0; n_leave int := 0; r record; req boolean;
begin
  perform private.cms_require('attendance', 'A');
  perform private.cms_require('selfservice.parts', 'V');
  for r in select em.id from public.employee_master em where em.employment_status = 'active'
             and public.cms_can('attendance', 'E', private.cms_canon(em.company_code))
             and ((private.cms_att_plan(em.id)->>'required')::boolean
                  or exists (select 1 from public.cms_user_links l join public.cms_user_roles ur on ur.user_id = l.user_id
                             where l.employee_master_id = em.id and ur.is_active and ur.revoked_at is null and ur.role_code in ('super_admin','admin','director'))) loop
    req := (private.cms_att_plan(r.id)->>'required')::boolean;
    if not private.cms_self_on(r.id, 'attendance') then
      insert into public.cms_self_access (person_id, part, enabled, changed_by, changed_at) values (r.id, 'attendance', true, auth.uid(), now())
      on conflict (person_id, part) do update set enabled = true, changed_by = auth.uid(), changed_at = now();
      n_att := n_att + 1;
    end if;
    if p_leave and req and not private.cms_self_on(r.id, 'leave') then
      insert into public.cms_self_access (person_id, part, enabled, changed_by, changed_at) values (r.id, 'leave', true, auth.uid(), now())
      on conflict (person_id, part) do update set enabled = true, changed_by = auth.uid(), changed_at = now();
      n_leave := n_leave + 1;
    end if;
  end loop;
  perform private.cms_log('update', 'self_access', null, null, format('Attendance switched on for %s people, leave for %s', n_att, n_leave), '{}'::jsonb);
  return jsonb_build_object('attendance', n_att, 'leave', n_leave);
end $$;

revoke all on function public.cms_att_event(text, double precision, double precision, numeric, text, text) from public, anon;
grant execute on function public.cms_att_event(text, double precision, double precision, numeric, text, text) to authenticated;
