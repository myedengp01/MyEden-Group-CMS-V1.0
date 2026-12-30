-- MyEden Group CMS V1.0 · PRI-012 E1 · "Today at work" on the dashboard and attendance reports (CLC 30 Dec 2026)
--  * who: Attendance view (HR, admins, directors, …) = everyone in their companies; a centre PIC = the staff of their centre(s)
--  * cms_att_today_summary(date): today's (or a day's) status of everyone: in, late, not in yet, absent, no clock-out, AL, MC, UPL, other leave,
--    leave pending, out on duty, no fixed hours. Leave shows for everyone even in a test run; clock-in statuses follow the main switch
--  * cms_att_report(from, to, people, site, company): per person and day — sessions, lunch, out on duty with tagged places, the centre clocked in at,
--    GPS distance, late (in), early (out), late (out), away, leave, requests — and the month totals
--  * cms_att_my_report(from, to): the person's own report (view-only with a DRAFT watermark unless they have "Download my attendance report")

insert into public.cms_modules (code, label, grp, kind, parent, acts, phase, sort_order, description, locked, act_labels)
values ('attendance.report_download', 'Download my attendance report', 'Time & Leave', 'special', 'attendance', 'V', 6, 1032,
        'Download or print one''s own attendance report from My Attendance (without it, the report is view-only with a DRAFT watermark)', false, '{}'::jsonb)
on conflict (code) do nothing;

-- the centres a person is PIC of
create or replace function private.cms_att_pic_sites(p uuid) returns uuid[] language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(array_agg(s.id), '{}') from public.cms_att_sites s where s.pic_person_id = p and s.is_active
$$;

-- may the signed-in person see this person's attendance? (Attendance view on the company, or PIC of the person's centre)
create or replace function private.cms_att_can_see(p uuid) returns boolean language plpgsql stable security definer set search_path = public, pg_temp as $$
declare em public.employee_master; me uuid := private.cms_me();
begin
  select * into em from public.employee_master where id = p;
  if em.id is null then return false; end if;
  if public.cms_can('attendance', 'V', private.cms_canon(em.company_code)) then return true; end if;
  return me is not null and (private.cms_att_plan(p)->>'site_id')::uuid = any (private.cms_att_pic_sites(me));
end $$;

-- the leave kind for the colour codes
create or replace function private.cms_att_leave_kind(t text) returns text language sql immutable as $$
  select case when t is null then null when upper(t) = 'AL' then 'AL' when upper(t) in ('SL', 'MC', 'HPL') then 'MC' when upper(t) in ('UPL', 'UL') then 'UPL' else 'OL' end
$$;

-- ---------------------------------------------------------------- dashboard: a day at work
create or replace function public.cms_att_today_summary(p_date date default null)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare d date := coalesce(p_date, private.cms_att_today()); me uuid := private.cms_me(); all_v boolean := public.cms_can('attendance', 'V');
  pic uuid[] := private.cms_att_pic_sites(private.cms_me()); mode text := private.cms_att_mode(); r record; dy jsonb; pl jsonb; res jsonb := '[]'::jsonb; act boolean;
  noout jsonb := '[]'::jsonb; cat text; lk text;
