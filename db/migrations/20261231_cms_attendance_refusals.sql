-- Refused clock-ins (CLC 31 Dec 2026): a clearer message naming the nearest centre and the phone's GPS accuracy,
-- and every refusal kept with the GPS location as proof (time, person, phone, lat / lng, accuracy, nearest centre and distance).
-- The refusal used to be an exception, which rolled everything back; now the clock runs inside a sub-block, and a
-- location refusal (SQLSTATE MA001) is written to cms_att_refusals and returned as {refused: true, message}.

create table if not exists public.cms_att_refusals (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references public.employee_master(id),
  at timestamptz not null default now(),
  work_date date not null,
  kind text not null,
  lat double precision, lng double precision, accuracy_m numeric,
  home_site_id uuid, home_site text, home_m numeric,
  nearest_site_id uuid, nearest_site text, nearest_m numeric, nearest_radius_m int, nearest_allowed boolean,
  device_key text, client_at timestamptz,
  message text
);
create index if not exists cms_att_refusals_person_at on public.cms_att_refusals (person_id, at desc);
create index if not exists cms_att_refusals_date on public.cms_att_refusals (work_date);
alter table public.cms_att_refusals enable row level security;
revoke all on public.cms_att_refusals from anon, authenticated;

-- builds the message and raises MA001 with the details for the log
create or replace function private.cms_att_refuse(v uuid, p_kind text, p_lat double precision, p_lng double precision, p_acc numeric, pl jsonb, wd date)
returns void language plpgsql stable security definer set search_path = public, pg_temp as $$
declare n record; cen jsonb := private.cms_att_centres(v, wd); allowed boolean; tol numeric := coalesce((private.cms_att_set('accuracy_tolerance_m'))::numeric, 50);
  home_m double precision := private.cms_att_dist(p_lat, p_lng, (pl->>'lat')::double precision, (pl->>'lng')::double precision);
  acc_bad boolean; msg text; act text := case when p_kind = 'out' then 'clock out' else 'clock in' end;
begin
  select st.id, st.name, st.radius_m, private.cms_att_dist(p_lat, p_lng, st.lat, st.lng) d into n
    from public.cms_att_sites st where st.is_active and st.pin_set order by 4 limit 1;
  allowed := n.id is not null and (n.id::text = pl->>'site_id' or coalesce((cen->>'any')::boolean, false) or n.id::text in (select jsonb_array_elements_text(coalesce(cen->'sites', '[]'::jsonb))));
  acc_bad := coalesce(p_acc, 0) > greatest(coalesce(n.radius_m, 50), 50);
  if n.id is null then
    msg := format('You are about %s m from %s. You can %s only within %s m of it.', round(home_m), pl->>'site', act, pl->>'radius_m');
  elsif not allowed and n.d - least(coalesce(p_acc, 0), tol) <= n.radius_m then
    msg := format('You are at %s, which is not your centre (%s). Ask the person you report to or HR to allow you to %s there.', n.name, pl->>'site', act);
  else
    msg := format('You are about %s m from %s (the nearest centre). You can %s only within %s m of a centre.', round(n.d), n.name, act, n.radius_m);
  end if;
  if acc_bad then
    msg := msg || format(' Your phone''s location is only accurate to about %s m: go near the door or outside, check that precise location is on, wait a few seconds and try again.', round(p_acc));
  else
    msg := msg || ' If the distance looks wrong, wait a few seconds and try again. If you are working somewhere else today, ask the person you report to or HR to record it.';
  end if;
  raise exception using errcode = 'MA001', message = msg,
    detail = jsonb_build_object('home_site_id', pl->>'site_id', 'home_site', pl->>'site', 'home_m', round(home_m::numeric, 1),
      'nearest_site_id', n.id, 'nearest_site', n.name, 'nearest_m', round(n.d::numeric, 1), 'nearest_radius_m', n.radius_m, 'nearest_allowed', allowed)::text;
end $$;
revoke all on function private.cms_att_refuse(uuid, text, double precision, double precision, numeric, jsonb, date) from public, anon, authenticated;

-- move the clock into private.cms_att_clock_core, with the block refusal calling cms_att_refuse
do $p$
declare d text; o text;
begin
  d := pg_get_functiondef('public.cms_att_clock(text,double precision,double precision,numeric,text,text,text,text,timestamp with time zone,boolean)'::regprocedure);
  o := $o$      raise exception 'You are about % m from %. Clock in at your workplace (within % m). If you are working somewhere else today, ask the person you report to or HR to record it.',
        round(dist), pl->>'site', pl->>'radius_m';$o$;
  if position(o in d) = 0 then raise exception 'clock refusal patch point missing'; end if;
  d := replace(d, o, '      perform private.cms_att_refuse(v, p_kind, p_lat, p_lng, p_accuracy, pl, wd);');
  d := replace(d, 'CREATE OR REPLACE FUNCTION public.cms_att_clock(', 'CREATE OR REPLACE FUNCTION private.cms_att_clock_core(');
  execute d;
end $p$;
revoke all on function private.cms_att_clock_core(text,double precision,double precision,numeric,text,text,text,text,timestamp with time zone,boolean) from public, anon, authenticated;

create or replace function public.cms_att_clock(p_kind text, p_lat double precision, p_lng double precision, p_accuracy numeric, p_device text, p_device_label text default null,
  p_reason text default null, p_photo text default null, p_client_at timestamptz default null, p_back boolean default null)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare msg text; det text; j jsonb; v uuid; rid uuid; at_ts timestamptz;
