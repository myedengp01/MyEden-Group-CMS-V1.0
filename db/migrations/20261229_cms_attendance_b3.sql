-- PRI-012 · phase B (v2026.12.29) — part 3: what the screens need, payroll (absences as AL / UPL, early out), settings, nightly jobs

-- extra data for the staff screens (My Attendance, the clock card)
create or replace function private.cms_att_client(v uuid) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object(
    'person_id', v,
    'approver', private.cms_att_approver(v)->>'name',
    'exempt', private.cms_att_exempt(v),
    'centres', (select c || jsonb_build_object('names', (select coalesce(jsonb_agg(s.name order by s.sort_order), '[]'::jsonb) from public.cms_att_sites s
                  where s.is_active and ((c->>'any')::boolean or s.id::text in (select jsonb_array_elements_text(c->'sites')))))
                from (select private.cms_att_centres(v, private.cms_att_today()) c) z),
    'cfg', jsonb_build_object('late_almost_max', private.cms_att_set('late_almost_max'), 'late_very_min', private.cms_att_set('late_very_min'),
       'grace_minutes', private.cms_att_set('grace_minutes'), 'out_grace_min', private.cms_att_set('out_grace_min'), 'duty_back_grace_min', private.cms_att_set('duty_back_grace_min'),
       'duty_gps_required', private.cms_att_set('duty_gps_required'),
       'photo', jsonb_build_object('out', private.cms_att_photo_needed(v, 'duty_out'), 'tag', private.cms_att_photo_needed(v, 'duty_tag'), 'back', private.cms_att_photo_needed(v, 'duty_back')),
       'clockin_photo_outside', private.cms_att_set('clockin_photo_outside'), 'mileage_prompt', private.cms_att_set('duty_mileage_prompt'),
       'receipt_prompt', private.cms_att_set('duty_receipt_prompt'), 'offline_queue', private.cms_att_set('offline_queue'), 'offline_max_min', private.cms_att_set('offline_max_min'),
       'duty_reasons', private.cms_att_set('duty_reasons')),
    'my_requests', (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'work_date', q.work_date, 'kind', q.kind, 'minutes', q.minutes, 'reason', q.reason, 'status', q.status,
                      'decided_by_name', q.decided_by_name, 'decision_note', q.decision_note, 'created_at', q.created_at) order by q.created_at desc), '[]'::jsonb)
                    from (select * from public.cms_att_requests where person_id = v and status <> 'cancelled' order by created_at desc limit 30) q),
    'req_to_approve', (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'name', em.employee_name, 'employee_id', em.employee_id, 'work_date', q.work_date,
                      'kind', q.kind, 'minutes', q.minutes, 'reason', q.reason, 'created_at', q.created_at) order by q.created_at), '[]'::jsonb)
                   from public.cms_att_requests q join public.employee_master em on em.id = q.person_id
                   where q.status = 'pending' and q.person_id <> v and (q.approver_id = v or private.cms_att_is_above(q.person_id, v))),
    'absences', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'work_date', a.work_date, 'days', a.days, 'status', a.status, 'reply', a.reply) order by a.work_date desc), '[]'::jsonb)
                 from public.cms_att_absences a where a.person_id = v and a.work_date >= private.cms_att_today() - 45 and a.status in ('proposed', 'disputed')
                   and private.cms_att_day(v, a.work_date)->>'status' = 'absent'),
    'can_outings', public.cms_can('attendance', 'V') or public.cms_can('attendance.team_outings', 'V'))
$$;

