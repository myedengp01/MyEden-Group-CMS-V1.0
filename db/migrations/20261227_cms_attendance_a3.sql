-- PRI-012 · A3 attendance → payroll link (v2026.12.27)
-- CLC 27 Dec 2026:
--   lateness: built as unpaid hours (exact minutes, EA s.18A) but switched OFF until the handbook / LOEC clause is in place
--   absent working days: proposed as unpaid leave, posted only when HR ticks them
--   overtime: comes only from approved OTCF claims; attendance is used to check them and flag anything that doesn't tally
--   part-time hours: hourly-paid staff's worked hours come from attendance, HR confirms before posting
-- Posting writes ordinary payroll records (unpaid leave, unpaid hours, part-time hours) marked source = 'attendance'; posting a month again
-- replaces the earlier attendance-posted records for those people. Posting only works when attendance is Live and the payroll month is open.

alter table public.eppd_leave_records drop constraint if exists eppd_leave_records_source_check;
alter table public.eppd_leave_records add constraint eppd_leave_records_source_check check (source = any (array['manual','import','attendance']));
alter table public.eppd_time_entries drop constraint if exists eppd_time_entries_source_check;
alter table public.eppd_time_entries add constraint eppd_time_entries_source_check check (source = any (array['manual','otcf','import','attendance']));

insert into public.cms_att_settings (key, value) values
  ('pay_lateness_deduct', 'false'::jsonb),
  ('ot_check_tolerance_min', '15'::jsonb),
  ('ot_unclaimed_min', '60'::jsonb),
  ('live_since', 'null'::jsonb)
on conflict (key) do nothing;

create table if not exists public.cms_att_payroll_posts (
  id uuid primary key default gen_random_uuid(),
  period date not null check (extract(day from period) = 1),
  person_id uuid not null references public.employee_master(id) on delete cascade,
  employee_id bigint not null,
  kind text not null check (kind in ('UPL','UPH','PT_HOURS')),
  work_date date not null,
  qty numeric not null,
  eppd_table text not null check (eppd_table in ('eppd_leave_records','eppd_time_entries')),
  eppd_row_id bigint not null,
  posted_at timestamptz not null default now(),
  posted_by uuid
);
create index if not exists cms_att_payroll_posts_period on public.cms_att_payroll_posts (period, person_id);
alter table public.cms_att_payroll_posts enable row level security;

create or replace function private.cms_att_hm(m int) returns text language sql immutable as $$
  select case when m >= 60 then (m / 60) || ' h' || case when m % 60 > 0 then ' ' || (m % 60) || ' min' else '' end else m || ' min' end
$$;

