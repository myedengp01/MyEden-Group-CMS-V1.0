-- PRI-012 · phase B (v2026.12.29) — part 2: clocking (other centres, requests, photos, offline), going out on duty, requests, absences, grants

-- a photo path must be the person's own folder: <person_id>/<yyyy-mm-dd>/<name>.jpg
create or replace function private.cms_att_photo_ok(p uuid, path text) returns text language plpgsql immutable as $$
begin
  if path is null or btrim(path) = '' then return null; end if;
  if split_part(path, '/', 1) <> p::text or path !~ '^[0-9a-f-]{36}/[0-9]{4}-[0-9]{2}-[0-9]{2}/[A-Za-z0-9_-]+\.(jpg|jpeg|png|webp)$' then
    raise exception 'The photo could not be attached. Take it again.';
  end if;
  return path;
end $$;

-- photo needed for a going-out step? person setting > centre setting > the general setting
create or replace function private.cms_att_photo_needed(p uuid, k text) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select duty_photo from public.cms_att_people where person_id = p),
                  (select s.duty_photo from public.cms_att_sites s where s.id = (private.cms_att_plan(p)->>'site_id')::uuid),
                  coalesce((private.cms_att_set('duty_photo')->>'on')::boolean, false))
     and coalesce((private.cms_att_set('duty_photo')->>(case k when 'duty_tag' then 'tag' when 'duty_out' then 'out' when 'duty_back' then 'back' else 'x' end))::boolean, false)
$$;

drop function if exists public.cms_att_clock(text, double precision, double precision, numeric, text, text, text);
create or replace function public.cms_att_clock(p_kind text, p_lat double precision, p_lng double precision, p_accuracy numeric,
  p_device text, p_device_label text default null, p_reason text default null, p_photo text default null, p_client_at timestamptz default null)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_att_require_active(); pl jsonb := private.cms_att_plan(v); dev public.cms_att_devices; flags text[] := '{}';
  dist double precision; inside boolean; tol numeric := coalesce((private.cms_att_set('accuracy_tolerance_m'))::numeric, 50);
  last_r public.cms_att_records; at_ts timestamptz := now(); wd date; rid uuid; reason text := nullif(btrim(p_reason), ''); dy jsonb;
  v_site uuid := (pl->>'site_id')::uuid; site_name text := pl->>'site'; other boolean := false; cen jsonb; s record; x jsonb;
  req_kind text; mins int := 0; appr jsonb; req_id uuid; photo text; photo_out boolean := coalesce((private.cms_att_set('clockin_photo_outside'))::boolean, false);
  grace int := coalesce((private.cms_att_set('grace_minutes'))::int, 0); out_grace int := coalesce((private.cms_att_set('out_grace_min'))::int, 0);
  off_max int := coalesce((private.cms_att_set('offline_max_min'))::int, 120); st_ts timestamptz; en_ts timestamptz; need text[] := '{}';
