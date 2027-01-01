-- (1) Late clock-out reason only for people given the special permission "Must give a reason when clocking out after the end time"
--     (attendance.late_out_reason, per role or per person; nobody by default). Without it the clock-out is recorded (flag late_out),
--     no question, no request; the minutes after the end still show as Late (Out).
-- (2) OT proof: each OTCF line is checked against the attendance records of that day (on screen only, never blocks approval).
--     OT counts in 15-minute blocks from the claimed OT start; a block still counts when the clock-out is up to 2 minutes short
--     (or the clock-in up to 2 minutes late), and that is flagged "tolerance used".

insert into public.cms_modules (code, label, grp, kind, parent, acts, phase, sort_order, description, locked, act_labels)
values ('attendance.late_out_reason', 'Must give a reason when clocking out after the end time', 'Time & Leave', 'special', 'attendance', 'V', 6, 1033,
        'Without this, clocking out after the end time is simply recorded (shown as Late (Out)); with it, the person must say why and a late clock-out request goes to their approver', false, '{}'::jsonb)
on conflict (code) do nothing;

do $p$
declare d text; o text;
begin
  d := pg_get_functiondef('private.cms_att_clock_core(text,double precision,double precision,numeric,text,text,text,text,timestamp with time zone,boolean)'::regprocedure);
  o := $o$        elsif at_ts > en_ts + make_interval(mins => out_grace) then
          mins := ceil(extract(epoch from (at_ts - en_ts)) / 60)::int; req_kind := 'late_out'; need := array_append(need, format('you are clocking out %s after the end', private.cms_att_hm(mins)));$o$;
  if position(o in d) = 0 then raise exception 'late-out patch point missing'; end if;
  d := replace(d, o, $o$        elsif at_ts > en_ts + make_interval(mins => out_grace) then
          if public.cms_can('attendance.late_out_reason', 'V') then
            mins := ceil(extract(epoch from (at_ts - en_ts)) / 60)::int; req_kind := 'late_out'; need := array_append(need, format('you are clocking out %s after the end', private.cms_att_hm(mins)));
          else
            flags := array_append(flags, 'late_out');   -- recorded only; the minutes show as Late (Out) and back up OT claims
          end if;$o$);
  execute d;
end $p$;

-- one OT line against the day's attendance
create or replace function private.cms_otcf_line_proof(p uuid, d date, p_from text, p_to text)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare tz text := 'Asia/Kuala_Lumpur'; s_ts timestamptz; e_ts timestamptz; dy jsonb; best record; att_in timestamptz; att_out timestamptz;
  sup_s timestamptz; sup_e timestamptz; tol_s boolean := false; tol_e boolean := false; st text; why text[] := '{}'; blk interval := interval '15 minutes'; tol interval := interval '2 minutes';
