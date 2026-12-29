-- MyEden Group CMS V1.0 · PRI-012 C1 · alarm clock and clock in / out reminders on the phone (CLC 29 Dec 2026)
--  * each person can set up to 5 own alarms (off until they add one): time, days (default: their working days), label, vibrate, snooze 5 min × 3;
--    skipped on leave and public holidays
--  * the system reminder: 5 min before the start if not clocked in yet, 5 min before the end if not clocked out yet (the existing settings);
--    each person can switch their reminders off
--  * sent as phone notifications (web push) by the att-push edge function, every minute from pg_cron; Snooze / Dismiss from the notification
--    with a one-time token per alarm

create table if not exists public.cms_att_push_subs (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references public.employee_master(id) on delete cascade,
  user_id uuid,
  endpoint text not null unique,
  p256dh text not null,
  auth text not null,
  device_key text,
  label text,
  created_at timestamptz not null default now(),
  last_ok timestamptz,
  failures int not null default 0,
  disabled boolean not null default false
);
create index if not exists cms_att_push_subs_person on public.cms_att_push_subs (person_id) where not disabled;

create table if not exists public.cms_att_alarms (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references public.employee_master(id) on delete cascade,
  label text check (length(label) <= 60),
  at_time time not null,
  days int[],                       -- null = the person's working days
  vibrate boolean not null default true,
  snooze_min int not null default 5 check (snooze_min between 1 and 30),
  snooze_max int not null default 3 check (snooze_max between 0 and 10),
  enabled boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists cms_att_alarms_person on public.cms_att_alarms (person_id);

create table if not exists public.cms_att_alarm_prefs (
  person_id uuid primary key references public.employee_master(id) on delete cascade,
  reminders boolean not null default true,
  updated_at timestamptz not null default now()
);

create table if not exists public.cms_att_alarm_fires (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references public.employee_master(id) on delete cascade,
  alarm_id uuid references public.cms_att_alarms(id) on delete cascade,
  kind text not null check (kind in ('alarm', 'remind_in', 'remind_out')),
  fire_date date not null,
  due_at timestamptz not null,
  snoozes int not null default 0,
  state text not null default 'due' check (state in ('due', 'snoozed', 'sent', 'done', 'dismissed', 'expired')),
  token uuid not null default gen_random_uuid(),
  sent_at timestamptz,
  created_at timestamptz not null default now()
);
create unique index if not exists cms_att_alarm_fires_one on public.cms_att_alarm_fires (person_id, kind, fire_date, coalesce(alarm_id, '00000000-0000-0000-0000-000000000000'::uuid));
create index if not exists cms_att_alarm_fires_due on public.cms_att_alarm_fires (due_at) where state in ('due', 'snoozed');

-- the push (VAPID) key pair: made by the att-push function the first time; only the service role can read it
create table if not exists public.cms_push_keys (
  id int primary key check (id = 1),
  public_key text not null,
  private_key text not null,
  created_at timestamptz not null default now()
);

alter table public.cms_att_push_subs enable row level security;
alter table public.cms_att_alarms enable row level security;
alter table public.cms_att_alarm_prefs enable row level security;
alter table public.cms_att_alarm_fires enable row level security;
alter table public.cms_push_keys enable row level security;

insert into public.cms_att_settings (key, value) values ('push_reminders', 'true'::jsonb), ('alarm_snooze_min', '5'::jsonb), ('alarm_snooze_max', '3'::jsonb)
on conflict (key) do nothing;

-- ---------------------------------------------------------------- the person's own page
create or replace function public.cms_att_alarms_me()
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance'); pl jsonb := private.cms_att_plan(v);
begin
  return jsonb_build_object(
    'person_id', v, 'max', 5,
    'alarms', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'label', a.label, 'time', to_char(a.at_time, 'HH24:MI'), 'days', a.days, 'vibrate', a.vibrate,
                 'snooze_min', a.snooze_min, 'snooze_max', a.snooze_max, 'enabled', a.enabled) order by a.at_time), '[]'::jsonb) from public.cms_att_alarms a where a.person_id = v),
    'reminders', coalesce((select reminders from public.cms_att_alarm_prefs where person_id = v), true),
    'reminders_on', coalesce((private.cms_att_set('push_reminders'))::boolean, true),
    'before_start', coalesce((private.cms_att_set('reminder_before_start_min'))::int, 5),
    'before_end', coalesce((private.cms_att_set('reminder_before_end_min'))::int, 5),
    'snooze_min', coalesce((private.cms_att_set('alarm_snooze_min'))::int, 5),
    'snooze_max', coalesce((private.cms_att_set('alarm_snooze_max'))::int, 3),
    'work_days', pl->'work_days', 'work_start', pl->>'work_start', 'work_end', pl->>'work_end', 'clocks_in', coalesce((pl->>'required')::boolean, false) and private.cms_att_active(v),
    'phones', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'label', s.label, 'device_key', s.device_key, 'created_at', s.created_at, 'last_ok', s.last_ok, 'endpoint_end', right(s.endpoint, 12)) order by s.created_at), '[]'::jsonb)
               from public.cms_att_push_subs s where s.person_id = v and not s.disabled));
