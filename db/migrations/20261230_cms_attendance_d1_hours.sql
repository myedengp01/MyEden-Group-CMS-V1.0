-- MyEden Group CMS V1.0 · PRI-012 D1 · clock in / out by each person's contract hours (CLC 30 Dec 2026)
--  * working days in the contract (payroll employment): Mon–Fri by default, from the offer letter at hire, editable by HR
--  * hours and days per person and day: temporary schedule (from / until) › admin exception › contract (payroll) › employee record › centre
--  * "No fixed hours" per person: clocks in / out, hours counted; no lateness, early, absence or reminders
--  * several clock-ins / outs a day: worked = the sum of the sessions; the break is deducted once unless the person was off the clock for at least
--    the break; non-working days use the "break on non-working days" setting (contract break / 15 / 30 / 45 / none); HR can change one day's break
--  * a clock-out before the end asks: leaving for the day (early_out) or coming back later (step_out) — both with a reason, both to the HOD / PIC;
--    time away inside working hours beyond the break counts unless the step-out was approved
--  * lateness only on the first clock-in of the day

-- ---------------------------------------------------------------- tables
alter table public.eppd_employments add column if not exists work_days int[] not null default '{1,2,3,4,5}';
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'eppd_employments_work_days_check') then
    alter table public.eppd_employments add constraint eppd_employments_work_days_check check (cardinality(work_days) between 1 and 7 and work_days <@ '{1,2,3,4,5,6,7}'::int[]);
  end if;
end $$;

alter table public.cms_att_people add column if not exists no_fixed_hours boolean not null default false;

create table if not exists public.cms_att_schedules (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references public.employee_master(id) on delete cascade,
  date_from date not null,
  date_to date not null,
  work_start time,
  work_end time,
  work_days int[] check (work_days is null or (cardinality(work_days) between 1 and 7 and work_days <@ '{1,2,3,4,5,6,7}'::int[])),
  break_min int check (break_min is null or break_min between 0 and 180),
  reason text not null,
  created_by uuid, created_by_name text, created_at timestamptz not null default now(),
  removed_by uuid, removed_by_name text, removed_at timestamptz, remove_reason text,
  check (date_to >= date_from),
  check ((work_start is null) = (work_end is null)),
  check (work_start is not null or work_days is not null or break_min is not null)
);
create index if not exists cms_att_schedules_person on public.cms_att_schedules (person_id, date_from) where removed_at is null;

create table if not exists public.cms_att_day_breaks (
  person_id uuid not null references public.employee_master(id) on delete cascade,
  work_date date not null,
  break_min int not null check (break_min between 0 and 180),
  reason text not null,
  set_by uuid, set_by_name text, set_at timestamptz not null default now(),
  primary key (person_id, work_date)
);

alter table public.cms_att_schedules enable row level security;
alter table public.cms_att_day_breaks enable row level security;

alter table public.cms_att_requests drop constraint if exists cms_att_requests_kind_check;
alter table public.cms_att_requests add constraint cms_att_requests_kind_check check (kind in ('late_in', 'early_out', 'late_out', 'absent', 'step_out'));

insert into public.cms_att_settings (key, value) values ('offday_break', '"contract"'::jsonb) on conflict (key) do nothing;

-- ---------------------------------------------------------------- the contract (payroll employment in force that day, else the latest)
create or replace function private.cms_att_contract(p uuid, d date) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object('employment_id', m.id, 'work_from', to_char(m.work_from, 'HH24:MI'), 'work_to', to_char(m.work_to, 'HH24:MI'),
           'work_days', to_jsonb(m.work_days), 'break_min', case when m.meal_hours is not null then round(m.meal_hours * 60)::int end, 'job_status', m.job_status)
    from public.eppd_employees ee join public.eppd_employments m on m.employee_id = ee.id
   where ee.employee_master_id = p
   order by (m.join_date <= d and (m.resigned_date is null or m.resigned_date >= d)) desc, m.join_date desc nulls last, m.id desc
   limit 1
$$;