-- one person's month, worked out from attendance: proposals for payroll, open issues, overtime checks
create or replace function private.cms_att_pay_person(p uuid, m date) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  eid bigint; emp record; hourly boolean := false; td date := private.cms_att_today(); live_since date := nullif(private.cms_att_set('live_since') #>> '{}', '')::date;
  first_rec date; d0 date; d1 date; d date; dy jsonb; props jsonb := '[]'::jsonb; issues jsonb := '[]'::jsonb; ot jsonb := '[]'::jsonb;
  late_on boolean := coalesce((private.cms_att_set('pay_lateness_deduct'))::boolean, false);
  tol int := coalesce((private.cms_att_set('ot_check_tolerance_min'))::int, 15); unclaimed int := coalesce((private.cms_att_set('ot_unclaimed_min'))::int, 60);
  te record; fi timestamptz; lo timestamptz; ws time; we time; stayed int; worked int; claimed int; posted jsonb; pend int; noout int := 0; flagged int := 0; ot_dates date[] := '{}';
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
    elsif dy->>'status' = 'absent' then
      if exists (select 1 from public.cms_att_corrections c where c.person_id = p and c.work_date = d and c.status = 'pending') then
        issues := issues || jsonb_build_object('code', 'pending_absent', 'date', d, 'text', format('No clock-in on %s, but a correction is waiting for approval.', to_char(d, 'DD Mon')));
      elsif not hourly then
        props := props || jsonb_build_object('kind', 'UPL', 'date', d, 'qty', 1, 'default', false, 'posted', posted->('UPL:' || d),
          'note', 'Working day with no clock-in, no leave and no holiday');
      end if;
    end if;
    if coalesce((dy->>'late_min')::int, 0) > 0 and not hourly and (dy->>'workday')::boolean and dy->>'holiday' is null then
      props := props || jsonb_build_object('kind', 'UPH', 'date', d, 'qty', round((dy->>'late_min')::numeric / 60, 2), 'minutes', (dy->>'late_min')::int,
        'default', late_on, 'enabled', late_on, 'posted', posted->('UPH:' || d),
        'note', format('Late %s min (start %s, clocked in %s)', dy->>'late_min', dy->>'work_start', to_char(private.cms_att_local(fi), 'HH24:MI')));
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
  if pend > 0 then issues := issues || jsonb_build_object('code', 'pending', 'text', format('%s correction%s waiting for approval this month.', pend, case when pend = 1 then '' else 's' end)); end if;
  if flagged > 0 then issues := issues || jsonb_build_object('code', 'flagged', 'info', true, 'text', format('%s day%s with marked clock records (outside the area, new phone, poor GPS or correction).', flagged, case when flagged = 1 then '' else 's' end)); end if;

  return jsonb_build_object('linked', true, 'employee_id', eid, 'hourly', hourly, 'from', case when d0 <= d1 then d0 end, 'to', case when d0 <= d1 then d1 end,
    'proposals', props, 'issues', issues, 'ot', ot, 'no_out', noout, 'pending', pend,
    'posted_count', (select count(*) from public.cms_att_payroll_posts x where x.period = m and x.person_id = p));
end $$;

-- who is in the payroll link for a month: people who clock in (Live) or the testers (Test run)
create or replace function private.cms_att_pay_people(m date) returns setof uuid language sql stable security definer set search_path = public, pg_temp as $$
  select em.id from public.employee_master em left join public.cms_att_access a on a.person_id = em.id
  where not coalesce(a.blocked, false) and private.cms_self_on(em.id, 'attendance')
    and case private.cms_att_mode() when 'live' then (private.cms_att_plan(em.id)->>'required')::boolean when 'test' then coalesce(a.tester, false) else false end
    and (em.employment_status = 'active' or exists (select 1 from public.cms_att_records r where r.person_id = em.id and r.work_date >= m))
$$;

create or replace function public.cms_att_payroll_preview(p_period date)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare m date := date_trunc('month', p_period)::date;
begin
  perform private.cms_require('attendance', 'V');
  return jsonb_build_object('period', m, 'mode', private.cms_att_mode(), 'today', private.cms_att_today(),
    'live_since', private.cms_att_set('live_since'), 'lateness_on', private.cms_att_set('pay_lateness_deduct'),
    'can_post', (public.cms_can('payroll', 'E') or public.cms_can('payroll.prepare', 'V')) and private.cms_att_mode() = 'live',
    'run', (select jsonb_build_object('status', r.status, 'updated_at', r.updated_at) from public.eppd_pay_runs r where r.period = m),
    'people', (select coalesce(jsonb_agg(x order by x->>'name'), '[]'::jsonb) from (
       select jsonb_build_object('person_id', em.id, 'name', em.employee_name, 'employee_code', em.employee_id, 'department', em.department,
         'company', private.cms_canon(em.company_code)) || private.cms_att_pay_person(em.id, m) x
       from public.employee_master em where em.id in (select private.cms_att_pay_people(m))
         and public.cms_can('attendance', 'V', private.cms_canon(em.company_code))) q));
end $$;

-- post the ticked lines: replaces this month's earlier attendance-posted records for the people listed
create or replace function public.cms_att_payroll_post(p_period date, p_people uuid[], p_items jsonb)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare m date := date_trunc('month', p_period)::date; pid uuid; eid bigint; it jsonb; k text; dt date; q numeric; rid bigint; n_del int := 0; n_ins int := 0; em public.employee_master;
  late_on boolean := coalesce((private.cms_att_set('pay_lateness_deduct'))::boolean, false); x record;
begin
  perform private.cms_require('attendance', 'V');
  if not (public.cms_can('payroll', 'E') or public.cms_can('payroll.prepare', 'V')) then raise exception 'You need permission to prepare payroll to post attendance to it.'; end if;
  if private.cms_att_mode() <> 'live' then raise exception 'Posting to payroll works once attendance is Live (records made in a test run are not sent to payroll).'; end if;
  if exists (select 1 from public.eppd_pay_runs r where r.period = m and r.status = 'finalised') then raise exception 'The % payroll is finalised. Reopen it first.', to_char(m, 'FMMonth YYYY'); end if;
  foreach pid in array coalesce(p_people, '{}') loop
    select * into em from public.employee_master where id = pid;
    if em.id is null then continue; end if;
    perform private.cms_require('attendance', 'V', private.cms_canon(em.company_code));
    select e.id into eid from public.eppd_employees e where e.employee_master_id = pid limit 1;
    if eid is null then raise exception '% is not in payroll yet.', em.employee_name; end if;
    -- take back what was posted before for this person and month
    for x in select * from public.cms_att_payroll_posts where period = m and person_id = pid loop
      if x.eppd_table = 'eppd_leave_records' then delete from public.eppd_leave_records where id = x.eppd_row_id and source = 'attendance';
      else delete from public.eppd_time_entries where id = x.eppd_row_id and source = 'attendance'; end if;
      n_del := n_del + 1;
    end loop;
    delete from public.cms_att_payroll_posts where period = m and person_id = pid;
    for it in select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) j where j->>'person_id' = pid::text loop
      k := it->>'kind'; dt := (it->>'date')::date; q := (it->>'qty')::numeric;
      if k not in ('UPL','UPH','PT_HOURS') then raise exception 'Unknown line %.', k; end if;
      if dt < m or dt >= (m + interval '1 month')::date then raise exception 'Date % is not in %.', dt, to_char(m, 'FMMonth YYYY'); end if;
      if q is null or q <= 0 or (k = 'UPL' and q > 1) or q > 24 then raise exception 'Check the amount on % (%).', dt, k; end if;
      if k = 'UPH' and not late_on then raise exception 'Lateness deduction is switched off (Attendance › Settings).'; end if;
      if k in ('UPL','UPH') then
        insert into public.eppd_leave_records (employee_id, leave_type, date_from, date_to, half_day, days, hours, status, source, note, created_by)
        values (eid, k, dt, dt, case when k = 'UPL' and q = 0.5 then 'am' else 'none' end, case when k = 'UPL' then q else 0 end, case when k = 'UPH' then q end,
                'taken', 'attendance', left(coalesce(it->>'note', case when k = 'UPL' then 'No clock-in (attendance)' else 'Late (attendance)' end), 300), auth.uid())
        returning id into rid;
        insert into public.cms_att_payroll_posts (period, person_id, employee_id, kind, work_date, qty, eppd_table, eppd_row_id, posted_by) values (m, pid, eid, k, dt, q, 'eppd_leave_records', rid, auth.uid());
      else
        insert into public.eppd_time_entries (employee_id, work_date, category, hours, source, note, created_by)
        values (eid, dt, 'PT_HOURS', q, 'attendance', left(coalesce(it->>'note', 'Worked hours (attendance)'), 300), auth.uid())
        returning id into rid;
        insert into public.cms_att_payroll_posts (period, person_id, employee_id, kind, work_date, qty, eppd_table, eppd_row_id, posted_by) values (m, pid, eid, k, dt, q, 'eppd_time_entries', rid, auth.uid());
      end if;
      n_ins := n_ins + 1;
    end loop;
  end loop;
  perform private.cms_log('update', 'attendance_payroll', to_char(m, 'YYYY-MM'), null,
    format('Attendance posted to the %s payroll: %s line(s) for %s people (%s earlier line(s) replaced)', to_char(m, 'FMMonth YYYY'), n_ins, coalesce(array_length(p_people, 1), 0), n_del),
    jsonb_build_object('people', p_people, 'lines', n_ins, 'replaced', n_del));
  return jsonb_build_object('posted', n_ins, 'replaced', n_del);