do $p$
declare d text;
begin
  -- My Attendance and the clock card get the extra data
  d := pg_get_functiondef('public.cms_att_me(text,date)'::regprocedure);
  if position('  return jsonb_build_object(' || chr(10) || '    ''mode'', md,' in d) = 0 then raise exception 'patch point missing in cms_att_me'; end if;
  execute replace(d, '  return jsonb_build_object(' || chr(10) || '    ''mode'', md,', '  return private.cms_att_client(v) || jsonb_build_object(' || chr(10) || '    ''mode'', md,');
  d := pg_get_functiondef('public.cms_att_dash(text)'::regprocedure);
  if position('return jsonb_build_object(''active'', true,' in d) = 0 then raise exception 'patch point missing in cms_att_dash'; end if;
  execute replace(d, 'return jsonb_build_object(''active'', true,', 'return private.cms_att_client(v) || jsonb_build_object(''active'', true,');
  -- settings: the new keys
  d := pg_get_functiondef('public.cms_att_settings_save(jsonb)'::regprocedure);
  if position('''ot_unclaimed_min'') then' in d) = 0 then raise exception 'patch point missing in settings_save'; end if;
  execute replace(d, '''ot_unclaimed_min'') then', '''ot_unclaimed_min'',''out_grace_min'',''duty_gps_required'',''duty_photo'',''photo_keep_days'',''clockin_photo_outside'',''duty_mileage_prompt'',''duty_receipt_prompt'',''duty_back_grace_min'',''offline_queue'',''offline_max_min'') then');
  -- centres: PIC and the photo setting; people: the photo setting
  d := pg_get_functiondef('public.cms_att_site_save(uuid,jsonb)'::regprocedure);
  if position('  perform private.cms_log(case when p_id is null' in d) = 0 then raise exception 'patch point missing in site_save'; end if;
  execute replace(d, '  perform private.cms_log(case when p_id is null',
    '  update public.cms_att_sites set pic_person_id = case when p ? ''pic_person_id'' then nullif(p->>''pic_person_id'', '''')::uuid else pic_person_id end,
    duty_photo = case when p ? ''duty_photo'' then (nullif(p->>''duty_photo'', ''''))::boolean else duty_photo end where id = sid;
  perform private.cms_log(case when p_id is null');
  d := pg_get_functiondef('public.cms_att_person_save(uuid,jsonb)'::regprocedure);
  if position('  perform private.cms_log(''update'', ''attendance_person''' in d) = 0 then raise exception 'patch point missing in person_save'; end if;
  execute replace(d, '  perform private.cms_log(''update'', ''attendance_person''',
    '  if p ? ''duty_photo'' then update public.cms_att_people set duty_photo = (nullif(p->>''duty_photo'', ''''))::boolean where person_id = p_person; end if;
  perform private.cms_log(''update'', ''attendance_person''');
  -- setup: other-centre grants per person
  d := pg_get_functiondef('public.cms_att_setup()'::regprocedure);
  if position('''tester'', coalesce(a.tester, false),' in d) = 0 then raise exception 'patch point missing in setup'; end if;
  execute replace(d, '''tester'', coalesce(a.tester, false),', '''any_by_role'', private.cms_att_role_any(em.id), ''exempt'', private.cms_att_exempt(em.id),
                ''grants'', (select coalesce(jsonb_agg(jsonb_build_object(''id'', g.id, ''sites'', (select coalesce(jsonb_agg(s.name), ''[]''::jsonb) from public.cms_att_sites s where s.id = any (g.site_ids)),
                   ''any'', g.site_ids is null, ''from'', g.date_from, ''to'', g.date_to, ''reason'', g.reason, ''by'', g.granted_by_name, ''at'', g.granted_at) order by g.granted_at desc), ''[]''::jsonb)
                   from public.cms_att_centre_grants g where g.person_id = em.id and g.revoked_at is null and (g.date_to is null or g.date_to >= private.cms_att_today())),
                ''tester'', coalesce(a.tester, false),');
  -- going Live also clears test requests and absences
  d := pg_get_functiondef('public.cms_att_mode_set(text,boolean)'::regprocedure);
  if position('delete from public.cms_att_corrections where is_test; get diagnostics nc = row_count;' in d) = 0 then raise exception 'patch point missing in mode_set'; end if;
  execute replace(d, 'delete from public.cms_att_corrections where is_test; get diagnostics nc = row_count;',
    'update public.cms_att_records set request_id = null where request_id in (select id from public.cms_att_requests where is_test);
    delete from public.cms_att_corrections where is_test; get diagnostics nc = row_count;
    delete from public.cms_att_requests where is_test; delete from public.cms_att_absences where is_test;');
  -- payroll posting: annual leave for absences
  d := pg_get_functiondef('public.cms_att_payroll_post(date,uuid[],jsonb)'::regprocedure);
  if position('if k not in (''UPL'',''UPH'',''PT_HOURS'') then' in d) = 0 then raise exception 'patch point missing in payroll_post'; end if;
  d := replace(d, 'if k not in (''UPL'',''UPH'',''PT_HOURS'') then', 'if k not in (''UPL'',''AL'',''UPH'',''PT_HOURS'') then');
  d := replace(d, '(k = ''UPL'' and q > 1)', '(k in (''UPL'',''AL'') and q > 1)');
  d := replace(d, 'if k in (''UPL'',''UPH'') then', 'if k in (''UPL'',''AL'',''UPH'') then');
  d := replace(d, 'case when k = ''UPL'' and q = 0.5 then ''am'' else ''none'' end, case when k = ''UPL'' then q else 0 end,',
                  'case when k in (''UPL'',''AL'') and q = 0.5 then ''am'' else ''none'' end, case when k in (''UPL'',''AL'') then q else 0 end,');
  d := replace(d, 'case when k = ''UPL'' then ''No clock-in (attendance)'' else ''Late (attendance)'' end', 'case when k in (''UPL'',''AL'') then ''No clock-in (attendance)'' else ''Late / left early (attendance)'' end');
  execute d;
end $p$;
alter table public.cms_att_payroll_posts drop constraint if exists cms_att_payroll_posts_kind_check;
alter table public.cms_att_payroll_posts add constraint cms_att_payroll_posts_kind_check check (kind in ('UPL','AL','UPH','PT_HOURS'));

-- bell: requests to decide, my absences to look at
create or replace function public.cms_att_pending()
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare me uuid := private.cms_me(); hr boolean := public.cms_can('attendance', 'V'); mine boolean; dy jsonb;
begin
  mine := private.cms_att_active(me);
  if mine then dy := private.cms_att_day(me, private.cms_att_today()); end if;
  return jsonb_build_object(
    'mode', private.cms_att_mode(), 'my_active', mine,
    'my_open', case when mine then dy->>'status' in ('in','lunch','duty') end,
    'my_status', dy->>'status',
    'my_late_today', case when mine and coalesce((private.cms_att_set('late_warning_daily'))::boolean, true) then (dy->>'late_min')::int else 0 end,
    'my_month_late', case when mine then private.cms_att_month_late(me, private.cms_att_today()) end,
    'my_duty_overdue', case when mine then (dy->>'duty_overdue')::boolean else false end,
    'my_absences', case when mine then (select count(*) from public.cms_att_absences a where a.person_id = me and a.status = 'proposed' and a.work_date >= private.cms_att_today() - 14
                                         and private.cms_att_day(me, a.work_date)->>'status' = 'absent') else 0 end,
    'to_approve', case when me is not null then (select count(*) from public.cms_att_corrections c where c.status = 'pending' and c.person_id <> me and private.cms_att_is_above(c.person_id, me)) else 0 end,
    'req_to_approve', case when me is not null then (select count(*) from public.cms_att_requests q where q.status = 'pending' and q.person_id <> me
                                                      and (q.approver_id = me or private.cms_att_is_above(q.person_id, me))) else 0 end,
    'hr_requests', case when hr then (select count(*) from public.cms_att_requests q join public.employee_master em on em.id = q.person_id
                         where q.status = 'pending' and q.approver_id is null and public.cms_can('attendance', 'A', private.cms_canon(em.company_code))) else 0 end,
    'hr_corrections', case when hr then (select count(*) from public.cms_att_corrections c join public.employee_master em on em.id = c.person_id
                         where c.status = 'pending' and public.cms_can('attendance', 'A', private.cms_canon(em.company_code))) else 0 end,
    'hr_devices', case when hr then (select count(*) from public.cms_att_devices d join public.employee_master em on em.id = d.person_id
                     where d.status = 'pending' and public.cms_can('attendance', 'E', private.cms_canon(em.company_code))) else 0 end);
end $$;

-- payroll: one person's month (absences as annual / unpaid leave, late and early minutes)
create or replace function private.cms_att_pay_person(p uuid, m date) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  eid bigint; emp record; hourly boolean := false; td date := private.cms_att_today(); live_since date := nullif(private.cms_att_set('live_since') #>> '{}', '')::date;
  first_rec date; d0 date; d1 date; d date; dy jsonb; props jsonb := '[]'::jsonb; issues jsonb := '[]'::jsonb; ot jsonb := '[]'::jsonb;
  late_on boolean := coalesce((private.cms_att_set('pay_lateness_deduct'))::boolean, false);
  tol int := coalesce((private.cms_att_set('ot_check_tolerance_min'))::int, 15); unclaimed int := coalesce((private.cms_att_set('ot_unclaimed_min'))::int, 60);
  te record; ab public.cms_att_absences; fi timestamptz; lo timestamptz; ws time; we time; stayed int; worked int; claimed int; posted jsonb; pend int; noout int := 0; flagged int := 0; ot_dates date[] := '{}';
begin
  select e.id into eid from public.eppd_employees e where e.employee_master_id = p limit 1;
  if eid is null then return jsonb_build_object('linked', false); end if;
  select min(em.join_date) join_date, case when bool_or(em.resigned_date is null) then null else max(em.resigned_date) end resigned_date
    into emp from public.eppd_employments em where em.employee_id = eid;
  select coalesce((select sh.pay_basis = 'hourly' from public.eppd_salary_history sh join public.eppd_assignments a on a.id = sh.assignment_id
                    join public.eppd_employments em on em.id = a.employment_id
                   where em.employee_id = eid and sh.effective_from <= (m + interval '1 month - 1 day')::date
                     and (a.end_date is null or a.end_date >= m) order by a.is_primary desc, sh.effective_from desc limit 1), false) into hourly;
  select min(work_date) into first_rec from public.cms_att_records where person_id = p and not voided;
  -- days counted: from the go-live date (or, before going live, the person's first record) to yesterday, within the month and the employment
  d0 := greatest(m, coalesce(live_since, first_rec, td), coalesce(emp.join_date, m));
  d1 := least((m + interval '1 month - 1 day')::date, td - 1, coalesce(emp.resigned_date, td));
  select coalesce(jsonb_object_agg(x.kind || ':' || x.work_date, x.qty), '{}'::jsonb) into posted from public.cms_att_payroll_posts x where x.period = m and x.person_id = p;
  select count(*) into pend from public.cms_att_corrections c where c.person_id = p and c.status = 'pending' and c.work_date between m and (m + interval '1 month - 1 day')::date;

  d := d0;
  while d <= d1 loop
    dy := private.cms_att_day(p, d);
    fi := (dy->>'first_in')::timestamptz; lo := (dy->>'last_out')::timestamptz;
    ws := nullif(dy->>'work_start', '')::time; we := nullif(dy->>'work_end', '')::time;
    if (dy->>'flagged')::boolean then flagged := flagged + 1; end if;
    if dy->>'status' = 'no_out' then
      noout := noout + 1;
      issues := issues || jsonb_build_object('code', 'no_out', 'date', d, 'text', format('No clock-out on %s; ask for a correction before payroll.', to_char(d, 'DD Mon')));
    elsif dy->>'status' = 'absent' or (dy->>'status' = 'leave' and (posted ? ('AL:' || d) or posted ? ('UPL:' || d))) then
      select * into ab from public.cms_att_absences a where a.person_id = p and a.work_date = d;
      if exists (select 1 from public.cms_att_corrections c where c.person_id = p and c.work_date = d and c.status = 'pending') then
        issues := issues || jsonb_build_object('code', 'pending_absent', 'date', d, 'text', format('No clock-in on %s, but a correction is waiting for approval.', to_char(d, 'DD Mon')));
      elsif ab.status = 'excused' then
        issues := issues || jsonb_build_object('code', 'absent_excused', 'date', d, 'info', true, 'text', format('No clock-in on %s; the absence was excused by the HOD / PIC (%s). Record the right leave if needed.', to_char(d, 'DD Mon'), coalesce(ab.reply, '')));
      elsif not hourly then
        -- annual leave if there is a balance, else unpaid leave: the screen works out the balance; HR confirms
        props := props || jsonb_build_object('kind', 'ABSENT', 'date', d, 'qty', coalesce(posted->>('AL:' || d), posted->>('UPL:' || d), dy->>'absent_days', '1')::numeric,
          'default', ab.status is distinct from 'disputed', 'posted', coalesce(posted->('AL:' || d), posted->('UPL:' || d)),
          'posted_kind', case when posted ? ('AL:' || d) then 'AL' when posted ? ('UPL:' || d) then 'UPL' end,
          'absence_status', ab.status, 'reply', ab.reply,
          'note', case when ab.status = 'disputed' then format('No clock-in and no leave; the staff member says: %s (waiting for the HOD / PIC)', ab.reply)
                       when coalesce((dy->>'absent_days')::numeric, 1) = 0.5 then 'Half a working day with no clock-in (the other half is leave)'
                       else 'Working day with no clock-in, no leave and no holiday' end);
      end if;
    end if;
    if (coalesce((dy->>'late_min')::int, 0) + coalesce((dy->>'early_min')::int, 0)) > 0 and not hourly and (dy->>'workday')::boolean and dy->>'holiday' is null then
      props := props || jsonb_build_object('kind', 'UPH', 'date', d, 'qty', round((coalesce((dy->>'late_min')::int, 0) + coalesce((dy->>'early_min')::int, 0))::numeric / 60, 2),
        'minutes', coalesce((dy->>'late_min')::int, 0) + coalesce((dy->>'early_min')::int, 0),
        'default', late_on, 'enabled', late_on, 'posted', posted->('UPH:' || d),
        'note', concat_ws('; ', case when (dy->>'late_min')::int > 0 then format('Late %s min (start %s, clocked in %s)', dy->>'late_min', dy->>'work_start', to_char(private.cms_att_local(fi), 'HH24:MI')) end,
                                case when (dy->>'early_min')::int > 0 then format('Left %s min early (end %s, clocked out %s)', dy->>'early_min', dy->>'work_end', to_char(private.cms_att_local(lo), 'HH24:MI')) end)
                || case when exists (select 1 from jsonb_array_elements(dy->'requests') q where q->>'status' = 'pending' and q->>'kind' in ('late_in','early_out')) then ' — request waiting for the HOD / PIC' else '' end);
    end if;
    if hourly and dy->>'worked_min' is not null and (dy->>'worked_min')::int > 0 then
      props := props || jsonb_build_object('kind', 'PT_HOURS', 'date', d, 'qty', round((dy->>'worked_min')::numeric / 60, 2), 'default',
        not exists (select 1 from public.eppd_time_entries t where t.employee_id = eid and t.category = 'PT_HOURS' and t.source <> 'attendance'
                      and (t.work_date = d or (t.note = 'Monthly total (Part-time hours)' and t.work_date between m and (m + interval '1 month - 1 day')::date))),
        'existing', (select sum(t.hours) from public.eppd_time_entries t where t.employee_id = eid and t.work_date = d and t.category = 'PT_HOURS' and t.source <> 'attendance'),
        'posted', posted->('PT_HOURS:' || d),
        'note', format('Worked %s–%s%s', to_char(private.cms_att_local(fi), 'HH24:MI'), to_char(private.cms_att_local(lo), 'HH24:MI'),
                       case when (dy->>'break_min')::int > 0 then format(', less %s min break', dy->>'break_min') else '' end));
    end if;
    d := d + 1;
  end loop;

  -- overtime claims (OTCF and any other overtime entries) for the month, checked against the clock records
  for te in select t.* from public.eppd_time_entries t where t.employee_id = eid and t.category <> 'PT_HOURS' and t.hours > 0
              and ((t.pay_period is null and t.work_date between m and (m + interval '1 month - 1 day')::date) or t.pay_period = m)
              order by t.work_date, t.from_time loop
    ot_dates := array_append(ot_dates, te.work_date);
    if te.work_date < coalesce(live_since, first_rec, td) then continue; end if;   -- before attendance started: nothing to compare
    dy := private.cms_att_day(p, te.work_date);
    fi := (dy->>'first_in')::timestamptz; lo := (dy->>'last_out')::timestamptz; we := nullif(dy->>'work_end', '')::time;
    claimed := round(te.hours * 60);
    if fi is null then
      ot := ot || jsonb_build_object('code', 'ot_no_clock', 'entry_id', te.id, 'date', te.work_date, 'hours', te.hours, 'category', te.category, 'serial', te.otcf_serial,
        'text', format('Overtime %s h claimed on %s, but there is no clock-in that day.', te.hours::float8, to_char(te.work_date, 'DD Mon')));
      continue;
    end if;
    if lo is null then
      ot := ot || jsonb_build_object('code', 'ot_no_out', 'entry_id', te.id, 'date', te.work_date, 'hours', te.hours, 'category', te.category, 'serial', te.otcf_serial,
        'text', format('Overtime %s h claimed on %s, but there is no clock-out that day.', te.hours::float8, to_char(te.work_date, 'DD Mon')));
      continue;
    end if;
    if te.from_time is not null and te.to_time is not null then
      if (te.work_date + te.from_time) < private.cms_att_local(fi) - make_interval(mins => tol)
         or (te.work_date + te.to_time + case when te.to_time <= te.from_time then interval '1 day' else interval '0' end) > private.cms_att_local(lo) + make_interval(mins => tol) then
        ot := ot || jsonb_build_object('code', 'ot_outside', 'entry_id', te.id, 'date', te.work_date, 'hours', te.hours, 'category', te.category, 'serial', te.otcf_serial,
          'text', format('Overtime claimed %s–%s on %s, outside the clock records (%s–%s).', to_char(te.from_time, 'HH24:MI'), to_char(te.to_time, 'HH24:MI'),
                         to_char(te.work_date, 'DD Mon'), to_char(private.cms_att_local(fi), 'HH24:MI'), to_char(private.cms_att_local(lo), 'HH24:MI')));
      end if;
    end if;
    worked := ceil(extract(epoch from (lo - fi)) / 60)::int;
    if te.category = 'OT_NORMAL' and we is not null then
      stayed := ceil(extract(epoch from (private.cms_att_local(lo) - (te.work_date + we))) / 60)::int;
      claimed := round((select sum(t.hours) from public.eppd_time_entries t where t.employee_id = eid and t.work_date = te.work_date and t.category = 'OT_NORMAL') * 60);
      if claimed > greatest(stayed, 0) + tol and not exists (select 1 from jsonb_array_elements(ot) o where o->>'code' = 'ot_more' and (o->>'date')::date = te.work_date) then
        ot := ot || jsonb_build_object('code', 'ot_more', 'entry_id', te.id, 'date', te.work_date, 'hours', round(claimed::numeric / 60, 2), 'category', te.category, 'serial', te.otcf_serial,
          'text', format('Overtime %s claimed on %s, but the clock-out (%s) was %s after the normal end (%s).', private.cms_att_hm(claimed), to_char(te.work_date, 'DD Mon'),
                         to_char(private.cms_att_local(lo), 'HH24:MI'), case when stayed <= 0 then 'not' else private.cms_att_hm(stayed) end, to_char(we, 'HH24:MI')));
      end if;
    elsif te.category <> 'OT_NORMAL' then
      claimed := round((select sum(t.hours) from public.eppd_time_entries t where t.employee_id = eid and t.work_date = te.work_date and t.category <> 'PT_HOURS' and t.category <> 'OT_NORMAL') * 60);
      if claimed > worked + tol and not exists (select 1 from jsonb_array_elements(ot) o where o->>'code' = 'ot_more' and (o->>'date')::date = te.work_date) then
        ot := ot || jsonb_build_object('code', 'ot_more', 'entry_id', te.id, 'date', te.work_date, 'hours', round(claimed::numeric / 60, 2), 'category', te.category, 'serial', te.otcf_serial,
          'text', format('%s claimed on %s, but clocked in for only %s (%s–%s).', private.cms_att_hm(claimed), to_char(te.work_date, 'DD Mon'), private.cms_att_hm(worked),
                         to_char(private.cms_att_local(fi), 'HH24:MI'), to_char(private.cms_att_local(lo), 'HH24:MI')));
      end if;
    end if;
    if exists (select 1 from public.cms_att_records r where r.person_id = p and r.work_date = te.work_date and not r.voided
                 and (r.flags && array['outside','new_device','correction','low_accuracy'] or r.source <> 'phone')) then
      ot := ot || jsonb_build_object('code', 'ot_flagged', 'entry_id', te.id, 'date', te.work_date, 'hours', te.hours, 'category', te.category, 'serial', te.otcf_serial, 'info', true,
        'text', format('Overtime on %s: the clock records that day are marked (outside the area, a new phone, poor GPS or added by correction). Check before paying.', to_char(te.work_date, 'DD Mon')));
    end if;
  end loop;

  -- the other way round: long stays or work on an off day with no overtime claim (for HR to check; nothing is added to pay)
  d := d0;
  while d <= d1 loop
    if not (d = any (ot_dates)) then
      dy := private.cms_att_day(p, d);
      fi := (dy->>'first_in')::timestamptz; lo := (dy->>'last_out')::timestamptz; we := nullif(dy->>'work_end', '')::time;
      if fi is not null and lo is not null then
        if (dy->>'workday')::boolean is false or dy->>'holiday' is not null then
          ot := ot || jsonb_build_object('code', 'ot_unclaimed_day', 'date', d, 'info', true,
            'text', format('Clocked in on %s (%s, %s–%s) with no overtime claim.', to_char(d, 'Dy DD Mon'), coalesce(dy->>'holiday', 'not a working day'),
                           to_char(private.cms_att_local(fi), 'HH24:MI'), to_char(private.cms_att_local(lo), 'HH24:MI')));
        elsif we is not null then
          stayed := ceil(extract(epoch from (private.cms_att_local(lo) - (d + we))) / 60)::int;
          if stayed >= unclaimed then
            ot := ot || jsonb_build_object('code', 'ot_unclaimed', 'date', d, 'info', true,
              'text', format('Clocked out %s after the normal end on %s (%s), with no overtime claim.', private.cms_att_hm(stayed), to_char(d, 'DD Mon'), to_char(private.cms_att_local(lo), 'HH24:MI')));
          end if;
        end if;
      end if;
    end if;
    d := d + 1;
  end loop;

  if hourly and exists (select 1 from public.eppd_time_entries t where t.employee_id = eid and t.category = 'PT_HOURS' and t.note = 'Monthly total (Part-time hours)'
                         and t.work_date between m and (m + interval '1 month - 1 day')::date) then
    issues := issues || jsonb_build_object('code', 'pt_monthly', 'text', 'A monthly total of part-time hours was already typed in Payroll › Part-time Hours; the attendance hours are left unticked so they are not counted twice.');
  end if;
  if exists (select 1 from public.cms_att_requests q where q.person_id = p and q.status = 'pending' and q.work_date between m and (m + interval '1 month - 1 day')::date) then
    issues := issues || jsonb_build_object('code', 'requests', 'text', format('%s attendance request(s) still waiting for the HOD / PIC this month.',
      (select count(*) from public.cms_att_requests q where q.person_id = p and q.status = 'pending' and q.work_date between m and (m + interval '1 month - 1 day')::date)));
  end if;
  if pend > 0 then issues := issues || jsonb_build_object('code', 'pending', 'text', format('%s correction%s waiting for approval this month.', pend, case when pend = 1 then '' else 's' end)); end if;
  if flagged > 0 then issues := issues || jsonb_build_object('code', 'flagged', 'info', true, 'text', format('%s day%s with marked clock records (outside the area, new phone, poor GPS or correction).', flagged, case when flagged = 1 then '' else 's' end)); end if;

  return jsonb_build_object('linked', true, 'employee_id', eid, 'hourly', hourly, 'from', case when d0 <= d1 then d0 end, 'to', case when d0 <= d1 then d1 end,
    'proposals', props, 'issues', issues, 'ot', ot, 'no_out', noout, 'pending', pend,
    'posted_count', (select count(*) from public.cms_att_payroll_posts x where x.period = m and x.person_id = p));
end $$;

-- nightly: tag yesterday's absences (00:10 Malaysia), then the att-notify function sends the notices and removes old photos (00:25)
create extension if not exists pg_net;
do $c$
begin
  perform cron.unschedule(jobid) from cron.job where jobname in ('cms-att-absences', 'cms-att-nightly');
  perform cron.schedule('cms-att-absences', '10 16 * * *', $j$select private.cms_att_tag_absences(((now() at time zone 'Asia/Kuala_Lumpur')::date - 1))$j$);
  perform cron.schedule('cms-att-nightly', '25 16 * * *',
    $j$select net.http_post(url := 'https://vzngfswtofegimfcoigx.supabase.co/functions/v1/att-notify', body := '{"event":"nightly"}'::jsonb, headers := '{"Content-Type":"application/json"}'::jsonb)$j$);
end $c$;

-- hardening (applied as cms_attendance_b3_hardening): the photo checks are for signed-in users only
revoke all on function public.cms_att_photo_can_read(text) from public, anon;
revoke all on function public.cms_att_photo_can_write(text) from public, anon;
grant execute on function public.cms_att_photo_can_read(text) to authenticated;
grant execute on function public.cms_att_photo_can_write(text) to authenticated;
do $$ declare f regprocedure; begin
  for f in select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'private' and p.proname = 'cms_att_photo_ok' loop
    execute format('alter function %s set search_path = public, pg_temp', f);
  end loop;
end $$;