end $$;

create or replace function public.cms_att_alarm_save(p_id uuid, p jsonb)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance'); rid uuid; t time; d int[];
begin
  begin t := (p->>'time')::time; exception when others then raise exception 'Give the time.'; end;
  if t is null then raise exception 'Give the time.'; end if;
  if p ? 'days' and jsonb_typeof(p->'days') = 'array' then
    select array_agg(distinct x::int order by x::int) into d from jsonb_array_elements_text(p->'days') x where x ~ '^[1-7]$';
    if d is null then raise exception 'Tick at least one day, or choose "My working days".'; end if;
  end if;
  if p_id is null then
    if (select count(*) from public.cms_att_alarms where person_id = v) >= 5 then raise exception 'You can have up to 5 alarms. Delete one first.'; end if;
    insert into public.cms_att_alarms (person_id, label, at_time, days, vibrate, snooze_min, snooze_max, enabled)
    values (v, nullif(left(btrim(coalesce(p->>'label', '')), 60), ''), t, d, coalesce((p->>'vibrate')::boolean, true),
            least(30, greatest(1, coalesce((p->>'snooze_min')::int, 5))), least(10, greatest(0, coalesce((p->>'snooze_max')::int, 3))), coalesce((p->>'enabled')::boolean, true))
    returning id into rid;
  else
    update public.cms_att_alarms set label = nullif(left(btrim(coalesce(p->>'label', '')), 60), ''), at_time = t, days = d, vibrate = coalesce((p->>'vibrate')::boolean, true),
      snooze_min = least(30, greatest(1, coalesce((p->>'snooze_min')::int, 5))), snooze_max = least(10, greatest(0, coalesce((p->>'snooze_max')::int, 3))),
      enabled = coalesce((p->>'enabled')::boolean, enabled), updated_at = now()
     where id = p_id and person_id = v returning id into rid;
    if rid is null then raise exception 'Alarm not found.'; end if;
    -- a changed time starts again today
    delete from public.cms_att_alarm_fires where alarm_id = rid and fire_date = private.cms_att_today() and state in ('due', 'snoozed');
  end if;
  return jsonb_build_object('id', rid);
end $$;

create or replace function public.cms_att_alarm_delete(p_id uuid)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance');
begin
  delete from public.cms_att_alarms where id = p_id and person_id = v;
end $$;

create or replace function public.cms_att_alarm_prefs_save(p_reminders boolean)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance');
begin
  insert into public.cms_att_alarm_prefs (person_id, reminders) values (v, coalesce(p_reminders, true))
  on conflict (person_id) do update set reminders = excluded.reminders, updated_at = now();
end $$;

create or replace function public.cms_att_push_save(p_endpoint text, p_p256dh text, p_auth text, p_device text, p_label text)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance');
begin
  if coalesce(p_endpoint, '') !~ '^https://' or coalesce(p_p256dh, '') = '' or coalesce(p_auth, '') = '' then raise exception 'This browser did not give a notification address.'; end if;
  insert into public.cms_att_push_subs (person_id, user_id, endpoint, p256dh, auth, device_key, label)
  values (v, auth.uid(), p_endpoint, p_p256dh, p_auth, left(p_device, 100), left(p_label, 120))
  on conflict (endpoint) do update set person_id = v, user_id = auth.uid(), p256dh = excluded.p256dh, auth = excluded.auth, device_key = excluded.device_key,
    label = excluded.label, disabled = false, failures = 0;