begin
  if not all_v and cardinality(pic) = 0 then raise exception 'You need attendance permission or to be a centre PIC.'; end if;
  for r in select em.id, em.employee_name, em.employee_id, em.company_code from public.employee_master em
            where em.employment_status = 'active' order by em.employee_name loop
    if not (public.cms_can('attendance', 'V', private.cms_canon(r.company_code))) then
      pl := private.cms_att_plan(r.id, d);
      if not ((pl->>'site_id')::uuid = any (pic)) then continue; end if;
    else pl := private.cms_att_plan(r.id, d); end if;
    act := mode = 'live' and coalesce((pl->>'required')::boolean, false) and not exists (select 1 from public.cms_att_access a where a.person_id = r.id and a.blocked)
           or mode = 'test' and exists (select 1 from public.cms_att_access a where a.person_id = r.id and a.tester);
    dy := private.cms_att_day(r.id, d);
    lk := private.cms_att_leave_kind(coalesce(dy->>'leave', dy->>'half_type'));
    cat := case
      when dy->>'leave' is not null then 'leave_' || lower(lk)
      when dy->>'holiday' is not null then 'holiday'
      when not act then (case when dy->>'half_type' is not null then 'leave_' || lower(lk) when dy->>'pending_leave' is not null then 'leave_pending' end)
      when dy->>'status' = 'duty' then 'duty'
      when dy->>'status' in ('in', 'lunch', 'out') and coalesce((dy->>'late_min')::int, 0) > 0 then 'late'
      when dy->>'status' in ('in', 'lunch', 'out') and coalesce((dy->>'no_fixed')::boolean, false) then 'no_fixed'
      when dy->>'status' in ('in', 'lunch', 'out') then 'in'
      when dy->>'status' = 'no_out' then 'no_out'
      when dy->>'status' = 'not_yet' then 'not_yet'
      when dy->>'status' = 'absent' then 'absent'
      when dy->>'status' = 'leave_pending' then 'leave_pending'
      else null end;
    if cat is not null then
      res := res || jsonb_build_object('person_id', r.id, 'name', r.employee_name, 'employee_id', r.employee_id, 'site', pl->>'site', 'cat', cat,
        'late_min', dy->'late_min', 'first_in', dy->'first_in', 'last_out', dy->'last_out', 'leave', coalesce(dy->>'leave', dy->>'half_type'), 'half', dy->>'half',
        'pending', dy->>'pending_leave', 'duty', (dy->'duty')->-1, 'tested', act and mode = 'test');
    end if;
    -- no clock-out on the days before (this week)
    if act then
      noout := noout || coalesce((select jsonb_agg(jsonb_build_object('person_id', r.id, 'name', r.employee_name, 'date', x.work_date))
        from (select distinct r2.work_date from public.cms_att_records r2 where r2.person_id = r.id and not r2.voided and r2.work_date between d - 6 and d - 1) x
        where private.cms_att_day(r.id, x.work_date)->>'status' = 'no_out'), '[]'::jsonb);
    end if;
  end loop;
  return jsonb_build_object('date', d, 'mode', mode, 'scope', case when all_v then 'all' else 'pic' end, 'people', res, 'no_out_before', noout);
end $$;

-- ---------------------------------------------------------------- the report
create or replace function private.cms_att_report_person(p uuid, p_from date, p_to date) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare em public.employee_master; pl jsonb := private.cms_att_plan(p, p_to); d date; dy jsonb; days jsonb := '[]'::jsonb; e_ts timestamptz; lo_min int; lk text;
  lunch jsonb; duty jsonb; other text; dist jsonb; k text; t jsonb := jsonb_build_object('worked', 0, 'late_n', 0, 'late', 0, 'early_n', 0, 'early', 0, 'late_out_n', 0, 'late_out', 0,
    'away', 0, 'ni', 0, 'no', 0, 'AL', 0, 'MC', 0, 'UPL', 0, 'OL', 0, 'OT', 0, 'OT_min', 0, 'days', 0, 'excused', 0, 'pending', 0);
  out_grace int := coalesce((private.cms_att_set('out_grace_min'))::int, 0); very int := coalesce((private.cms_att_set('late_very_min'))::int, 30);