begin
  if p_kind not in ('in','out') then raise exception 'Clock in or clock out?'; end if;
  if not (pl->>'required')::boolean then flags := array_append(flags, 'not_required'); end if;
  if pl->>'site_id' is null then raise exception 'No workplace is set for you yet. Ask HR to set your centre in Attendance.'; end if;
  if not exists (select 1 from public.cms_att_consents c where c.person_id = v and c.version = private.cms_att_set('notice')->>'version') then
    raise exception 'Please read and agree to the attendance notice first.'; end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then
    raise exception 'Your location could not be read. Turn on location for this browser and try again.'; end if;
  if p_device is null or length(p_device) < 16 then raise exception 'This phone could not be identified. Reload the page.'; end if;
  -- saved on the phone while offline: keep the phone's time if it is recent
  if p_client_at is not null then
    if not coalesce((private.cms_att_set('offline_queue'))::boolean, true) or p_client_at > now() + interval '2 minutes' or p_client_at < now() - make_interval(mins => off_max) then
      raise exception 'This was saved on the phone too long ago to send. Ask for a correction instead.';
    end if;
    at_ts := least(p_client_at, now()); flags := array_append(flags, 'sent_later');
  end if;
  wd := (at_ts at time zone 'Asia/Kuala_Lumpur')::date;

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

  select * into last_r from public.cms_att_records where person_id = v and not voided and kind in ('in','out') and at > at_ts - interval '18 hours' and at <= at_ts order by at desc limit 1;
  if p_kind = 'in' and last_r.kind = 'in' then raise exception 'You are already clocked in (since %).', to_char(private.cms_att_local(last_r.at), 'HH12:MI am'); end if;
  if p_kind = 'out' then
    if last_r.id is null or last_r.kind = 'out' then raise exception 'You are not clocked in. Clock in first, or ask for a correction if you forgot.'; end if;
    wd := last_r.work_date;
    dy := private.cms_att_day(v, wd);
    if (dy->>'duty_open')::boolean then flags := array_append(flags, 'duty_not_back'); end if;
  end if;
  if p_kind = 'in' and last_r.kind = 'out' and last_r.at > at_ts - interval '1 minute' then raise exception 'You clocked out a moment ago.'; end if;

  -- where: the person's centre, else the nearest other centre they may use today
  dist := private.cms_att_dist(p_lat, p_lng, (pl->>'lat')::double precision, (pl->>'lng')::double precision);
  inside := dist - least(coalesce(p_accuracy, 0), tol) <= (pl->>'radius_m')::int;
  if (pl->>'pin_set')::boolean and not inside then
    cen := private.cms_att_centres(v, wd);
    select z.id, z.name, z.d into s from (
      select st.id, st.name, private.cms_att_dist(p_lat, p_lng, st.lat, st.lng) d, st.radius_m from public.cms_att_sites st
       where st.is_active and st.pin_set and st.id <> v_site
         and ((cen->>'any')::boolean or st.id::text in (select jsonb_array_elements_text(cen->'sites')))) z
     where z.d - least(coalesce(p_accuracy, 0), tol) <= z.radius_m order by z.d limit 1;
    if s.id is not null then other := true; v_site := s.id; site_name := s.name; dist := s.d; inside := true; flags := array_append(flags, 'other_centre'); end if;
  end if;
  if coalesce(p_accuracy, 0) > coalesce((private.cms_att_set('accuracy_flag_m'))::numeric, 100) then flags := array_append(flags, 'low_accuracy'); end if;
  if not (pl->>'pin_set')::boolean then
    flags := array_append(flags, 'pin_not_set');
  elsif other then
    if not private.cms_att_exempt(v) then need := array_append(need, format('you are at %s, not your own centre (%s)', site_name, pl->>'site')); end if;
    if photo_out and p_photo is null and not private.cms_att_exempt(v) then
      raise exception 'You are at %, not your own centre. Say why and take a photo of where you are (photo needed).', site_name;
    end if;
  elsif not inside then
    if pl->>'outside_policy' = 'block' then
      raise exception 'You are about % m from %. Clock in at your workplace (within % m). If you are working somewhere else today, ask the person you report to or HR to record it.',
        round(dist), pl->>'site', pl->>'radius_m';
    end if;
    need := array_append(need, format('you are outside %s', pl->>'site'));
    if photo_out and p_photo is null then raise exception 'You are outside %. Say why and take a photo of where you are (photo needed).', pl->>'site'; end if;
    flags := array_append(flags, 'outside');
  end if;

  -- when: late in, early out, late out → a request with a reason for the HOD / PIC
  if (pl->>'required')::boolean then
    x := private.cms_att_expect(v, wd);
    if (x->>'counts')::boolean and x->>'start_ts' is not null then
      st_ts := (x->>'start_ts')::timestamptz; en_ts := (x->>'end_ts')::timestamptz;
      if x->>'half' = 'half' then st_ts := (x->>'mid_ts')::timestamptz; en_ts := (x->>'mid_ts')::timestamptz; end if;
      if p_kind = 'in' and at_ts > st_ts + make_interval(mins => grace) then
        mins := ceil(extract(epoch from (at_ts - st_ts)) / 60)::int - round(coalesce((x->>'hours_off')::numeric, 0) * 60)::int;
        if mins > 0 then req_kind := 'late_in'; need := array_append(need, format('you are %s late', private.cms_att_hm(mins))); end if;
      elsif p_kind = 'out' and en_ts is not null then
        if at_ts < en_ts then
          mins := ceil(extract(epoch from (en_ts - at_ts)) / 60)::int; req_kind := 'early_out'; need := array_append(need, format('you are leaving %s early', private.cms_att_hm(mins)));
        elsif at_ts > en_ts + make_interval(mins => out_grace) then
          mins := ceil(extract(epoch from (at_ts - en_ts)) / 60)::int; req_kind := 'late_out'; need := array_append(need, format('you are clocking out %s after the end', private.cms_att_hm(mins)));
        end if;
      end if;
    end if;
  end if;
  if array_length(need, 1) > 0 and reason is null then
    appr := case when req_kind is not null then private.cms_att_approver(v) end;
    raise exception '%. Say why%.', upper(left(array_to_string(need, ' and '), 1)) || substr(array_to_string(need, ' and '), 2),
      case when req_kind is not null then format(' (it goes to %s for approval)', coalesce(appr->>'name', 'HR')) else '' end;
  end if;
  photo := private.cms_att_photo_ok(v, p_photo);

  insert into public.cms_att_records (person_id, work_date, kind, at, site_id, lat, lng, accuracy_m, distance_m, inside, device_id, flags, reason, photo_path, client_at)
  values (v, wd, p_kind, at_ts, v_site, p_lat, p_lng, p_accuracy, dist, inside, dev.id, flags, left(reason, 300), photo, p_client_at)
  returning id into rid;
  if req_kind is not null then
    appr := private.cms_att_approver(v);
    insert into public.cms_att_requests (person_id, work_date, kind, record_id, minutes, reason, approver_id, approver_kind)
    values (v, wd, req_kind, rid, mins, left(reason, 300), (appr->>'person_id')::uuid, appr->>'kind') returning id into req_id;
    update public.cms_att_records set request_id = req_id where id = rid;
  end if;
  return jsonb_build_object('id', rid, 'kind', p_kind, 'at', at_ts, 'flags', flags, 'distance_m', round(dist), 'site', site_name, 'other_centre', other,
    'day', private.cms_att_day(v, wd), 'month_late', private.cms_att_month_late(v, wd),
    'request_id', req_id, 'request_kind', req_kind, 'request_minutes', mins, 'approver', appr->>'name');
