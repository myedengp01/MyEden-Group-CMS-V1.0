-- PRI-012 · Dashboard attendance card: clock in/out on the dashboard, reminders, warnings, lateness report,
-- on-time streak and faces/messages per occasion (English + 中文) — v2026.12.24
-- CLC 2026-12-24: emoji faces; almost late 1–5 min, late 6–30, very late over 30; streak praise at 5 / 10 / 20 days and a perfect month.

insert into public.cms_att_settings (key, value) values
  ('late_almost_max', '5'::jsonb),
  ('late_very_min', '30'::jsonb),
  ('streak_milestones', '[5, 10, 20]'::jsonb),
  ('messages', '{}'::jsonb)
on conflict (key) do nothing;

-- consecutive working days on time, counting back from today (today only once clocked in); leave, holidays and off days are skipped
create or replace function private.cms_att_streak(p uuid) returns int language plpgsql stable security definer set search_path = public, pg_temp as $$
declare d date := private.cms_att_today(); n int := 0; dy jsonb; i int := 0;
begin
  while i < 120 loop
    dy := private.cms_att_day(p, d - i);
    i := i + 1;
    if dy->>'status' in ('off', 'holiday', 'leave', 'future', 'not_yet') then continue; end if;
    if dy->>'first_in' is null then
      if i = 1 then continue; end if;   -- today, not clocked in yet: do not break the streak
      exit;
    end if;
    if coalesce((dy->>'late_min')::int, 0) > 0 then exit; end if;
    n := n + 1;
  end loop;
  return n;
end $$;

-- a month's working days, on-time days, late and absent counts (up to today)
create or replace function private.cms_att_month_stats(p uuid, m date) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  with days as (select private.cms_att_day(p, d::date) j
                from generate_series(date_trunc('month', m)::date, least((date_trunc('month', m) + interval '1 month - 1 day')::date, private.cms_att_today()), interval '1 day') d)
  select jsonb_build_object('month', date_trunc('month', m)::date,
    'workdays', count(*) filter (where j->>'status' not in ('off', 'holiday', 'leave', 'future', 'not_yet')),
    'on_time', count(*) filter (where j->>'first_in' is not null and coalesce((j->>'late_min')::int, 0) = 0),
    'late', count(*) filter (where coalesce((j->>'late_min')::int, 0) > 0),
    'late_min', coalesce(sum((j->>'late_min')::int) filter (where coalesce((j->>'late_min')::int, 0) > 0), 0),
    'absent', count(*) filter (where j->>'status' = 'absent'))
  from days
$$;

create or replace function public.cms_att_dash(p_device text default null)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_me(); td date := private.cms_att_today(); dev public.cms_att_devices; n jsonb := private.cms_att_set('notice'); yd jsonb; i int; prev date;
begin
  if v is null or not private.cms_att_active(v) then return jsonb_build_object('active', false, 'mode', private.cms_att_mode()); end if;
  select * into dev from public.cms_att_devices where person_id = v and device_key = p_device;
  -- the last working day before today with a clock-in but no clock-out
  for i in 1..7 loop
    yd := private.cms_att_day(v, td - i);
    exit when yd->>'status' not in ('off', 'holiday', 'leave');
  end loop;
  prev := (date_trunc('month', td) - interval '1 month')::date;
  return jsonb_build_object('active', true, 'mode', private.cms_att_mode(), 'now', now(), 'today', td,
    'name', (select employee_name from public.employee_master where id = v),
    'consent_needed', not exists (select 1 from public.cms_att_consents c where c.person_id = v and c.version = n->>'version'),
    'device', case when dev.id is null then jsonb_build_object('status', case when exists (select 1 from public.cms_att_devices where person_id = v and status = 'active') then 'new' else 'first' end)
                   else jsonb_build_object('status', dev.status) end,
    'new_device_policy', private.cms_att_set('new_device'),
    'plan', private.cms_att_plan(v),
    'today_day', private.cms_att_day(v, td),
    'missed_out', case when yd->>'status' = 'no_out' then yd->>'date' end,
    'streak', private.cms_att_streak(v),
    'month', private.cms_att_month_stats(v, td),
    'prev_month', private.cms_att_month_stats(v, prev),
    'week', (select coalesce(jsonb_agg(jsonb_build_object('date', x->>'date', 'status', x->>'status', 'late_min', (x->>'late_min')::int, 'first_in', x->>'first_in') order by x->>'date'), '[]'::jsonb)
             from (select private.cms_att_day(v, td - g) x from generate_series(0, 6) g) w),
    'settings', jsonb_build_object('late_almost_max', private.cms_att_set('late_almost_max'), 'late_very_min', private.cms_att_set('late_very_min'),
       'streak_milestones', private.cms_att_set('streak_milestones'), 'messages', private.cms_att_set('messages'),
       'reminder_before_start_min', private.cms_att_set('reminder_before_start_min'), 'reminder_before_end_min', private.cms_att_set('reminder_before_end_min'),
       'late_warning_daily', private.cms_att_set('late_warning_daily'), 'duty_reasons', private.cms_att_set('duty_reasons')),
    'team', (select coalesce(jsonb_agg(jsonb_build_object('person_id', em.id, 'name', em.employee_name, 'day', private.cms_att_day(em.id, td)) order by em.employee_name), '[]'::jsonb)
             from public.employee_master em where em.employment_status = 'active' and em.id <> v and private.cms_att_active(em.id)
               and (private.cms_att_mode() = 'test' or (private.cms_att_plan(em.id)->>'required')::boolean) and private.cms_att_is_above(em.id, v)));
end $$;

revoke all on function public.cms_att_dash(text) from public, anon;
grant execute on function public.cms_att_dash(text) to authenticated;

-- settings: the new keys (messages = HR's own wording per occasion, {key: {en, zh}})
create or replace function public.cms_att_settings_save(p jsonb)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare k text;
begin
  perform private.cms_require('attendance', 'A');
  for k in select jsonb_object_keys(p) loop
    if k not in ('grace_minutes','new_device','accuracy_flag_m','accuracy_tolerance_m','directors_exempt','duty_reasons','duty_overdue_min','break_after_min',
                 'late_warning_daily','reminder_before_start_min','reminder_before_end_min','late_almost_max','late_very_min','streak_milestones','messages') then raise exception 'Unknown setting %.', k; end if;
    if k = 'duty_reasons' and (jsonb_typeof(p->k) <> 'array' or jsonb_array_length(p->k) = 0) then raise exception 'Give at least one reason for going out.'; end if;
    if k = 'streak_milestones' and jsonb_typeof(p->k) <> 'array' then raise exception 'Streak milestones must be a list of days.'; end if;
    if k = 'messages' and jsonb_typeof(p->k) <> 'object' then raise exception 'Messages must be a set of texts.'; end if;
    if k = 'late_very_min' and (p->>k)::int <= coalesce((p->>'late_almost_max')::int, (private.cms_att_set('late_almost_max'))::int, 5) then
      raise exception '"Very late" must be more minutes than "almost on time".'; end if;
    update public.cms_att_settings set value = p->k, updated_at = now(), updated_by = auth.uid() where key = k;
  end loop;
  perform private.cms_log('update', 'attendance_settings', null, null, 'Attendance settings saved', p);
end $$;