end $$;

create or replace function public.cms_att_push_remove(p_id uuid, p_endpoint text)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance');
begin
  delete from public.cms_att_push_subs where person_id = v and (id = p_id or endpoint = p_endpoint);
end $$;

-- Snooze / Dismiss from the CMS while it is open (the person's own alarms only)
create or replace function public.cms_att_alarm_act_me(p_fire uuid, p_action text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance'); f public.cms_att_alarm_fires;
begin
  select * into f from public.cms_att_alarm_fires where id = p_fire and person_id = v;
  if f.id is null then raise exception 'Alarm not found.'; end if;
  return private.cms_att_alarm_act(f, p_action);
end $$;

-- ---------------------------------------------------------------- service side (att-push edge function)
create or replace function private.cms_att_alarm_act(f public.cms_att_alarm_fires, p_action text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare smin int; smax int;
begin
  if f.state in ('done', 'dismissed', 'expired') then return jsonb_build_object('state', f.state); end if;
  if f.alarm_id is not null then select snooze_min, snooze_max into smin, smax from public.cms_att_alarms where id = f.alarm_id; end if;
  smin := coalesce(smin, (private.cms_att_set('alarm_snooze_min'))::int, 5); smax := coalesce(smax, (private.cms_att_set('alarm_snooze_max'))::int, 3);
  if p_action = 'snooze' and f.snoozes < smax then
    update public.cms_att_alarm_fires set state = 'snoozed', due_at = now() + make_interval(mins => smin), snoozes = snoozes + 1, token = gen_random_uuid() where id = f.id;
    return jsonb_build_object('state', 'snoozed', 'minutes', smin, 'left', smax - f.snoozes - 1);
  end if;
  update public.cms_att_alarm_fires set state = case when p_action = 'done' then 'done' else 'dismissed' end where id = f.id;
  return jsonb_build_object('state', case when p_action = 'done' then 'done' else 'dismissed' end, 'no_more_snooze', p_action = 'snooze');
end $$;

create or replace function public.cms_att_alarm_act_token(p_fire uuid, p_token uuid, p_action text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare f public.cms_att_alarm_fires;
begin
  select * into f from public.cms_att_alarm_fires where id = p_fire and token = p_token;
  if f.id is null then return jsonb_build_object('error', 'not found'); end if;
  return private.cms_att_alarm_act(f, p_action);
end $$;

-- every minute: make today's alarms and reminders, and hand back the ones due now (marked sent)
create or replace function public.cms_att_push_due()
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare td date := private.cms_att_today(); nw timestamptz := now(); a record; p uuid; x jsonb; dy jsonb; due timestamptz; dow int := extract(isodow from private.cms_att_today());
  bs int := coalesce((private.cms_att_set('reminder_before_start_min'))::int, 5); be int := coalesce((private.cms_att_set('reminder_before_end_min'))::int, 5);
  rem_on boolean := coalesce((private.cms_att_set('push_reminders'))::boolean, true); f record; res jsonb := '[]'::jsonb; title text; body text; site text; smax int; vib boolean;
begin
  -- 1. own alarms due in the last 10 minutes (an alarm set for earlier today does not ring late)
  for a in select al.* from public.cms_att_alarms al where al.enabled
             and exists (select 1 from public.cms_att_push_subs s where s.person_id = al.person_id and not s.disabled)
             and ((td + al.at_time) at time zone 'Asia/Kuala_Lumpur') between nw - interval '10 minutes' and nw
             and not exists (select 1 from public.cms_att_alarm_fires ff where ff.alarm_id = al.id and ff.fire_date = td) loop
    x := private.cms_att_expect(a.person_id, td);
    if x->>'holiday' is not null or x->>'leave' is not null then continue; end if;
    if a.days is null then
      if not coalesce((x->>'workday')::boolean, false) then continue; end if;
    elsif not (dow = any (a.days)) then continue;
    end if;
    insert into public.cms_att_alarm_fires (person_id, alarm_id, kind, fire_date, due_at) values (a.person_id, a.id, 'alarm', td, (td + a.at_time) at time zone 'Asia/Kuala_Lumpur')
    on conflict do nothing;
  end loop;
  -- 2. the system reminders: only for people who clock in, on their working days, if not clocked in / out yet
  if rem_on then
    for p in select distinct s.person_id from public.cms_att_push_subs s where not s.disabled
               and coalesce((select reminders from public.cms_att_alarm_prefs ap where ap.person_id = s.person_id), true) loop
      if not private.cms_att_active(p) or not coalesce((private.cms_att_plan(p)->>'required')::boolean, false) then continue; end if;
      x := private.cms_att_expect(p, td);
      if not coalesce((x->>'workday')::boolean, false) or x->>'holiday' is not null or x->>'leave' is not null then continue; end if;
      if x->>'start_ts' is not null then
        due := (x->>'start_ts')::timestamptz - make_interval(mins => bs);
        if nw between due and due + interval '10 minutes' and not exists (select 1 from public.cms_att_alarm_fires ff where ff.person_id = p and ff.kind = 'remind_in' and ff.fire_date = td) then
          dy := private.cms_att_day(p, td);
          if dy->>'first_in' is null then insert into public.cms_att_alarm_fires (person_id, kind, fire_date, due_at) values (p, 'remind_in', td, due) on conflict do nothing; end if;
        end if;
      end if;
      if x->>'end_ts' is not null then
        due := (x->>'end_ts')::timestamptz - make_interval(mins => be);
        if nw between due and due + interval '10 minutes' and not exists (select 1 from public.cms_att_alarm_fires ff where ff.person_id = p and ff.kind = 'remind_out' and ff.fire_date = td) then
          dy := private.cms_att_day(p, td);
          if dy->>'status' in ('in', 'lunch', 'duty') then insert into public.cms_att_alarm_fires (person_id, kind, fire_date, due_at) values (p, 'remind_out', td, due) on conflict do nothing; end if;
        end if;
      end if;
    end loop;
  end if;
  -- 3. too old: not sent any more
  update public.cms_att_alarm_fires set state = 'expired' where state in ('due', 'snoozed') and due_at < nw - interval '15 minutes';
  -- 4. the ones due now
  for f in select ff.*, al.label, al.at_time, al.vibrate, al.snooze_max from public.cms_att_alarm_fires ff left join public.cms_att_alarms al on al.id = ff.alarm_id
             where ff.state in ('due', 'snoozed') and ff.due_at <= nw order by ff.due_at loop
    if f.kind <> 'alarm' then
      dy := private.cms_att_day(f.person_id, td);
      if (f.kind = 'remind_in' and dy->>'first_in' is not null) or (f.kind = 'remind_out' and coalesce(dy->>'status', '') not in ('in', 'lunch', 'duty')) then
        update public.cms_att_alarm_fires set state = 'done' where id = f.id; continue;
      end if;
    end if;
    site := private.cms_att_plan(f.person_id)->>'site';
    if f.kind = 'alarm' then
      title := coalesce(f.label, 'Alarm') || ' · ' || to_char(f.at_time, 'HH24:MI'); body := case when f.snoozes > 0 then format('Snoozed %s time%s.', f.snoozes, case when f.snoozes = 1 then '' else 's' end) else 'Tap to open the CMS.' end;
      smax := f.snooze_max; vib := f.vibrate;
    elsif f.kind = 'remind_in' then
      title := 'Time to clock in'; body := format('Your day starts at %s%s. You have not clocked in yet.', dy->>'work_start', case when site is not null then ' at ' || site else '' end);
      smax := coalesce((private.cms_att_set('alarm_snooze_max'))::int, 3); vib := true;
    else
      title := 'Remember to clock out'; body := format('Your day ends at %s. You have not clocked out yet.', dy->>'work_end');
      smax := coalesce((private.cms_att_set('alarm_snooze_max'))::int, 3); vib := true;
    end if;
    update public.cms_att_alarm_fires set state = 'sent', sent_at = nw where id = f.id;
    res := res || jsonb_build_object('fire', f.id, 'token', f.token, 'kind', f.kind, 'title', title, 'body', body, 'vibrate', vib, 'can_snooze', f.snoozes < smax,
      'subs', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth)), '[]'::jsonb)
               from public.cms_att_push_subs s where s.person_id = f.person_id and not s.disabled));
  end loop;
  -- keep the table small
  delete from public.cms_att_alarm_fires where fire_date < td - 7;
  return res;
