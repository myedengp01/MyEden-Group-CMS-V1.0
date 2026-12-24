-- PRI-012 · Attendance main switch (Off / Test / Live) and per-person switch (tester, switched off) — v2026.12.24
-- Off: nobody clocks in. Test: only testers (records marked test). Live: everyone who clocks in, except people switched off.
-- The switch covers every attendance function: clocking, lunch/duty, corrections, warnings, the bell, the board and the team view.
-- Going Live clears the test records (CLC 2026-12-24: "clear"). Leave is not part of this switch.

alter table public.cms_att_records add column if not exists is_test boolean not null default false;
alter table public.cms_att_corrections add column if not exists is_test boolean not null default false;

create table if not exists public.cms_att_access (
  person_id uuid primary key references public.employee_master(id) on delete cascade,
  tester boolean not null default false,
  blocked boolean not null default false,
  updated_at timestamptz not null default now(),
  updated_by uuid
);
alter table public.cms_att_access enable row level security;

insert into public.cms_att_settings (key, value) values ('mode', '"test"'::jsonb) on conflict (key) do nothing;

create or replace function private.cms_att_mode() returns text language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(private.cms_att_set('mode') #>> '{}', 'test')
$$;

create or replace function private.cms_att_active(p uuid) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select p is not null and private.cms_self_on(p, 'attendance') and not coalesce(a.blocked, false)
     and case private.cms_att_mode() when 'live' then true when 'test' then coalesce(a.tester, false) else false end
  from (select 1) x left join public.cms_att_access a on a.person_id = p
$$;

create or replace function private.cms_att_require_active() returns uuid language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance'); m text := private.cms_att_mode();
begin
  if not private.cms_att_active(v) then
    raise exception '%', case m when 'off' then 'Attendance is switched off at the moment.'
      when 'test' then 'Attendance is in a test run; you are not one of the testers yet.'
      else 'Attendance has been switched off for you. Ask HR.' end;
  end if;
  return v;
end $$;

-- records and corrections made during a test run are marked test
create or replace function private.cms_att_mark_test() returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  new.is_test := new.is_test or private.cms_att_mode() = 'test';
  return new;
end $$;
drop trigger if exists cms_att_records_test on public.cms_att_records;
create trigger cms_att_records_test before insert on public.cms_att_records for each row execute function private.cms_att_mark_test();
drop trigger if exists cms_att_corrections_test on public.cms_att_corrections;
create trigger cms_att_corrections_test before insert on public.cms_att_corrections for each row execute function private.cms_att_mark_test();

-- staff actions need the person to be active (patch the existing functions' first line)
do $p$
declare f text; d text;
begin
  foreach f in array array['public.cms_att_consent(text,text)', 'public.cms_att_clock(text,double precision,double precision,numeric,text,text,text)',
    'public.cms_att_event(text,double precision,double precision,numeric,text,text)', 'public.cms_att_correction_request(date,text,time,text,uuid)'] loop
    d := pg_get_functiondef(f::regprocedure);
    if position('private.cms_self_require(''attendance'')' in d) = 0 then raise exception 'patch point missing in %', f; end if;
    execute replace(d, 'private.cms_self_require(''attendance'')', 'private.cms_att_require_active()');
  end loop;
  d := pg_get_functiondef('public.cms_att_records_list(date,date,uuid,uuid)'::regprocedure);
  if position('''voided_reason'', r.voided_reason)' in d) = 0 then raise exception 'patch point missing in records_list'; end if;
  execute replace(d, '''voided_reason'', r.voided_reason)', '''voided_reason'', r.voided_reason, ''is_test'', r.is_test)');
end $p$;

create or replace function public.cms_att_me(p_device text default null, p_month date default null)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance'); n jsonb := private.cms_att_set('notice'); m date := date_trunc('month', coalesce(p_month, private.cms_att_today()))::date;
  dev public.cms_att_devices; md text := private.cms_att_mode();
begin
  if not private.cms_att_active(v) then
    return jsonb_build_object('inactive', true, 'mode', md, 'blocked', coalesce((select blocked from public.cms_att_access where person_id = v), false));
  end if;
  select * into dev from public.cms_att_devices where person_id = v and device_key = p_device;
  return jsonb_build_object(
    'mode', md,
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
             from public.employee_master em where em.employment_status = 'active' and em.id <> v and private.cms_att_active(em.id)
               and (md = 'test' or (private.cms_att_plan(em.id)->>'required')::boolean) and private.cms_att_is_above(em.id, v)));
end $$;