end $$;

drop function if exists public.cms_att_event(text, double precision, double precision, numeric, text, text);
create or replace function public.cms_att_event(p_kind text, p_lat double precision, p_lng double precision, p_accuracy numeric,
  p_device text, p_reason text default null, p_expected_back timestamptz default null, p_photo text default null, p_client_at timestamptz default null)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_att_require_active(); pl jsonb := private.cms_att_plan(v); dev public.cms_att_devices; last_r public.cms_att_records;
  dy jsonb; flags text[] := '{}'; dist double precision; reason text := nullif(btrim(p_reason), ''); rid uuid; lunch_open boolean; at_ts timestamptz := now();
  off_max int := coalesce((private.cms_att_set('offline_max_min'))::int, 120); photo text; exp_back timestamptz;
begin
  if p_kind not in ('lunch_out','lunch_in','duty_out','duty_back','duty_tag') then raise exception 'Unknown action.'; end if;
  select * into dev from public.cms_att_devices where person_id = v and device_key = p_device;
  if dev.id is null or dev.status <> 'active' then raise exception 'Use the phone you clock in with (this phone is not registered for your attendance).'; end if;
  if p_client_at is not null then
    if not coalesce((private.cms_att_set('offline_queue'))::boolean, true) or p_client_at > now() + interval '2 minutes' or p_client_at < now() - make_interval(mins => off_max) then
      raise exception 'This was saved on the phone too long ago to send. Ask for a correction instead.';
    end if;
    at_ts := least(p_client_at, now()); flags := array_append(flags, 'sent_later');
  end if;
  select * into last_r from public.cms_att_records where person_id = v and not voided and kind in ('in','out') and at > at_ts - interval '18 hours' and at <= at_ts order by at desc limit 1;
  if last_r.id is null or last_r.kind <> 'in' then raise exception 'Clock in first.'; end if;
  dy := private.cms_att_day(v, last_r.work_date);
  lunch_open := dy->>'status' = 'lunch';
  if p_kind = 'lunch_out' and lunch_open then raise exception 'You are already out for lunch.'; end if;
  if p_kind = 'lunch_in' and not lunch_open then raise exception 'You are not out for lunch.'; end if;
  if p_kind = 'duty_out' and (dy->>'duty_open')::boolean then raise exception 'You are already out on duty. Tap I''m back first.'; end if;
  if p_kind in ('duty_back','duty_tag') and not (dy->>'duty_open')::boolean then raise exception 'You are not out on duty.'; end if;
  if p_kind = 'duty_out' and reason is null then raise exception 'Choose where you are going.'; end if;
  if p_kind in ('lunch_out','duty_out') and dy->>'status' in ('lunch','duty') then raise exception 'Finish your lunch or outing first.'; end if;
  -- going out on duty: location on by default; without it a reason is needed
  if p_kind like 'duty_%' and (p_lat is null or p_lng is null) then
    if coalesce((private.cms_att_set('duty_gps_required'))::boolean, true) and p_kind <> 'duty_out' and reason is null then
      raise exception 'Your location could not be read. Turn on location and try again, or say why (for example: GPS not working).';
    end if;
    flags := array_append(flags, 'no_location');
  end if;
  if p_kind like 'duty_%' and private.cms_att_photo_needed(v, p_kind) and p_photo is null then
    raise exception 'Take a photo of where you are (a signboard or landmark), then try again (photo needed).';
  end if;
  photo := private.cms_att_photo_ok(v, p_photo);
  if p_kind = 'duty_out' and p_expected_back is not null then
    if p_expected_back <= at_ts or p_expected_back > at_ts + interval '14 hours' then raise exception 'Check the time you expect to be back.'; end if;
    exp_back := p_expected_back;
  end if;
  if p_lat is not null and p_lng is not null and pl->>'lat' is not null then
    dist := private.cms_att_dist(p_lat, p_lng, (pl->>'lat')::double precision, (pl->>'lng')::double precision);
  end if;
  update public.cms_att_devices set last_seen = now() where id = dev.id;
  insert into public.cms_att_records (person_id, work_date, kind, at, site_id, lat, lng, accuracy_m, distance_m, inside, device_id, flags, reason, photo_path, expected_back, client_at)
  values (v, last_r.work_date, p_kind, at_ts, (pl->>'site_id')::uuid, p_lat, p_lng, p_accuracy, dist,
          case when dist is null then null else dist - least(coalesce(p_accuracy, 0), 50) <= (pl->>'radius_m')::int end, dev.id, flags, left(reason, 300), photo, exp_back, p_client_at)
  returning id into rid;
  return jsonb_build_object('id', rid, 'kind', p_kind, 'at', at_ts, 'day', private.cms_att_day(v, last_r.work_date));