begin
  begin
    return private.cms_att_clock_core(p_kind, p_lat, p_lng, p_accuracy, p_device, p_device_label, p_reason, p_photo, p_client_at, p_back);
  exception when sqlstate 'MA001' then
    get stacked diagnostics msg = message_text, det = pg_exception_detail;
  end;
  -- the sub-block was rolled back; keep the refusal (with the GPS location) as proof
  j := coalesce(nullif(det, '')::jsonb, '{}'::jsonb); v := private.cms_me();
  at_ts := case when p_client_at is not null then least(p_client_at, now()) else now() end;
  insert into public.cms_att_refusals (person_id, at, work_date, kind, lat, lng, accuracy_m, home_site_id, home_site, home_m, nearest_site_id, nearest_site, nearest_m, nearest_radius_m, nearest_allowed, device_key, client_at, message)
  values (v, now(), (at_ts at time zone 'Asia/Kuala_Lumpur')::date, p_kind, p_lat, p_lng, p_accuracy, (j->>'home_site_id')::uuid, j->>'home_site', (j->>'home_m')::numeric,
          (j->>'nearest_site_id')::uuid, j->>'nearest_site', (j->>'nearest_m')::numeric, (j->>'nearest_radius_m')::int, (j->>'nearest_allowed')::boolean, left(p_device, 200), p_client_at, msg)
  returning id into rid;
  return jsonb_build_object('refused', true, 'message', msg, 'refusal_id', rid);
end $$;
revoke all on function public.cms_att_clock(text,double precision,double precision,numeric,text,text,text,text,timestamptz,boolean) from public, anon;
grant execute on function public.cms_att_clock(text,double precision,double precision,numeric,text,text,text,text,timestamptz,boolean) to authenticated;

-- HR / admins (and a centre PIC for their centres): refused clock-ins with the GPS location
create or replace function public.cms_att_refusals_list(p_from date, p_to date, p_person uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare all_v boolean := public.cms_can('attendance', 'V'); pic uuid[] := private.cms_att_pic_sites(private.cms_me());
begin
  if not all_v and cardinality(pic) = 0 then raise exception 'You need attendance permission or to be a centre PIC.'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 92 then raise exception 'Choose a period of up to three months.'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'at', f.at, 'work_date', f.work_date, 'kind', f.kind, 'person_id', f.person_id, 'name', em.employee_name, 'employee_id', em.employee_id,
      'lat', f.lat, 'lng', f.lng, 'accuracy_m', f.accuracy_m, 'home_site', f.home_site, 'home_m', f.home_m, 'nearest_site', f.nearest_site, 'nearest_m', f.nearest_m,
      'nearest_radius_m', f.nearest_radius_m, 'nearest_allowed', f.nearest_allowed, 'device', coalesce(dv.label, left(f.device_key, 8)), 'sent_later', f.client_at is not null, 'message', f.message) order by f.at desc)
    from public.cms_att_refusals f join public.employee_master em on em.id = f.person_id
    left join public.cms_att_devices dv on dv.person_id = f.person_id and dv.device_key = f.device_key
    where f.work_date between p_from and p_to and (p_person is null or f.person_id = p_person)
      and (public.cms_can('attendance', 'V', private.cms_canon(em.company_code)) or f.home_site_id = any (pic) or f.nearest_site_id = any (pic))), '[]'::jsonb);
end $$;

create or replace function public.cms_att_my_refusals(p_days int default 14)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('attendance');
begin
  return coalesce((select jsonb_agg(jsonb_build_object('at', f.at, 'kind', f.kind, 'accuracy_m', f.accuracy_m, 'nearest_site', f.nearest_site, 'nearest_m', f.nearest_m, 'lat', f.lat, 'lng', f.lng, 'message', f.message) order by f.at desc)
    from public.cms_att_refusals f where f.person_id = v and f.at > now() - make_interval(days => least(greatest(coalesce(p_days, 14), 1), 92))), '[]'::jsonb);
end $$;
revoke all on function public.cms_att_refusals_list(date, date, uuid) from public, anon;
revoke all on function public.cms_att_my_refusals(int) from public, anon;
grant execute on function public.cms_att_refusals_list(date, date, uuid) to authenticated;
grant execute on function public.cms_att_my_refusals(int) to authenticated;

-- the reports show refused attempts in the day's notes
do $p$
declare d text; o text;
begin
  d := pg_get_functiondef('private.cms_att_report_person(uuid,date,date)'::regprocedure);
  o := $o$'requests', dy->'requests',$o$;
  if position(o in d) = 0 then raise exception 'report patch point missing'; end if;
  d := replace(d, o, $o$'requests', dy->'requests', 'refused', (select coalesce(jsonb_agg(jsonb_build_object('at', f.at, 'kind', f.kind, 'nearest_site', f.nearest_site, 'nearest_m', round(f.nearest_m), 'accuracy_m', round(f.accuracy_m)) order by f.at), '[]'::jsonb) from public.cms_att_refusals f where f.person_id = p and f.work_date = d),$o$);
  execute d;
end $p$;

-- (applied as cms_attendance_refusals_msg) no "if the distance looks wrong" line when the person is at a centre they are not allowed at
do $p$
declare d text; o text;
begin
  d := pg_get_functiondef('private.cms_att_refuse(uuid,text,double precision,double precision,numeric,jsonb,date)'::regprocedure);
  o := $o$  else
    msg := msg || ' If the distance looks wrong,$o$;
  if position(o in d) = 0 then raise exception 'patch point missing'; end if;
  d := replace(d, o, $o$  elsif allowed or n.d - least(coalesce(p_acc, 0), tol) > n.radius_m then
    msg := msg || ' If the distance looks wrong,$o$);
  execute d;
end $p$;