begin
  select * into em from public.employee_master where id = p;
  d := greatest(p_from, coalesce(em.start_date, p_from));
  while d <= least(p_to, private.cms_att_today()) loop
    dy := private.cms_att_day(p, d);
    e_ts := (dy->>'end_ts')::timestamptz;
    lo_min := case when dy->>'last_out' is not null and e_ts is not null and coalesce((dy->>'workday')::boolean, false) and dy->>'holiday' is null and dy->>'leave' is null
                    and (dy->>'last_out')::timestamptz > e_ts + make_interval(mins => out_grace) then ceil(extract(epoch from ((dy->>'last_out')::timestamptz - e_ts)) / 60)::int else 0 end;
    select coalesce(jsonb_agg(jsonb_build_object('kind', z->>'kind', 'at', z->'at') order by z->>'at'), '[]'::jsonb) into lunch from jsonb_array_elements(dy->'records') z where z->>'kind' in ('lunch_out', 'lunch_in');
    select string_agg(distinct z->>'site', ', ') into other from jsonb_array_elements(dy->'records') z
     where z->>'kind' in ('in', 'out') and z->>'site_id' is not null and z->>'site_id' is distinct from pl->>'site_id';
    select coalesce(jsonb_agg(jsonb_build_object('kind', z->>'kind', 'at', z->'at', 'm', z->'distance_m', 'site', z->>'site') order by z->>'at'), '[]'::jsonb) into dist
      from jsonb_array_elements(dy->'records') z where z->>'kind' in ('in', 'out');
    lk := private.cms_att_leave_kind(coalesce(dy->>'leave', dy->>'half_type'));
    k := case
      when dy->>'holiday' is not null and coalesce(dy->>'total_min', '') = '' then 'PH'
      when dy->>'leave' is not null then lk
      when dy->>'status' = 'absent' then 'NI'
      when dy->>'status' = 'no_out' then 'NO'
      when dy->>'status' = 'leave_pending' then 'LP'
      when coalesce((dy->>'no_fixed')::boolean, false) and dy->>'total_min' is not null then 'NF'
      when (not coalesce((dy->>'workday')::boolean, false) or dy->>'holiday' is not null) and dy->>'total_min' is not null then 'OT'
      when dy->>'status' in ('off', 'no_fixed', 'future') or (not coalesce((dy->>'workday')::boolean, false) and dy->>'total_min' is null) then 'OFF'
      when coalesce((dy->>'late_min')::int, 0) > very then 'LV'
      when coalesce((dy->>'late_min')::int, 0) > 0 then 'L'
      when coalesce((dy->>'early_min')::int, 0) > 0 or coalesce((dy->>'away_min')::int, 0) > 0 then 'E'
      when coalesce((dy->>'late_raw')::int, 0) > 0 or coalesce((dy->>'early_raw')::int, 0) > 0 then 'X'
      when dy->>'first_in' is not null then 'P'
      else 'OFF' end;
    days := days || jsonb_build_object('date', d, 'code', k, 'status', dy->>'status', 'plan_start', dy->>'work_start', 'plan_end', dy->>'work_end', 'hours_from', dy->>'hours_from',
      'schedule', dy->'schedule', 'sessions', dy->'sessions', 'worked', dy->'worked_min', 'total', dy->'total_min', 'break', dy->'break_min', 'break_from', dy->>'break_from',
      'late', dy->'late_min', 'late_raw', dy->'late_raw', 'early', dy->'early_min', 'early_raw', dy->'early_raw', 'late_out', lo_min, 'away', dy->'away_min',
      'leave', coalesce(dy->>'leave', dy->>'half_type'), 'leave_kind', lk, 'half', dy->>'half', 'pending', dy->>'pending_leave', 'holiday', dy->>'holiday',
      'workday', dy->'workday', 'no_fixed', dy->'no_fixed', 'lunch', lunch, 'duty', dy->'duty', 'other_centre', other, 'gps', dist, 'requests', dy->'requests',
      'flags', (select coalesce(jsonb_agg(distinct f), '[]'::jsonb) from jsonb_array_elements(dy->'records') z, jsonb_array_elements_text(z->'flags') f where f <> 'not_required'));
    t := t || jsonb_build_object('worked', (t->>'worked')::int + coalesce((dy->>'worked_min')::int, 0) * (case when k = 'OT' then 0 else 1 end),
      'OT_min', (t->>'OT_min')::int + case when k = 'OT' then coalesce((dy->>'worked_min')::int, 0) else 0 end, 'OT', (t->>'OT')::int + (k = 'OT')::int,
      'late_n', (t->>'late_n')::int + (coalesce((dy->>'late_min')::int, 0) > 0)::int, 'late', (t->>'late')::int + coalesce((dy->>'late_min')::int, 0),
      'early_n', (t->>'early_n')::int + (coalesce((dy->>'early_min')::int, 0) > 0)::int, 'early', (t->>'early')::int + coalesce((dy->>'early_min')::int, 0),
      'late_out_n', (t->>'late_out_n')::int + (lo_min > 0)::int, 'late_out', (t->>'late_out')::int + lo_min, 'away', (t->>'away')::int + coalesce((dy->>'away_min')::int, 0),
      'ni', (t->>'ni')::int + (k = 'NI')::int, 'no', (t->>'no')::int + (k = 'NO')::int, 'excused', (t->>'excused')::int + (k = 'X')::int,
      'days', (t->>'days')::int + (k in ('P', 'L', 'LV', 'E', 'X', 'NO', 'NF'))::int, 'pending', (t->>'pending')::int + (k = 'LP')::int);
    if lk is not null then t := t || jsonb_build_object(lk, (t->>lk)::numeric + case when dy->>'half' is not null then 0.5 else 1 end); end if;
    d := d + 1;
  end loop;
  return jsonb_build_object('person_id', p, 'name', em.employee_name, 'employee_id', em.employee_id, 'company', private.cms_canon(em.company_code), 'department', em.department,
    'position', em.approved_job_title, 'site', pl->>'site', 'site_id', pl->>'site_id', 'approver', private.cms_att_approver(p)->>'name',
    'hours', jsonb_build_object('start', pl->>'work_start', 'end', pl->>'work_end', 'days', pl->'work_days', 'break', pl->'break_min', 'from', pl->>'hours_from', 'no_fixed', pl->'no_fixed'),
    'days', days, 'totals', t);