end $$;

revoke all on function public.cms_att_clock(text, double precision, double precision, numeric, text, text, text, text, timestamptz) from public, anon;
grant execute on function public.cms_att_clock(text, double precision, double precision, numeric, text, text, text, text, timestamptz) to authenticated;
revoke all on function public.cms_att_event(text, double precision, double precision, numeric, text, text, timestamptz, text, timestamptz) from public, anon;
grant execute on function public.cms_att_event(text, double precision, double precision, numeric, text, text, timestamptz, text, timestamptz) to authenticated;

-- ------------------------------------------------------------------ requests (late in, early out, late out, absences)
-- can the signed-in person decide this request? its HOD / PIC, anyone above in the reporting line, or HR (attendance approve)
create or replace function private.cms_att_req_can(q public.cms_att_requests) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select private.cms_me() is not null and q.person_id <> private.cms_me() and (
    q.approver_id = private.cms_me() or private.cms_att_is_above(q.person_id, private.cms_me())
    or public.cms_can('attendance', 'A', (select private.cms_canon(em.company_code) from public.employee_master em where em.id = q.person_id)))
$$;

create or replace function public.cms_att_request_decide(p_id uuid, p_approve boolean, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare q public.cms_att_requests; nm text := private.cms_my_name();
begin
  select * into q from public.cms_att_requests where id = p_id for update;
  if q.id is null then raise exception 'Request not found.'; end if;
  if q.status <> 'pending' then raise exception 'This request has already been decided.'; end if;
  if not private.cms_att_req_can(q) then raise exception 'You cannot decide this request.'; end if;
  if not p_approve and nullif(btrim(p_note), '') is null then raise exception 'Say why it is rejected.'; end if;
  update public.cms_att_requests set status = case when p_approve then 'approved' else 'rejected' end, decided_by = auth.uid(), decided_by_name = nm, decided_at = now(),
    decision_note = nullif(btrim(p_note), '') where id = p_id;
  if q.kind = 'absent' and q.absence_id is not null then
    update public.cms_att_absences set status = case when p_approve then 'excused' else 'proposed' end where id = q.absence_id;
  end if;
  perform private.cms_log(case when p_approve then 'approve' else 'reject' end, 'attendance_request', p_id::text,
    (select private.cms_canon(company_code) from public.employee_master where id = q.person_id),
    format('Attendance request (%s, %s) %s', q.kind, q.work_date, case when p_approve then 'approved' else 'rejected' end), jsonb_build_object('note', p_note));
  return jsonb_build_object('id', p_id, 'status', case when p_approve then 'approved' else 'rejected' end);
end $$;

create or replace function public.cms_att_request_cancel(p_id uuid)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare q public.cms_att_requests;
begin
  select * into q from public.cms_att_requests where id = p_id;
  if q.id is null or q.person_id <> private.cms_me() then raise exception 'Request not found.'; end if;
  if q.status <> 'pending' then raise exception 'Only a request that is still waiting can be cancelled.'; end if;
  update public.cms_att_requests set status = 'cancelled' where id = p_id;
  if q.kind = 'absent' and q.absence_id is not null then update public.cms_att_absences set status = 'proposed' where id = q.absence_id; end if;
end $$;

-- HR list of requests
create or replace function public.cms_att_requests_list(p_status text default 'pending', p_from date default null, p_to date default null)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  perform private.cms_require('attendance', 'V');
  return (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'person_id', q.person_id, 'name', em.employee_name, 'employee_id', em.employee_id, 'department', em.department,
      'work_date', q.work_date, 'kind', q.kind, 'minutes', q.minutes, 'reason', q.reason, 'status', q.status, 'approver', ap.employee_name, 'approver_kind', q.approver_kind,
      'decided_by_name', q.decided_by_name, 'decided_at', q.decided_at, 'decision_note', q.decision_note, 'created_at', q.created_at, 'is_test', q.is_test,
      'can_decide', q.status = 'pending' and private.cms_att_req_can(q)) order by q.created_at desc), '[]'::jsonb)
    from public.cms_att_requests q join public.employee_master em on em.id = q.person_id left join public.employee_master ap on ap.id = q.approver_id
    where (p_status = 'all' or q.status = p_status) and q.status <> 'cancelled'
      and q.work_date >= coalesce(p_from, private.cms_att_today() - 62) and q.work_date <= coalesce(p_to, private.cms_att_today())
      and public.cms_can('attendance', 'V', private.cms_canon(em.company_code)));