-- ---------------------------------------------------------------- the plan for a person on a day
create or replace function private.cms_att_plan(p uuid, d date) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  with em as (select * from public.employee_master where id = p),
  ap as (select * from public.cms_att_people where person_id = p),
  sc as (select * from public.cms_att_schedules s where s.person_id = p and s.removed_at is null and d between s.date_from and s.date_to order by s.created_at desc limit 1),
  ct as (select private.cms_att_contract(p, d) c),
  st as (select s.* from public.cms_att_sites s where s.is_active and s.id = coalesce((select site_id from ap),
           (select s2.id from public.cms_att_sites s2, em where s2.is_active and em.department = any (s2.unit_codes) order by s2.sort_order limit 1))),
  h as (select
          coalesce((select work_start from sc), (select work_start from ap), (select (c->>'work_from')::time from ct), (select working_from from em), (select work_start from st)) ws,
          coalesce((select work_end from sc), (select work_end from ap), (select (c->>'work_to')::time from ct), (select working_to from em), (select work_end from st)) we,
          coalesce((select work_days from sc), (select work_days from ap),
                   (select array(select jsonb_array_elements_text(c->'work_days')::int) from ct where jsonb_typeof(c->'work_days') = 'array'), '{1,2,3,4,5}'::int[]) wd,
          coalesce((select break_min from sc), (select break_min from ap), (select (c->>'break_min')::int from ct), (select break_min from st), 60) bk,
          coalesce((select no_fixed_hours from ap), false) nf)
  select jsonb_build_object(
    'required', coalesce((select required from ap), not (coalesce((private.cms_att_set('directors_exempt'))::boolean, true) and private.cms_att_is_director(p))),
    'site_id', (select id from st), 'site', (select name from st), 'site_code', (select code from st),
    'lat', (select lat from st), 'lng', (select lng from st), 'radius_m', (select radius_m from st), 'pin_set', (select pin_set from st),
    'outside_policy', (select outside_policy from st), 'address', (select address from st),
    'work_start', (select to_char(ws, 'HH24:MI') from h), 'work_end', (select to_char(we, 'HH24:MI') from h),
    'work_days', (select to_jsonb(wd) from h), 'break_min', (select bk from h), 'no_fixed', (select nf from h),
    'hours_from', case when (select nf from h) then 'no fixed hours'
                       when (select work_start from sc) is not null then 'temporary'
                       when (select work_start from ap) is not null then 'admin'
                       when (select c->>'work_from' from ct) is not null and (select c->>'work_to' from ct) is not null then 'contract'
                       when (select working_from from em) is not null then 'employee record'
                       else 'centre' end,
    'days_from', case when (select work_days from sc) is not null then 'temporary' when (select work_days from ap) is not null then 'admin'
                      when (select c from ct) is not null then 'contract' else 'default' end,
    'schedule', (select jsonb_build_object('id', id, 'from', date_from, 'to', date_to, 'reason', reason) from sc),
    'contract', (select c from ct),
    'centre_hours', (select jsonb_build_object('work_start', to_char(work_start, 'HH24:MI'), 'work_end', to_char(work_end, 'HH24:MI')) from st))
$$;
create or replace function private.cms_att_plan(p uuid) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select private.cms_att_plan(p, private.cms_att_today())
$$;