end $$;

create or replace function public.cms_att_push_result(p_ok uuid[], p_gone uuid[], p_failed uuid[])
returns void language sql security definer set search_path = public, pg_temp as $$
  update public.cms_att_push_subs set last_ok = now(), failures = 0 where id = any (coalesce(p_ok, '{}'));
  update public.cms_att_push_subs set disabled = true where id = any (coalesce(p_gone, '{}'));
  update public.cms_att_push_subs set failures = failures + 1, disabled = failures + 1 >= 20 where id = any (coalesce(p_failed, '{}'));
$$;

-- a test notification to the person's own phones (called by att-push with the person's sign-in)
create or replace function public.cms_att_push_subs_of(p_user uuid)
returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth)), '[]'::jsonb)
    from public.cms_att_push_subs s join public.cms_user_links l on l.employee_master_id = s.person_id where l.user_id = p_user and not s.disabled
$$;

revoke all on function public.cms_att_alarms_me() from public, anon;
revoke all on function public.cms_att_alarm_save(uuid, jsonb) from public, anon;
revoke all on function public.cms_att_alarm_delete(uuid) from public, anon;
revoke all on function public.cms_att_alarm_prefs_save(boolean) from public, anon;
revoke all on function public.cms_att_push_save(text, text, text, text, text) from public, anon;
revoke all on function public.cms_att_push_remove(uuid, text) from public, anon;
revoke all on function public.cms_att_alarm_act_me(uuid, text) from public, anon;
grant execute on function public.cms_att_alarms_me() to authenticated;
grant execute on function public.cms_att_alarm_save(uuid, jsonb) to authenticated;
grant execute on function public.cms_att_alarm_delete(uuid) to authenticated;
grant execute on function public.cms_att_alarm_prefs_save(boolean) to authenticated;
grant execute on function public.cms_att_push_save(text, text, text, text, text) to authenticated;
grant execute on function public.cms_att_push_remove(uuid, text) to authenticated;
grant execute on function public.cms_att_alarm_act_me(uuid, text) to authenticated;
revoke all on function private.cms_att_alarm_act(public.cms_att_alarm_fires, text) from public, anon, authenticated;
revoke all on function public.cms_att_alarm_act_token(uuid, uuid, text) from public, anon, authenticated;
revoke all on function public.cms_att_push_due() from public, anon, authenticated;
revoke all on function public.cms_att_push_result(uuid[], uuid[], uuid[]) from public, anon, authenticated;
revoke all on function public.cms_att_push_subs_of(uuid) from public, anon, authenticated;
grant execute on function public.cms_att_alarm_act_token(uuid, uuid, text) to service_role;
grant execute on function public.cms_att_push_due() to service_role;
grant execute on function public.cms_att_push_result(uuid[], uuid[], uuid[]) to service_role;
grant execute on function public.cms_att_push_subs_of(uuid) to service_role;

-- HR settings: the new keys
do $p$
declare d text;
begin
  d := pg_get_functiondef('public.cms_att_settings_save(jsonb)'::regprocedure);
  if position('''offline_max_min'') then' in d) = 0 then raise exception 'patch point missing in settings_save'; end if;
  execute replace(d, '''offline_max_min'') then', '''offline_max_min'',''push_reminders'',''alarm_snooze_min'',''alarm_snooze_max'') then');
end $p$;

-- every minute (applied as cms_attendance_c1_cron): the att-push function sends what is due
do $c$
begin
  perform cron.unschedule(jobid) from cron.job where jobname = 'cms-att-push';
  perform cron.schedule('cms-att-push', '* * * * *',
    $j$select net.http_post(url := 'https://vzngfswtofegimfcoigx.supabase.co/functions/v1/att-push', body := '{"event":"tick"}'::jsonb, headers := '{"Content-Type":"application/json"}'::jsonb)$j$);
end $c$;