end $$;

-- ------------------------------------------------------------------ absences (no clock-in, no leave): tagged at midnight
create or replace function private.cms_att_tag_absences(p_d date) returns int language plpgsql security definer set search_path = public, pg_temp as $$
declare r record; dy jsonb; n int := 0;
begin
  for r in select em.id from public.employee_master em where em.employment_status = 'active' and private.cms_att_active(em.id)
             and (private.cms_att_mode() = 'test' or (private.cms_att_plan(em.id)->>'required')::boolean) loop
    if p_d < coalesce(nullif(private.cms_att_set('live_since') #>> '{}', '')::date, (select min(work_date) from public.cms_att_records where person_id = r.id), p_d + 1) then continue; end if;
    dy := private.cms_att_day(r.id, p_d);
    if dy->>'status' = 'absent' then
      insert into public.cms_att_absences (person_id, work_date, days) values (r.id, p_d, coalesce((dy->>'absent_days')::numeric, 1)) on conflict (person_id, work_date) do nothing;
      if found then n := n + 1; end if;
    end if;
  end loop;
  return n;
end $$;

-- the staff member says the absence is wrong: a request to the HOD / PIC
create or replace function public.cms_att_absence_reply(p_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare a public.cms_att_absences; appr jsonb; rid uuid;
begin
  select * into a from public.cms_att_absences where id = p_id;
  if a.id is null or a.person_id <> private.cms_me() then raise exception 'Not found.'; end if;
  if a.status <> 'proposed' then raise exception 'You have already replied about this day.'; end if;
  if nullif(btrim(p_reason), '') is null then raise exception 'Say what happened that day.'; end if;
  appr := private.cms_att_approver(a.person_id);
  insert into public.cms_att_requests (person_id, work_date, kind, absence_id, reason, approver_id, approver_kind)
  values (a.person_id, a.work_date, 'absent', a.id, left(btrim(p_reason), 500), (appr->>'person_id')::uuid, appr->>'kind') returning id into rid;
  update public.cms_att_absences set status = 'disputed', reply = left(btrim(p_reason), 500), replied_at = now(), request_id = rid where id = p_id;
  return jsonb_build_object('request_id', rid, 'approver', appr->>'name');
end $$;

-- ------------------------------------------------------------------ other centres: grants with a reason and a period
create or replace function public.cms_att_centre_grant(p_people uuid[], p_sites uuid[], p_from date, p_to date, p_reason text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare pid uuid; n int := 0; em public.employee_master; nm text := private.cms_my_name();
begin
  perform private.cms_require('attendance', 'A');
  if nullif(btrim(p_reason), '') is null then raise exception 'Say why this person may clock in at other centres.'; end if;
  if p_to is not null and p_to < coalesce(p_from, private.cms_att_today()) then raise exception 'The end date is before the start date.'; end if;
  if p_sites is not null and cardinality(p_sites) = 0 then raise exception 'Choose at least one centre, or any centre.'; end if;
  foreach pid in array coalesce(p_people, '{}') loop
    select * into em from public.employee_master where id = pid;
    if em.id is null then continue; end if;
    perform private.cms_require('attendance', 'A', private.cms_canon(em.company_code));
    insert into public.cms_att_centre_grants (person_id, site_ids, date_from, date_to, reason, granted_by, granted_by_name)
    values (pid, p_sites, coalesce(p_from, private.cms_att_today()), p_to, left(btrim(p_reason), 500), auth.uid(), nm);
    n := n + 1;
  end loop;
  perform private.cms_log('create', 'attendance_centre_grant', null, null, format('Other centres opened for %s people', n),
    jsonb_build_object('people', p_people, 'sites', p_sites, 'from', p_from, 'to', p_to, 'reason', p_reason));
  return jsonb_build_object('granted', n);
end $$;

create or replace function public.cms_att_centre_revoke(p_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare g public.cms_att_centre_grants;
begin
  perform private.cms_require('attendance', 'A');
  select * into g from public.cms_att_centre_grants where id = p_id;
  if g.id is null or g.revoked_at is not null then raise exception 'Not found.'; end if;
  if nullif(btrim(p_reason), '') is null then raise exception 'Say why.'; end if;
  update public.cms_att_centre_grants set revoked_at = now(), revoked_by = auth.uid(), revoke_reason = left(btrim(p_reason), 500) where id = p_id;
  perform private.cms_log('update', 'attendance_centre_grant', p_id::text, null, 'Other centres closed', jsonb_build_object('reason', p_reason));
end $$;

-- ------------------------------------------------------------------ who is out on duty now (HR: everyone they can see; with permission: people below)
create or replace function public.cms_att_outings()
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare me uuid := private.cms_me(); hr boolean := public.cms_can('attendance', 'V'); perm boolean := public.cms_can('attendance.team_outings', 'V'); td date := private.cms_att_today();
begin
  if not (hr or perm) then raise exception 'Not allowed.'; end if;
  return (select coalesce(jsonb_agg(x order by x->>'since'), '[]'::jsonb) from (
    select jsonb_build_object('person_id', em.id, 'name', em.employee_name, 'department', em.department, 'site', private.cms_att_plan(em.id)->>'site',
      'since', (dy->'duty'->-1)->>'out', 'reason', (dy->'duty'->-1)->>'reason', 'expected_back', (dy->'duty'->-1)->>'expected_back', 'overdue', (dy->>'duty_overdue')::boolean,
      'last', coalesce((dy->'duty'->-1)->'tags'->-1, jsonb_build_object('at', (dy->'duty'->-1)->>'out', 'lat', (dy->'duty'->-1)->'out_lat', 'lng', (dy->'duty'->-1)->'out_lng')),
      'tags', jsonb_array_length(coalesce((dy->'duty'->-1)->'tags', '[]'::jsonb))) x
    from public.employee_master em cross join lateral (select private.cms_att_day(em.id, td) dy) d
    where em.employment_status = 'active' and em.id <> coalesce(me, '00000000-0000-0000-0000-000000000000'::uuid)
      and exists (select 1 from public.cms_att_records r where r.person_id = em.id and r.work_date = td and r.kind = 'duty_out' and not r.voided)
      and (dy->>'duty_open')::boolean
      and ((hr and public.cms_can('attendance', 'V', private.cms_canon(em.company_code))) or (perm and private.cms_att_is_above(em.id, me)))) q);
end $$;

-- ------------------------------------------------------------------ photos (storage bucket cms-att-photos)
create or replace function public.cms_att_photo_can_write(p_name text) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select private.cms_me() is not null and split_part(p_name, '/', 1) = private.cms_me()::text and private.cms_att_active(private.cms_me())
$$;
create or replace function public.cms_att_photo_can_read(p_name text) returns boolean language plpgsql stable security definer set search_path = public, pg_temp as $$
declare pid uuid; me uuid := private.cms_me();
begin
  begin pid := split_part(p_name, '/', 1)::uuid; exception when others then return false; end;
  return me is not null and (pid = me or private.cms_att_is_above(pid, me)
    or exists (select 1 from public.cms_att_sites s where s.pic_person_id = me and s.id = (private.cms_att_plan(pid)->>'site_id')::uuid)
    or public.cms_can('attendance', 'V', (select private.cms_canon(company_code) from public.employee_master where id = pid)));
end $$;
grant execute on function public.cms_att_photo_can_write(text) to authenticated;
grant execute on function public.cms_att_photo_can_read(text) to authenticated;
insert into storage.buckets (id, name, public) values ('cms-att-photos', 'cms-att-photos', false) on conflict (id) do nothing;
drop policy if exists "cms att photos upload" on storage.objects;
create policy "cms att photos upload" on storage.objects for insert to authenticated with check (bucket_id = 'cms-att-photos' and public.cms_att_photo_can_write(name));
drop policy if exists "cms att photos read" on storage.objects;
create policy "cms att photos read" on storage.objects for select to authenticated using (bucket_id = 'cms-att-photos' and public.cms_att_photo_can_read(name));

-- ------------------------------------------------------------------ for the att-notify edge function (service role only)
create or replace function public.cms_att_notify_info(p_id uuid, p_event text)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare q public.cms_att_requests; em public.employee_master; mail_of text; appr_mail text[]; hr_mail text[];
begin
  select * into q from public.cms_att_requests where id = p_id;
  if q.id is null then return null; end if;
  if p_event = 'request' and (q.notified_at is not null or q.status <> 'pending') then return null; end if;
  if p_event = 'decided' and (q.decided_notified_at is not null or q.status not in ('approved','rejected')) then return null; end if;
  select * into em from public.employee_master where id = q.person_id;
  select coalesce((select u.email from public.cms_user_links l join auth.users u on u.id = l.user_id where l.employee_master_id = q.person_id limit 1), em.email) into mail_of;
  if q.approver_id is not null then
    select array_agg(m) into appr_mail from (select coalesce((select u.email from public.cms_user_links l join auth.users u on u.id = l.user_id where l.employee_master_id = q.approver_id limit 1),
      (select email from public.employee_master where id = q.approver_id)) m) z where m is not null;
  end if;
  if appr_mail is null then
    select array_agg(distinct u.email) into hr_mail from public.cms_user_roles ur join auth.users u on u.id = ur.user_id
     where ur.is_active and ur.revoked_at is null and ur.role_code in ('hr') and u.email is not null;
  end if;
  return jsonb_build_object('id', q.id, 'kind', q.kind, 'work_date', q.work_date, 'minutes', q.minutes, 'reason', q.reason, 'status', q.status,
    'decision_note', q.decision_note, 'decided_by_name', q.decided_by_name, 'name', em.employee_name, 'employee_id', em.employee_id,
    'staff_email', mail_of, 'approver_name', coalesce((select employee_name from public.employee_master where id = q.approver_id), 'HR'),
    'to', coalesce(appr_mail, hr_mail, '{}'::text[]), 'is_test', q.is_test);
end $$;
create or replace function public.cms_att_notify_mark(p_id uuid, p_event text) returns void language sql security definer set search_path = public, pg_temp as $$
  update public.cms_att_requests set notified_at = case when p_event = 'request' then now() else notified_at end,
    decided_notified_at = case when p_event = 'decided' then now() else decided_notified_at end where id = p_id
$$;
-- nightly: absence notices to send, photos past their keep date
create or replace function public.cms_att_nightly_info() returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object(
    'absences', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'work_date', a.work_date, 'days', a.days, 'name', em.employee_name,
        'email', coalesce((select u.email from public.cms_user_links l join auth.users u on u.id = l.user_id where l.employee_master_id = a.person_id limit 1), em.email))), '[]'::jsonb)
      from public.cms_att_absences a join public.employee_master em on em.id = a.person_id where a.notified_at is null and a.created_at > now() - interval '3 days'),
    'photos', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'path', r.photo_path)), '[]'::jsonb) from public.cms_att_records r
      where r.photo_path is not null and r.at < now() - make_interval(days => coalesce((private.cms_att_set('photo_keep_days'))::int, 90))))