-- board: Live = everyone who clocks in (not switched off); Test = the testers; Off = nobody
create or replace function public.cms_att_board(p_date date default null, p_site uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare d date := coalesce(p_date, private.cms_att_today()); md text := private.cms_att_mode();
begin
  perform private.cms_require('attendance', 'V');
  return jsonb_build_object('date', d, 'today', private.cms_att_today(), 'now', now(), 'mode', md,
    'can_edit', public.cms_can('attendance', 'E'), 'can_approve', public.cms_can('attendance', 'A'),
    'sites', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'code', s.code, 'name', s.name, 'pin_set', s.pin_set) order by s.sort_order), '[]'::jsonb) from public.cms_att_sites s where s.is_active),
    'people', (select coalesce(jsonb_agg(x order by x->>'site', x->>'name'), '[]'::jsonb) from (
       select jsonb_build_object('person_id', em.id, 'name', em.employee_name, 'employee_id', em.employee_id, 'department', em.department,
         'company', private.cms_canon(em.company_code), 'position', em.approved_job_title, 'site', pl->>'site', 'site_id', pl->>'site_id', 'self_on', private.cms_self_on(em.id, 'attendance'),
         'tester', coalesce(a.tester, false), 'required', (pl->>'required')::boolean,
         'day', private.cms_att_day(em.id, d), 'month_late', private.cms_att_month_late(em.id, d)) x
       from public.employee_master em cross join lateral (select private.cms_att_plan(em.id) pl) p left join public.cms_att_access a on a.person_id = em.id
       where em.employment_status = 'active' and not coalesce(a.blocked, false)
         and case md when 'live' then (pl->>'required')::boolean when 'test' then coalesce(a.tester, false) and private.cms_self_on(em.id, 'attendance') else false end
         and (p_site is null or pl->>'site_id' = p_site::text)
         and public.cms_can('attendance', 'V', private.cms_canon(em.company_code))) q),
    'pending', jsonb_build_object(
       'devices', (select count(*) from public.cms_att_devices dv join public.employee_master em on em.id = dv.person_id where dv.status = 'pending' and public.cms_can('attendance', 'V', private.cms_canon(em.company_code))),
       'corrections', (select count(*) from public.cms_att_corrections c join public.employee_master em on em.id = c.person_id where c.status = 'pending' and public.cms_can('attendance', 'V', private.cms_canon(em.company_code)))));
end $$;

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
    'to_approve', case when mine or me is not null then (select count(*) from public.cms_att_corrections c where c.status = 'pending' and c.person_id <> me and private.cms_att_is_above(c.person_id, me)) else 0 end,
    'hr_corrections', case when hr then (select count(*) from public.cms_att_corrections c join public.employee_master em on em.id = c.person_id
                         where c.status = 'pending' and public.cms_can('attendance', 'A', private.cms_canon(em.company_code))) else 0 end,
    'hr_devices', case when hr then (select count(*) from public.cms_att_devices d join public.employee_master em on em.id = d.person_id
                     where d.status = 'pending' and public.cms_can('attendance', 'E', private.cms_canon(em.company_code))) else 0 end);
end $$;

create or replace function public.cms_att_setup()
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  perform private.cms_require('attendance', 'V');
  return jsonb_build_object('can_edit', public.cms_can('attendance', 'E'), 'mode', private.cms_att_mode(),
    'test_records', (select count(*) from public.cms_att_records where is_test),
    'test_corrections', (select count(*) from public.cms_att_corrections where is_test),
    'sites', (select coalesce(jsonb_agg(to_jsonb(s) - 'updated_by' || jsonb_build_object('work_start', to_char(s.work_start, 'HH24:MI'), 'work_end', to_char(s.work_end, 'HH24:MI'),
                'staff', (select count(*) from public.employee_master em where em.employment_status = 'active' and private.cms_att_plan(em.id)->>'site_id' = s.id::text)) order by s.sort_order), '[]'::jsonb)
              from public.cms_att_sites s),
    'settings', (select jsonb_object_agg(key, value) from public.cms_att_settings),
    'people', (select coalesce(jsonb_agg(jsonb_build_object('person_id', em.id, 'name', em.employee_name, 'employee_id', em.employee_id, 'department', em.department,
                'company', private.cms_canon(em.company_code), 'position', em.approved_job_title, 'employment_type', em.employment_type,
                'plan', private.cms_att_plan(em.id), 'override', (select to_jsonb(ap) - 'updated_by' from public.cms_att_people ap where ap.person_id = em.id),
                'director', private.cms_att_is_director(em.id), 'self_on', private.cms_self_on(em.id, 'attendance'), 'leave_on', private.cms_self_on(em.id, 'leave'),
                'tester', coalesce(a.tester, false), 'blocked', coalesce(a.blocked, false), 'active', private.cms_att_active(em.id),
                'linked', exists (select 1 from public.cms_user_links l where l.employee_master_id = em.id),
                'consent', (select max(accepted_at) from public.cms_att_consents c where c.person_id = em.id),
                'phones', (select count(*) from public.cms_att_devices dv where dv.person_id = em.id and dv.status = 'active')) order by em.department nulls last, em.employee_name), '[]'::jsonb)
               from public.employee_master em left join public.cms_att_access a on a.person_id = em.id
               where em.employment_status = 'active' and public.cms_can('attendance', 'V', private.cms_canon(em.company_code))));