end $$;

-- payroll month checks (shown in Payroll › the month › Checks): not posted / changed since posting, open days, overtime not tallying
create or replace function public.cms_att_payroll_checks(p_period date)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare m date := date_trunc('month', p_period)::date; items jsonb := '[]'::jsonb; r record; pp jsonb; o jsonb; want text; have text;
begin
  if not (public.cms_can('payroll', 'V') or public.cms_can('attendance', 'V')) then raise exception 'Not allowed.'; end if;
  if private.cms_att_mode() <> 'live' then return jsonb_build_object('mode', private.cms_att_mode(), 'items', items); end if;
  for r in select em.id, em.employee_name from public.employee_master em where em.id in (select private.cms_att_pay_people(m)) loop
    pp := private.cms_att_pay_person(r.id, m);
    if not coalesce((pp->>'linked')::boolean, false) then continue; end if;
    -- what attendance proposes (default-ticked lines) vs what is posted
    select coalesce(string_agg((x->>'kind') || ':' || (x->>'date') || ':' || (x->>'qty'), ',' order by x->>'kind', x->>'date'), '') into want
      from jsonb_array_elements(pp->'proposals') x where (x->>'default')::boolean or x->>'posted' is not null;
    select coalesce(string_agg(p.kind || ':' || p.work_date || ':' || p.qty::text, ',' order by p.kind, p.work_date), '') into have
      from public.cms_att_payroll_posts p where p.period = m and p.person_id = r.id;
    if (select count(*) from jsonb_array_elements(pp->'proposals')) > 0 and (pp->>'posted_count')::int = 0 then
      items := items || jsonb_build_object('key', 'att_post:' || r.id, 'kind', 'att_post', 'employee_id', (pp->>'employee_id')::bigint, 'name', r.employee_name,
        'text', format('Attendance has %s line(s) for payroll that are not posted yet (absent days, part-time hours or lateness).', jsonb_array_length(pp->'proposals')),
        'detail', jsonb_build_array('Open Attendance › To payroll, tick what applies and post it, or confirm here if nothing should change pay.'),
        'fingerprint', md5(want));
    elsif (pp->>'posted_count')::int > 0 and exists (select 1 from jsonb_array_elements(pp->'proposals') x where x->>'posted' is not null and (x->>'posted')::numeric <> (x->>'qty')::numeric) then
      items := items || jsonb_build_object('key', 'att_post:' || r.id, 'kind', 'att_post', 'employee_id', (pp->>'employee_id')::bigint, 'name', r.employee_name,
        'text', 'Attendance changed after it was posted to payroll (e.g. a correction was approved).',
        'detail', jsonb_build_array('Open Attendance › To payroll and post again, then recalculate.'), 'fingerprint', md5(want || '|' || have));
    end if;
    if (pp->>'no_out')::int > 0 or (pp->>'pending')::int > 0 then
      items := items || jsonb_build_object('key', 'att_open:' || r.id, 'kind', 'att_open', 'employee_id', (pp->>'employee_id')::bigint, 'name', r.employee_name,
        'text', concat_ws(' · ', case when (pp->>'no_out')::int > 0 then format('%s day(s) without a clock-out', pp->>'no_out') end,
                                 case when (pp->>'pending')::int > 0 then format('%s correction(s) waiting for approval', pp->>'pending') end),
        'detail', (select coalesce(jsonb_agg(x->>'text'), '[]'::jsonb) from jsonb_array_elements(pp->'issues') x where x->>'code' in ('no_out', 'pending', 'pending_absent')),
        'fingerprint', (pp->>'no_out') || '|' || (pp->>'pending'));
    end if;
    for o in select * from jsonb_array_elements(pp->'ot') loop
      items := items || jsonb_build_object('key', 'att_ot:' || r.id || ':' || (o->>'date') || ':' || (o->>'code'), 'kind', 'att_ot', 'employee_id', (pp->>'employee_id')::bigint, 'name', r.employee_name,
        'text', o->>'text', 'info', coalesce((o->>'info')::boolean, false),
        'detail', jsonb_build_array(case o->>'code'
          when 'ot_unclaimed' then 'If the overtime was required by the company it must be paid (EA s.60A); ask the staff to claim it in OTCF, or confirm.'
          when 'ot_unclaimed_day' then 'Work on a rest day, off day or public holiday is paid at the EA rates; ask the staff to claim it in OTCF, or confirm.'
          when 'ot_flagged' then 'Check the clock records in Attendance › Records before paying.'
          else 'Check the OTCF claim' || coalesce(' ' || (o->>'serial'), '') || ' against the clock records; correct the claim or the attendance, or confirm.' end),
        'fingerprint', coalesce(o->>'hours', '') || '|' || coalesce(o->>'entry_id', ''));
    end loop;
  end loop;
  return jsonb_build_object('mode', 'live', 'items', items);