$$;
create or replace function public.cms_att_nightly_done(p_absences uuid[], p_photo_records uuid[]) returns void language sql security definer set search_path = public, pg_temp as $$
  update public.cms_att_absences set notified_at = now() where id = any (coalesce(p_absences, '{}'));
  update public.cms_att_records set photo_path = null, flags = array_append(flags, 'photo_removed') where id = any (coalesce(p_photo_records, '{}'));
$$;
revoke all on function public.cms_att_notify_info(uuid, text) from public, anon, authenticated;
revoke all on function public.cms_att_notify_mark(uuid, text) from public, anon, authenticated;
revoke all on function public.cms_att_nightly_info() from public, anon, authenticated;
revoke all on function public.cms_att_nightly_done(uuid[], uuid[]) from public, anon, authenticated;
grant execute on function public.cms_att_notify_info(uuid, text) to service_role;
grant execute on function public.cms_att_notify_mark(uuid, text) to service_role;
grant execute on function public.cms_att_nightly_info() to service_role;
grant execute on function public.cms_att_nightly_done(uuid[], uuid[]) to service_role;

revoke all on function public.cms_att_request_decide(uuid, boolean, text) from public, anon;
revoke all on function public.cms_att_request_cancel(uuid) from public, anon;
revoke all on function public.cms_att_requests_list(text, date, date) from public, anon;
revoke all on function public.cms_att_absence_reply(uuid, text) from public, anon;
revoke all on function public.cms_att_centre_grant(uuid[], uuid[], date, date, text) from public, anon;
revoke all on function public.cms_att_centre_revoke(uuid, text) from public, anon;
revoke all on function public.cms_att_outings() from public, anon;
grant execute on function public.cms_att_request_decide(uuid, boolean, text) to authenticated;
grant execute on function public.cms_att_request_cancel(uuid) to authenticated;
grant execute on function public.cms_att_requests_list(text, date, date) to authenticated;
grant execute on function public.cms_att_absence_reply(uuid, text) to authenticated;
grant execute on function public.cms_att_centre_grant(uuid[], uuid[], date, date, text) to authenticated;
grant execute on function public.cms_att_centre_revoke(uuid, text) to authenticated;
grant execute on function public.cms_att_outings() to authenticated;