end $$;

-- main switch; going Live can clear the test records
create or replace function public.cms_att_mode_set(p_mode text, p_clear_test boolean default true)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare old text := private.cms_att_mode(); nr int := 0; nc int := 0;
begin
  perform private.cms_require('attendance', 'A');
  if p_mode not in ('off','test','live') then raise exception 'Choose Off, Test or Live.'; end if;
  if p_mode = 'live' and p_clear_test then
    update public.cms_att_corrections set replaces_record_id = null where replaces_record_id in (select id from public.cms_att_records where is_test);
    update public.cms_att_records set correction_id = null where correction_id in (select id from public.cms_att_corrections where is_test) and not is_test;
    delete from public.cms_att_records where is_test; get diagnostics nr = row_count;
    delete from public.cms_att_corrections where is_test; get diagnostics nc = row_count;
  end if;
  update public.cms_att_settings set value = to_jsonb(p_mode), updated_at = now(), updated_by = auth.uid() where key = 'mode';
  perform private.cms_log('update', 'attendance_settings', 'mode', null, format('Attendance switched from %s to %s%s', old, p_mode,
    case when nr + nc > 0 then format(' (cleared %s test records, %s test corrections)', nr, nc) else '' end),
    jsonb_build_object('from', old, 'to', p_mode, 'cleared_records', nr, 'cleared_corrections', nc));
  return jsonb_build_object('mode', p_mode, 'cleared_records', nr, 'cleared_corrections', nc);
end $$;

-- per person: tester (can use attendance in a test run) and switched off (left out even when Live)
create or replace function public.cms_att_access_set(p_people uuid[], p_tester boolean default null, p_blocked boolean default null)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare pid uuid; n int := 0; n_on int := 0; em public.employee_master;
begin
  perform private.cms_require('attendance', 'A');
  if p_tester is null and p_blocked is null then raise exception 'Nothing to change.'; end if;
  foreach pid in array coalesce(p_people, '{}') loop
    select * into em from public.employee_master where id = pid;
    if em.id is null then continue; end if;
    perform private.cms_require('attendance', 'A', private.cms_canon(em.company_code));
    insert into public.cms_att_access (person_id, tester, blocked, updated_at, updated_by)
    values (pid, coalesce(p_tester, false), coalesce(p_blocked, false), now(), auth.uid())
    on conflict (person_id) do update set tester = coalesce(p_tester, cms_att_access.tester), blocked = coalesce(p_blocked, cms_att_access.blocked), updated_at = now(), updated_by = auth.uid();
    -- a tester, or someone switched back on, also gets the My Attendance page
    if (p_tester or p_blocked is false) and not private.cms_self_on(pid, 'attendance') then
      insert into public.cms_self_access (person_id, part, enabled, changed_by, changed_at) values (pid, 'attendance', true, auth.uid(), now())
      on conflict (person_id, part) do update set enabled = true, changed_by = auth.uid(), changed_at = now();
      n_on := n_on + 1;
    end if;
    n := n + 1;
  end loop;
  perform private.cms_log('update', 'attendance_access', null, null,
    format('Attendance access changed for %s people%s%s', n, case when p_tester is not null then format(', tester %s', p_tester) else '' end,
      case when p_blocked is not null then format(', switched off %s', p_blocked) else '' end), jsonb_build_object('people', p_people, 'tester', p_tester, 'blocked', p_blocked));
  return jsonb_build_object('changed', n, 'switched_on', n_on);
end $$;

revoke all on function public.cms_att_mode_set(text, boolean) from public, anon;
revoke all on function public.cms_att_access_set(uuid[], boolean, boolean) from public, anon;
grant execute on function public.cms_att_mode_set(text, boolean) to authenticated;
grant execute on function public.cms_att_access_set(uuid[], boolean, boolean) to authenticated;

-- start in Test with the super admin as the tester (CLC 2026-12-24)
insert into public.cms_att_access (person_id, tester)
select distinct l.employee_master_id, true from public.cms_user_roles ur join public.cms_user_links l on l.user_id = ur.user_id
where ur.role_code = 'super_admin' and ur.is_active and ur.revoked_at is null
on conflict (person_id) do update set tester = true;
insert into public.cms_self_access (person_id, part, enabled, changed_at)
select person_id, 'attendance', true, now() from public.cms_att_access where tester
on conflict (person_id, part) do update set enabled = true, changed_at = now();