end $$;

revoke all on function public.cms_att_payroll_preview(date) from public, anon;
revoke all on function public.cms_att_payroll_post(date, uuid[], jsonb) from public, anon;
revoke all on function public.cms_att_payroll_checks(date) from public, anon;
grant execute on function public.cms_att_payroll_preview(date) to authenticated;
grant execute on function public.cms_att_payroll_post(date, uuid[], jsonb) to authenticated;
grant execute on function public.cms_att_payroll_checks(date) to authenticated;

-- settings: the new keys
do $p$
declare d text;
begin
  d := pg_get_functiondef('public.cms_att_settings_save(jsonb)'::regprocedure);
  if position('''messages'') then' in d) = 0 then raise exception 'patch point missing in settings_save'; end if;
  execute replace(d, '''messages'') then', '''messages'',''pay_lateness_deduct'',''ot_check_tolerance_min'',''ot_unclaimed_min'') then');
  -- going Live records the date, so absent days are only counted from then
  d := pg_get_functiondef('public.cms_att_mode_set(text,boolean)'::regprocedure);
  if position('update public.cms_att_settings set value = to_jsonb(p_mode)' in d) = 0 then raise exception 'patch point missing in mode_set'; end if;
  execute replace(d, 'update public.cms_att_settings set value = to_jsonb(p_mode)',
    'if p_mode = ''live'' and old <> ''live'' then update public.cms_att_settings set value = to_jsonb(private.cms_att_today()), updated_at = now(), updated_by = auth.uid() where key = ''live_since''; end if;
  update public.cms_att_settings set value = to_jsonb(p_mode)');
end $p$;

-- lateness only counts on working days (not off days, rest days or public holidays) — fix found while testing A3
do $p$
declare d text;
begin
  d := pg_get_functiondef('private.cms_att_day(uuid,date)'::regprocedure);
  if position('if first_in is not null and first_in > start_ts + make_interval(mins => grace) then' in d) = 0 then raise exception 'patch point missing in cms_att_day'; end if;
  execute replace(d, 'if first_in is not null and first_in > start_ts + make_interval(mins => grace) then',
                     'if first_in is not null and workday and hol is null and first_in > start_ts + make_interval(mins => grace) then');
end $p$;

create or replace function private.cms_att_month_late(p uuid, m date) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  with pl as (select private.cms_att_plan(p) j), g as (select coalesce((private.cms_att_set('grace_minutes'))::int, 0) gm),
  days as (select r.work_date d, min(r.at) fi from public.cms_att_records r where r.person_id = p and not r.voided and r.kind = 'in'
             and r.work_date between date_trunc('month', m)::date and least((date_trunc('month', m) + interval '1 month - 1 day')::date, private.cms_att_today()) group by r.work_date),
  late as (select d, ceil(extract(epoch from (fi - ((d + (pl.j->>'work_start')::time) at time zone 'Asia/Kuala_Lumpur'))) / 60)::int mins
           from days, pl, g where pl.j->>'work_start' is not null
             and extract(isodow from d)::int in (select jsonb_array_elements_text(pl.j->'work_days')::int)
             and not exists (select 1 from public.eppd_holidays h where h.holiday_date = d and h.is_active and coalesce(h.scope, 'Johor') in ('Johor', 'National', 'All', 'national', 'all'))
             and fi > ((d + (pl.j->>'work_start')::time) at time zone 'Asia/Kuala_Lumpur') + make_interval(mins => g.gm))
  select jsonb_build_object('count', count(*), 'minutes', coalesce(sum(mins), 0)) from late
$$;