-- ---------------------------------------------------------------- expect: the day's plan and No fixed hours
do $p$
declare d text;
begin
  d := pg_get_functiondef('private.cms_att_expect(uuid,date)'::regprocedure);
  if position('private.cms_att_plan(p);' in d) = 0 or position('''counts'', workday and hol is null and full_leave is null);' in d) = 0
     or position('if pl->>''work_start'' is not null and pl->>''work_end'' is not null then' in d) = 0 then raise exception 'expect patch points missing'; end if;
  d := replace(d, 'private.cms_att_plan(p);', 'private.cms_att_plan(p, d);');
  d := replace(d, 'if pl->>''work_start'' is not null and pl->>''work_end'' is not null then',
                  'if pl->>''work_start'' is not null and pl->>''work_end'' is not null and not coalesce((pl->>''no_fixed'')::boolean, false) then');
  d := replace(d, '''counts'', workday and hol is null and full_leave is null);',
                  '''counts'', workday and hol is null and full_leave is null and not coalesce((pl->>''no_fixed'')::boolean, false), ''no_fixed'', coalesce((pl->>''no_fixed'')::boolean, false));');
  execute d;
end $p$;

-- ---------------------------------------------------------------- the day: sessions, break, away time
create or replace function private.cms_att_day(p uuid, d date) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare pl jsonb := private.cms_att_plan(p, d); x jsonb := private.cms_att_expect(p, d); recs jsonb; first_in timestamptz; last_out timestamptz; last_rec record; st text;
  late int := 0; late_raw int := 0; early int := 0; early_raw int := 0; worked int; total int := 0; brk int; brk_from text; deduct int := 0; db public.cms_att_day_breaks;
  brk_after int := coalesce((private.cms_att_set('break_after_min'))::int, 300); lunch_min int := 0; lunch_open boolean := false;
  duty jsonb := '[]'::jsonb; duty_open boolean := false; duty_overdue boolean := false; tags jsonb := '[]'::jsonb;
  overdue int := coalesce((private.cms_att_set('duty_overdue_min'))::int, 120); back_grace int := coalesce((private.cms_att_set('duty_back_grace_min'))::int, 15);
  r record; lo timestamptz; dout record; e_ts timestamptz; s_ts timestamptz; reqs jsonb; at_site text;
  sess jsonb := '[]'::jsonb; cur_in timestamptz; prev_out timestamptz; gap int; max_gap int := 0; gap_in int := 0; away_raw int := 0; away int := 0; n_sess int := 0;
  offday boolean := not coalesce((x->>'workday')::boolean, false) or x->>'holiday' is not null; ob jsonb := private.cms_att_set('offday_break');
begin
  select coalesce(jsonb_agg(jsonb_build_object('id', r2.id, 'kind', r2.kind, 'at', r2.at, 'flags', r2.flags, 'reason', r2.reason, 'source', r2.source,
           'distance_m', round(r2.distance_m), 'accuracy_m', round(r2.accuracy_m), 'inside', r2.inside, 'site', s2.name, 'site_id', r2.site_id,
           'lat', r2.lat, 'lng', r2.lng, 'photo', r2.photo_path, 'expected_back', r2.expected_back, 'request_id', r2.request_id) order by r2.at), '[]'::jsonb),
         min(r2.at) filter (where r2.kind = 'in'), max(r2.at) filter (where r2.kind = 'out')
    into recs, first_in, last_out from public.cms_att_records r2 left join public.cms_att_sites s2 on s2.id = r2.site_id
   where r2.person_id = p and r2.work_date = d and not r2.voided;
  select x2.id, x2.kind, x2.at into last_rec from public.cms_att_records x2 where x2.person_id = p and x2.work_date = d and not x2.voided and x2.kind in ('in','out') order by x2.at desc limit 1;
  -- sessions: each clock-in with the next clock-out
  s_ts := (x->>'start_ts')::timestamptz; e_ts := (x->>'end_ts')::timestamptz;
  if x->>'half' = 'half' then e_ts := (x->>'mid_ts')::timestamptz; end if;
  for r in select y.kind, y.at from public.cms_att_records y where y.person_id = p and y.work_date = d and not y.voided and y.kind in ('in','out') order by y.at loop
    if r.kind = 'in' and cur_in is null then
      if prev_out is not null then
        gap := ceil(extract(epoch from (r.at - prev_out)) / 60)::int; max_gap := greatest(max_gap, gap);
        if s_ts is not null and e_ts is not null and least(r.at, e_ts) > greatest(prev_out, s_ts) then
          gap_in := gap_in + ceil(extract(epoch from (least(r.at, e_ts) - greatest(prev_out, s_ts))) / 60)::int;
        end if;
      end if;
      cur_in := r.at;
    elsif r.kind = 'out' and cur_in is not null then
      n_sess := n_sess + 1; total := total + ceil(extract(epoch from (r.at - cur_in)) / 60)::int;
      sess := sess || jsonb_build_object('in', cur_in, 'out', r.at, 'minutes', ceil(extract(epoch from (r.at - cur_in)) / 60)::int);
      prev_out := r.at; cur_in := null;
    end if;
  end loop;
  if cur_in is not null then sess := sess || jsonb_build_object('in', cur_in, 'out', null, 'minutes', null); end if;
  -- the break: one day changed by HR › non-working day setting › the plan (contract / admin / temporary)
  select * into db from public.cms_att_day_breaks b where b.person_id = p and b.work_date = d;
  if db.person_id is not null then brk := db.break_min; brk_from := 'changed';
  elsif offday and coalesce(ob #>> '{}', 'contract') <> 'contract' then brk := (ob #>> '{}')::int; brk_from := 'non-working day';
  else brk := coalesce((pl->>'break_min')::int, 60); brk_from := case when offday then 'non-working day' else 'plan' end; end if;
  if n_sess > 0 then
    deduct := case when brk <= 0 then 0 when max_gap >= brk then 0 when total >= brk_after then brk else 0 end;
    worked := greatest(total - deduct, 0);
  end if;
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
  late_raw := private.cms_att_late_calc(p, d, first_in, true);
  late := private.cms_att_late_calc(p, d, first_in, false);
  if last_rec.kind = 'out' and (x->>'counts')::boolean and e_ts is not null and last_out < e_ts then
    early_raw := ceil(extract(epoch from (e_ts - last_out)) / 60)::int;
    early := case when exists (select 1 from public.cms_att_requests q where q.person_id = p and q.work_date = d and q.status = 'approved'
                                and (q.kind = 'early_out' or (q.kind = 'step_out' and q.record_id = last_rec.id))) then 0 else early_raw end;
  end if;
  -- time away inside working hours (between sessions), beyond the break
  if (x->>'counts')::boolean and gap_in > 0 then
    away_raw := greatest(gap_in - greatest(brk, 0), 0);
    away := case when exists (select 1 from public.cms_att_requests q where q.person_id = p and q.work_date = d and q.kind = 'step_out' and q.status = 'approved') then 0 else away_raw end;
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
    when coalesce((x->>'no_fixed')::boolean, false) then 'no_fixed'
    when not (x->>'workday')::boolean then 'off'
    when d > private.cms_att_today() then 'future'
    when d = private.cms_att_today() and x->>'start_ts' is not null and now() < (x->>'start_ts')::timestamptz then 'not_yet'
    when x->>'pending' is not null then 'leave_pending'
    else 'absent' end;
  return jsonb_build_object('date', d, 'status', st, 'late_min', late, 'late_raw', late_raw, 'late_excused', late_raw > 0 and late = 0,
    'early_min', early, 'early_raw', early_raw, 'first_in', first_in, 'last_out', last_out,
    'worked_min', worked, 'total_min', case when n_sess > 0 then total end, 'break_min', deduct, 'break_plan', brk, 'break_from', brk_from,
    'break_reason', db.reason, 'sessions', sess, 'away_min', away, 'away_raw', away_raw,
    'lunch_min', lunch_min, 'duty', duty, 'duty_open', duty_open, 'duty_overdue', duty_overdue,
    'leave', x->>'leave', 'half', x->>'half', 'half_type', x->>'half_type', 'hours_off', x->'hours_off', 'pending_leave', x->>'pending',
    'holiday', x->>'holiday', 'workday', (x->>'workday')::boolean, 'no_fixed', coalesce((x->>'no_fixed')::boolean, false), 'records', recs, 'requests', reqs, 'at_site', at_site,
    'absent_days', case when st = 'absent' then case when x->>'half' is not null then 0.5 else 1 end end,
    'flagged', duty_overdue or exists (select 1 from jsonb_array_elements(recs) z where jsonb_array_length(z->'flags') > 0
                 and not (z->'flags' ? 'not_required' and jsonb_array_length(z->'flags') = 1)),
    'work_start', to_char(((x->>'start_ts')::timestamptz) at time zone 'Asia/Kuala_Lumpur', 'HH24:MI'),
    'work_end', to_char(((x->>'end_ts')::timestamptz) at time zone 'Asia/Kuala_Lumpur', 'HH24:MI'),
    'start_ts', x->'start_ts', 'end_ts', x->'end_ts', 'hours_from', pl->>'hours_from', 'schedule', pl->'schedule');
end $$;

-- ---------------------------------------------------------------- clock: first clock-in only for lateness; leaving or coming back
do $p$
declare d text;
begin
  d := pg_get_functiondef('public.cms_att_clock(text,double precision,double precision,numeric,text,text,text,text,timestamp with time zone)'::regprocedure);
  if position('if p_kind = ''in'' and at_ts > st_ts + make_interval(mins => grace) then' in d) = 0 then raise exception 'clock patch 1 missing'; end if;
  if position('mins := ceil(extract(epoch from (en_ts - at_ts)) / 60)::int; req_kind := ''early_out''; need := array_append(need, format(''you are leaving %s early'', private.cms_att_hm(mins)));' in d) = 0 then raise exception 'clock patch 2 missing'; end if;
  if position('p_client_at timestamp with time zone DEFAULT NULL::timestamp with time zone)' in d) = 0 then raise exception 'clock patch 3 missing'; end if;
  d := replace(d, 'if p_kind = ''in'' and at_ts > st_ts + make_interval(mins => grace) then',
    'if p_kind = ''in'' and at_ts > st_ts + make_interval(mins => grace) and not exists (select 1 from public.cms_att_records r0 where r0.person_id = v and r0.work_date = wd and r0.kind = ''in'' and not r0.voided) then');
  d := replace(d, 'mins := ceil(extract(epoch from (en_ts - at_ts)) / 60)::int; req_kind := ''early_out''; need := array_append(need, format(''you are leaving %s early'', private.cms_att_hm(mins)));',
    'mins := ceil(extract(epoch from (en_ts - at_ts)) / 60)::int;
          if p_back is null then
            raise exception ''You are clocking out % before the end (%). Are you leaving for the day or coming back later? Say why (it goes to % for approval) (choose).'',
              private.cms_att_hm(mins), to_char(private.cms_att_local(en_ts), ''HH24:MI''), coalesce(private.cms_att_approver(v)->>''name'', ''HR'');
          end if;
          req_kind := case when p_back then ''step_out'' else ''early_out'' end;
          need := array_append(need, case when p_back then format(''you are stepping out %s before the end'', private.cms_att_hm(mins)) else format(''you are leaving %s early'', private.cms_att_hm(mins)) end);');
  d := replace(d, 'p_client_at timestamp with time zone DEFAULT NULL::timestamp with time zone)', 'p_client_at timestamp with time zone DEFAULT NULL::timestamp with time zone, p_back boolean DEFAULT NULL::boolean)');
  drop function public.cms_att_clock(text, double precision, double precision, numeric, text, text, text, text, timestamptz);
  execute d;
end $p$;
revoke all on function public.cms_att_clock(text, double precision, double precision, numeric, text, text, text, text, timestamptz, boolean) from public, anon;
grant execute on function public.cms_att_clock(text, double precision, double precision, numeric, text, text, text, text, timestamptz, boolean) to authenticated;

-- ---------------------------------------------------------------- payroll: sessions for overtime, time away in the unpaid hours
do $p$
declare d text;
begin
  d := pg_get_functiondef('private.cms_att_pay_person(uuid,date)'::regprocedure);
  if position('worked := ceil(extract(epoch from (lo - fi)) / 60)::int;' in d) = 0 then raise exception 'pay patch 1 missing'; end if;
  if position('if (te.work_date + te.from_time) < private.cms_att_local(fi) - make_interval(mins => tol)' in d) = 0 then raise exception 'pay patch 2 missing'; end if;
  if position('coalesce((dy->>''late_min'')::int, 0) + coalesce((dy->>''early_min'')::int, 0)' in d) = 0 then raise exception 'pay patch 3 missing'; end if;
  d := replace(d, 'worked := ceil(extract(epoch from (lo - fi)) / 60)::int;', 'worked := coalesce((dy->>''worked_min'')::int, 0);');
  d := replace(d, 'if (te.work_date + te.from_time) < private.cms_att_local(fi) - make_interval(mins => tol)
         or (te.work_date + te.to_time + case when te.to_time <= te.from_time then interval ''1 day'' else interval ''0'' end) > private.cms_att_local(lo) + make_interval(mins => tol) then',
    'if not exists (select 1 from jsonb_array_elements(dy->''sessions'') ss where ss->>''out'' is not null
                       and (te.work_date + te.from_time) >= private.cms_att_local((ss->>''in'')::timestamptz) - make_interval(mins => tol)
                       and (te.work_date + te.to_time + case when te.to_time <= te.from_time then interval ''1 day'' else interval ''0'' end) <= private.cms_att_local((ss->>''out'')::timestamptz) + make_interval(mins => tol)) then');
  d := replace(d, 'coalesce((dy->>''late_min'')::int, 0) + coalesce((dy->>''early_min'')::int, 0)', 'coalesce((dy->>''late_min'')::int, 0) + coalesce((dy->>''early_min'')::int, 0) + coalesce((dy->>''away_min'')::int, 0)');
  if position('jsonb_array_elements(dy->''sessions'') ss' in d) = 0 then raise exception 'pay patch 2 did not apply'; end if;
  d := replace(d, 'dy->>''early_min'', dy->>''work_end'', to_char(private.cms_att_local(lo), ''HH24:MI'')) end)',
                  'dy->>''early_min'', dy->>''work_end'', to_char(private.cms_att_local(lo), ''HH24:MI'')) end, case when (dy->>''away_min'')::int > 0 then format(''Away %s min during working hours'', dy->>''away_min'') end)');
  if position('Away %s min during working hours' in d) = 0 then raise exception 'pay patch 4 did not apply'; end if;
  execute d;
end $p$;

-- ---------------------------------------------------------------- HR: temporary schedules, one day's break, No fixed hours, the setup list
create or replace function public.cms_att_schedule_save(p_people uuid[], p jsonb)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare pid uuid; em public.employee_master; f date := nullif(p->>'from', '')::date; t date := nullif(p->>'to', '')::date; ws time := nullif(p->>'work_start', '')::time;
  we time := nullif(p->>'work_end', '')::time; wd int[]; bk int := nullif(p->>'break_min', '')::int; why text := nullif(btrim(coalesce(p->>'reason', '')), ''); n int := 0; clash text;
begin
  if f is null or t is null then raise exception 'Give the from and until dates.'; end if;
  if t < f then raise exception '"Until" is before "From".'; end if;
  if t > f + 366 then raise exception 'A temporary schedule can be up to a year. For a lasting change, change the contract hours or the person''s own hours.'; end if;
  if (ws is null) <> (we is null) then raise exception 'Give both the start and the end time.'; end if;
  if ws is not null and we <= ws then raise exception 'The end time must be after the start time.'; end if;
  if jsonb_typeof(p->'work_days') = 'array' and jsonb_array_length(p->'work_days') > 0 then
    select array_agg(distinct x::int order by x::int) into wd from jsonb_array_elements_text(p->'work_days') x where x ~ '^[1-7]$';
  end if;
  if ws is null and wd is null and bk is null then raise exception 'Set the hours, the working days or the break.'; end if;
  if bk is not null and (bk < 0 or bk > 180) then raise exception 'The break must be 0 to 180 minutes.'; end if;
  if why is null or length(why) < 3 then raise exception 'Give the reason.'; end if;
  foreach pid in array coalesce(p_people, '{}') loop
    select * into em from public.employee_master where id = pid;
    if em.id is null then continue; end if;
    perform private.cms_require('attendance', 'E', private.cms_canon(em.company_code));
    select to_char(s.date_from, 'DD Mon') || '–' || to_char(s.date_to, 'DD Mon YYYY') into clash from public.cms_att_schedules s
     where s.person_id = pid and s.removed_at is null and s.date_from <= t and s.date_to >= f limit 1;
    if clash is not null then raise exception '% already has a temporary schedule on some of these days (%). End or remove it first.', em.employee_name, clash; end if;
    insert into public.cms_att_schedules (person_id, date_from, date_to, work_start, work_end, work_days, break_min, reason, created_by, created_by_name)
    values (pid, f, t, ws, we, wd, bk, why, auth.uid(), private.cms_my_name());
    perform private.cms_log('create', 'attendance_schedule', pid::text, private.cms_canon(em.company_code),
      format('Temporary hours for %s: %s–%s %s', em.employee_name, to_char(f, 'DD Mon'), to_char(t, 'DD Mon YYYY'), coalesce(to_char(ws, 'HH24:MI') || '–' || to_char(we, 'HH24:MI'), '')), p);
    n := n + 1;
  end loop;
  return jsonb_build_object('saved', n);
end $$;

create or replace function public.cms_att_schedule_end(p_id uuid, p_until date, p_reason text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare s public.cms_att_schedules; em public.employee_master; why text := nullif(btrim(coalesce(p_reason, '')), ''); td date := private.cms_att_today();
begin
  select * into s from public.cms_att_schedules where id = p_id and removed_at is null for update;
  if s.id is null then raise exception 'Not found.'; end if;
  select * into em from public.employee_master where id = s.person_id;
  perform private.cms_require('attendance', 'E', private.cms_canon(em.company_code));
  if why is null or length(why) < 3 then raise exception 'Give the reason.'; end if;
  if p_until is null or p_until < s.date_from then
    update public.cms_att_schedules set removed_at = now(), removed_by = auth.uid(), removed_by_name = private.cms_my_name(), remove_reason = why where id = s.id;
  else
    if p_until >= s.date_to then raise exception 'To end it early, choose a day before %.', to_char(s.date_to, 'DD Mon YYYY'); end if;
    update public.cms_att_schedules set date_to = p_until, remove_reason = why || ' (ended early, was until ' || to_char(s.date_to, 'DD Mon YYYY') || ')' where id = s.id;
  end if;
  perform private.cms_log('update', 'attendance_schedule', s.person_id::text, private.cms_canon(em.company_code),
    format('Temporary hours for %s %s', em.employee_name, case when p_until is null or p_until < s.date_from then 'removed' else 'ended on ' || to_char(p_until, 'DD Mon YYYY') end),
    jsonb_build_object('reason', why, 'until', p_until));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.cms_att_day_break_set(p_person uuid, p_date date, p_break int, p_reason text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare em public.employee_master; why text := nullif(btrim(coalesce(p_reason, '')), '');
begin
  select * into em from public.employee_master where id = p_person;
  if em.id is null then raise exception 'Person not found.'; end if;
  perform private.cms_require('attendance', 'A', private.cms_canon(em.company_code));
  if p_break is null then
    delete from public.cms_att_day_breaks where person_id = p_person and work_date = p_date;
  else
    if p_break not in (0, 15, 30, 45, 60, 90) then raise exception 'Choose none, 15, 30, 45, 60 or 90 minutes.'; end if;
    if why is null or length(why) < 3 then raise exception 'Give the reason.'; end if;
    insert into public.cms_att_day_breaks (person_id, work_date, break_min, reason, set_by, set_by_name) values (p_person, p_date, p_break, why, auth.uid(), private.cms_my_name())
    on conflict (person_id, work_date) do update set break_min = excluded.break_min, reason = excluded.reason, set_by = excluded.set_by, set_by_name = excluded.set_by_name, set_at = now();
  end if;
  perform private.cms_log('update', 'attendance_break', p_person::text, private.cms_canon(em.company_code),
    format('Break for %s on %s: %s', em.employee_name, to_char(p_date, 'DD Mon YYYY'), coalesce(p_break || ' min', 'back to the usual')), jsonb_build_object('break', p_break, 'reason', why));
  return private.cms_att_day(p_person, p_date);
end $$;

revoke all on function public.cms_att_schedule_save(uuid[], jsonb) from public, anon;
revoke all on function public.cms_att_schedule_end(uuid, date, text) from public, anon;
revoke all on function public.cms_att_day_break_set(uuid, date, int, text) from public, anon;
grant execute on function public.cms_att_schedule_save(uuid[], jsonb) to authenticated;
grant execute on function public.cms_att_schedule_end(uuid, date, text) to authenticated;
grant execute on function public.cms_att_day_break_set(uuid, date, int, text) to authenticated;

do $p$
declare d text;
begin
  -- No fixed hours on the person
  d := pg_get_functiondef('public.cms_att_person_save(uuid,jsonb)'::regprocedure);
  if position('if p ? ''duty_photo'' then' in d) = 0 then raise exception 'person_save patch missing'; end if;
  execute replace(d, 'if p ? ''duty_photo'' then',
    'if p ? ''no_fixed_hours'' then update public.cms_att_people set no_fixed_hours = coalesce((p->>''no_fixed_hours'')::boolean, false) where person_id = p_person; end if;
  if p ? ''duty_photo'' then');
  -- the setup list: temporary schedules (current and coming)
  d := pg_get_functiondef('public.cms_att_setup()'::regprocedure);
  if position('''phones'', (select count(*) from public.cms_att_devices dv' in d) = 0 then raise exception 'setup patch missing'; end if;
  execute replace(d, '''phones'', (select count(*) from public.cms_att_devices dv',
    '''schedules'', (select coalesce(jsonb_agg(jsonb_build_object(''id'', s.id, ''from'', s.date_from, ''to'', s.date_to, ''work_start'', to_char(s.work_start, ''HH24:MI''), ''work_end'', to_char(s.work_end, ''HH24:MI''),
                   ''work_days'', s.work_days, ''break_min'', s.break_min, ''reason'', s.reason, ''by'', s.created_by_name, ''at'', s.created_at) order by s.date_from), ''[]''::jsonb)
                   from public.cms_att_schedules s where s.person_id = em.id and s.removed_at is null and s.date_to >= private.cms_att_today()),
                ''phones'', (select count(*) from public.cms_att_devices dv');
  -- settings: the break on non-working days
  d := pg_get_functiondef('public.cms_att_settings_save(jsonb)'::regprocedure);
  if position('''alarm_snooze_max'') then' in d) = 0 then raise exception 'settings patch missing'; end if;
  execute replace(d, '''alarm_snooze_max'') then', '''alarm_snooze_max'',''offday_break'') then');
  -- the contract's working days: Profile › Working hours
  d := pg_get_functiondef('public.cms_working_hours_save(uuid,jsonb)'::regprocedure);
  if position('where id = m.id;' in d) = 0 then raise exception 'working_hours patch missing'; end if;
  d := replace(d, 'where id = m.id;', 'where id = m.id;
  if jsonb_typeof(p->''work_days_list'') = ''array'' then
    if jsonb_array_length(p->''work_days_list'') = 0 then raise exception ''Tick at least one working day.''; end if;
    update public.eppd_employments set work_days = (select array_agg(distinct x::int order by x::int) from jsonb_array_elements_text(p->''work_days_list'') x where x ~ ''^[1-7]$'')
     where id = m.id;
  end if;');
  execute d;
  -- the offer letter's working days at hire
  d := pg_get_functiondef('public.cms_hire_loec_apply(uuid,jsonb)'::regprocedure);
  if position('work_days_per_week = coalesce(nullif(p->>''work_days'', '''')::numeric, work_days_per_week),' in d) = 0 then raise exception 'loec patch missing'; end if;
  execute replace(d, 'work_days_per_week = coalesce(nullif(p->>''work_days'', '''')::numeric, work_days_per_week),',
    'work_days_per_week = coalesce(nullif(p->>''work_days'', '''')::numeric, work_days_per_week),
      work_days = case when jsonb_typeof(p->''work_days_list'') = ''array'' and jsonb_array_length(p->''work_days_list'') > 0
                       then (select array_agg(distinct x::int order by x::int) from jsonb_array_elements_text(p->''work_days_list'') x where x ~ ''^[1-7]$'') else work_days end,');
end $p$;

-- the working-hours list shows the days too
do $p$
declare d text;
begin
  d := pg_get_functiondef('public.cms_working_hours_list'::regproc);
  if position('''work_days'', m.work_days_per_week,' in d) = 0 then raise exception 'wh list patch missing'; end if;
  execute replace(d, '''work_days'', m.work_days_per_week,', '''work_days'', m.work_days_per_week, ''work_days_list'', m.work_days, ''work_from'', to_char(m.work_from, ''HH24:MI''), ''work_to'', to_char(m.work_to, ''HH24:MI''),');
end $p$;

-- HR: one person's days (sessions, total, break) for the Records tab (applied as cms_attendance_d1_person_days)
create or replace function public.cms_att_person_days(p_person uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare em public.employee_master; d date; res jsonb := '[]'::jsonb; dy jsonb;
begin
  select * into em from public.employee_master where id = p_person;
  if em.id is null then raise exception 'Person not found.'; end if;
  perform private.cms_require('attendance', 'V', private.cms_canon(em.company_code));
  if p_to < p_from or p_to - p_from > 62 then raise exception 'Choose up to two months.'; end if;
  d := p_from;
  while d <= least(p_to, private.cms_att_today()) loop
    dy := private.cms_att_day(p_person, d);
    if jsonb_array_length(dy->'records') > 0 or dy->>'status' in ('absent', 'no_out', 'leave', 'leave_pending') then
      res := res || (dy - 'records' - 'duty');
    end if;
    d := d + 1;
  end loop;
  return jsonb_build_object('days', res, 'plan', private.cms_att_plan(p_person), 'can_break', public.cms_can('attendance', 'A', private.cms_canon(em.company_code)));
end $$;
revoke all on function public.cms_att_person_days(uuid, date, date) from public, anon;
grant execute on function public.cms_att_person_days(uuid, date, date) to authenticated;