end $$;

create or replace function public.cms_att_report(p_from date, p_to date, p_people uuid[] default null, p_site uuid default null, p_company text default null)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare res jsonb := '[]'::jsonb; r record; all_v boolean := public.cms_can('attendance', 'V'); pic uuid[] := private.cms_att_pic_sites(private.cms_me()); site uuid;
begin
  if not all_v and cardinality(pic) = 0 then raise exception 'You need attendance permission or to be a centre PIC.'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose the period.'; end if;
  if p_to - p_from > 92 then raise exception 'Choose up to three months.'; end if;
  for r in select em.id, em.company_code from public.employee_master em
            where (em.employment_status = 'active' or (em.employment_status = 'former' and em.actual_last_working_date >= p_from))
              and (p_people is null or em.id = any (p_people)) and (p_company is null or private.cms_canon(em.company_code) = p_company)
            order by em.employee_name loop
    site := (private.cms_att_plan(r.id, p_to)->>'site_id')::uuid;
    if p_site is not null and site is distinct from p_site then continue; end if;
    if not public.cms_can('attendance', 'V', private.cms_canon(r.company_code)) and not (site = any (pic)) then continue; end if;
    if p_people is null and not coalesce((private.cms_att_plan(r.id, p_to)->>'required')::boolean, false)
       and not exists (select 1 from public.cms_att_records x where x.person_id = r.id and x.work_date between p_from and p_to and not x.voided) then continue; end if;
    res := res || private.cms_att_report_person(r.id, p_from, p_to);
  end loop;
  return jsonb_build_object('from', p_from, 'to', p_to, 'mode', private.cms_att_mode(), 'scope', case when all_v then 'all' else 'pic' end,
    'sites', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name) order by s.sort_order), '[]'::jsonb) from public.cms_att_sites s
              where s.is_active and (all_v or s.id = any (pic))),
    'settings', jsonb_build_object('late_very_min', coalesce((private.cms_att_set('late_very_min'))::int, 30), 'grace', coalesce((private.cms_att_set('grace_minutes'))::int, 0)),
    'printed_by', private.cms_my_name(), 'people', res);
end $$;

create or replace function public.cms_att_my_report(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance');
begin
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 62 then raise exception 'Choose a period of up to two months.'; end if;
  return jsonb_build_object('from', p_from, 'to', p_to, 'can_download', public.cms_can('attendance.report_download', 'V'),
    'settings', jsonb_build_object('late_very_min', coalesce((private.cms_att_set('late_very_min'))::int, 30)), 'printed_by', private.cms_my_name(),
    'people', jsonb_build_array(private.cms_att_report_person(v, p_from, p_to)));
end $$;

revoke all on function private.cms_att_pic_sites(uuid) from public, anon, authenticated;
revoke all on function private.cms_att_can_see(uuid) from public, anon, authenticated;
revoke all on function private.cms_att_report_person(uuid, date, date) from public, anon, authenticated;
revoke all on function public.cms_att_today_summary(date) from public, anon;
revoke all on function public.cms_att_report(date, date, uuid[], uuid, text) from public, anon;
revoke all on function public.cms_att_my_report(date, date) from public, anon;
grant execute on function public.cms_att_today_summary(date) to authenticated;
grant execute on function public.cms_att_report(date, date, uuid[], uuid, text) to authenticated;
grant execute on function public.cms_att_my_report(date, date) to authenticated;

-- My Attendance knows whether the person is a centre PIC (applied as cms_attendance_e1_client_pic)
do $p$
declare d text;
begin
  d := pg_get_functiondef('private.cms_att_client(uuid)'::regprocedure);
  if position('''can_outings''' in d) = 0 then raise exception 'client patch point missing'; end if;
  execute replace(d, '''can_outings''', '''pic_sites'', to_jsonb(private.cms_att_pic_sites(v)), ''can_report'', public.cms_can(''attendance'', ''V'') or cardinality(private.cms_att_pic_sites(v)) > 0, ''can_outings''');
end $p$;