begin
  if p is null or d is null or coalesce(p_from, '') !~ '^\d{1,2}:\d{2}' or coalesce(p_to, '') !~ '^\d{1,2}:\d{2}' then return null; end if;
  s_ts := (d + p_from::time) at time zone tz; e_ts := (d + p_to::time) at time zone tz;
  if e_ts <= s_ts then e_ts := e_ts + interval '1 day'; end if;
  dy := private.cms_att_day(p, d);
  -- the session that overlaps the claimed OT most (an open session counts up to now)
  select (x->>'in')::timestamptz i, nullif(x->>'out', '')::timestamptz o into best
    from jsonb_array_elements(coalesce(dy->'sessions', '[]'::jsonb)) x
   where (x->>'in')::timestamptz < e_ts and coalesce(nullif(x->>'out', '')::timestamptz, now()) > s_ts
   order by least(coalesce(nullif(x->>'out', '')::timestamptz, now()), e_ts) - greatest((x->>'in')::timestamptz, s_ts) desc limit 1;
  if best.i is null then
    return jsonb_build_object('status', case when jsonb_array_length(coalesce(dy->'sessions', '[]'::jsonb)) = 0 then 'no_record' else 'flag' end,
      'claimed_from', p_from, 'claimed_to', p_to, 'sessions', coalesce(dy->'sessions', '[]'::jsonb), 'leave', coalesce(dy->>'leave', dy->>'holiday'),
      'why', jsonb_build_array(case when jsonb_array_length(coalesce(dy->'sessions', '[]'::jsonb)) = 0 then 'no clock-in / out that day' else 'no clock-in covers the claimed time' end));
  end if;
  att_in := best.i; att_out := best.o;
  -- start: clocked in by the OT start (2 minutes' tolerance); otherwise OT counts from the next 15-minute block after the clock-in
  if att_in <= s_ts then sup_s := s_ts;
  elsif att_in <= s_ts + tol then sup_s := s_ts; tol_s := true;
  else sup_s := s_ts + blk * ceil(extract(epoch from (att_in - tol - s_ts)) / 900.0); end if;
  -- end: completed 15-minute blocks from the OT start up to the clock-out (+ 2 minutes' tolerance)
  if att_out is null then
    st := 'no_out'; why := array_append(why, 'no clock-out');
  else
    sup_e := s_ts + blk * floor(extract(epoch from (att_out + tol - s_ts)) / 900.0);
    if sup_e > att_out then tol_e := true; end if;
  end if;
  if st is null then
    if sup_s > s_ts then why := array_append(why, format('clocked in %s, attendance supports from %s', to_char(att_in at time zone tz, 'HH24:MI'), to_char(sup_s at time zone tz, 'HH24:MI'))); end if;
    if e_ts > sup_e then why := array_append(why, format('clocked out %s, attendance supports to %s', to_char(att_out at time zone tz, 'HH24:MI'), to_char(sup_e at time zone tz, 'HH24:MI'))); end if;
    st := case when array_length(why, 1) > 0 then 'flag' when (tol_s or (tol_e and e_ts > att_out)) then 'ok_tol' else 'ok' end;
  end if;
  return jsonb_build_object('status', st, 'claimed_from', p_from, 'claimed_to', p_to,
    'clock_in', att_in, 'clock_out', att_out, 'supported_from', to_char(sup_s at time zone tz, 'HH24:MI'), 'supported_to', case when sup_e is not null then to_char(sup_e at time zone tz, 'HH24:MI') end,
    'supported_min', case when sup_e is not null and sup_e > sup_s then (extract(epoch from (least(sup_e, e_ts) - sup_s)) / 60)::int else 0 end,
    'tol_start', tol_s, 'tol_end', tol_e and att_out is not null and e_ts > att_out, 'why', to_jsonb(why), 'sessions', coalesce(dy->'sessions', '[]'::jsonb),
    'late_out_min', case when dy->>'end_ts' is not null and att_out is not null and att_out > (dy->>'end_ts')::timestamptz then ceil(extract(epoch from (att_out - (dy->>'end_ts')::timestamptz)) / 60)::int end);
end $$;
revoke all on function private.cms_otcf_line_proof(uuid, date, text, text) from public, anon, authenticated;

-- all OT lines of one OTCF claim (approvers / HR / payroll who can see the claim)
create or replace function public.cms_otcf_att_proof(p_id text)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare j jsonb := private.cms_claim_row('otcf', p_id); pid uuid; out jsonb := '[]'::jsonb; li jsonb; i int := 0; d date; pr jsonb; n_ok int := 0; n_tol int := 0; n_flag int := 0;
begin
  if j is null then raise exception 'Claim not found'; end if;
  perform private.cms_require(private.cms_claim_module('otcf'), 'V', private.cms_canon(nullif(j->>'company_code', '')));
  pid := nullif(j->>'person_id', '')::uuid;
  if pid is null then return jsonb_build_object('person', false, 'lines', '[]'::jsonb); end if;
  for li in select * from jsonb_array_elements(coalesce(j->'line_items', '[]'::jsonb)) loop
    i := i + 1;
    if coalesce(li->>'from', '') = '' or coalesce(li->>'to', '') = '' or coalesce(li->>'date', '') !~ '^\d{1,2}$' then continue; end if;
    begin d := make_date((j->>'year')::int, (j->>'month')::int, (li->>'date')::int); exception when others then continue; end;
    pr := private.cms_otcf_line_proof(pid, d, li->>'from', li->>'to');
    if pr is null then continue; end if;
    if pr->>'status' = 'ok' then n_ok := n_ok + 1; elsif pr->>'status' = 'ok_tol' then n_tol := n_tol + 1; else n_flag := n_flag + 1; end if;
    out := out || (pr || jsonb_build_object('line', i, 'date', d));
  end loop;
  return jsonb_build_object('person', true, 'on_attendance', exists (select 1 from public.cms_att_records r where r.person_id = pid and not r.voided),
    'ok', n_ok, 'tolerance', n_tol, 'flagged', n_flag, 'lines', out);
end $$;
revoke all on function public.cms_otcf_att_proof(text) from public, anon;
grant execute on function public.cms_otcf_att_proof(text) to authenticated;

-- the attendance reports show any OT claimed for the day with its check
do $p$
declare d text; o text;
begin
  d := pg_get_functiondef('private.cms_att_report_person(uuid,date,date)'::regprocedure);
  o := $o$'requests', dy->'requests',$o$;
  if position(o in d) = 0 then raise exception 'report patch point missing'; end if;
  d := replace(d, o, $o$'requests', dy->'requests', 'ot', (select coalesce(jsonb_agg(oz.opr || jsonb_build_object('serial', ots.serial_no)), '[]'::jsonb)
      from public.otcf_submissions ots, jsonb_array_elements(coalesce(ots.line_items, '[]'::jsonb)) oli,
           lateral (select private.cms_otcf_line_proof(p, d, oli->>'from', oli->>'to') opr) oz
     where ots.person_id = p and ots.status in ('submitted', 'approved') and ots.deleted_at is null and ots.year = extract(year from d)::int and ots.month = extract(month from d)::int
       and coalesce(oli->>'date', '') = extract(day from d)::int::text and coalesce(oli->>'from', '') <> '' and oz.opr is not null),$o$);
  execute d;
end $p$;
