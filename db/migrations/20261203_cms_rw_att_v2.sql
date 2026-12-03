-- MyEden Group CMS V1.0 · v2026.12.03 · Full Attendance reward v2 (CLC 3 Dec 2026)
-- 1. Eligibility from the payroll employment (confirmed / probation, full / part time, join date, resignation letter); the
--    Employee Master only when there is no payroll record. (The Employee Master confirmation status was "unknown" for most staff.)
-- 2. Months worked on probation do not count (setting allow_probation = "count months on probation", off by default).
-- 3. Amount: RM 100 per month (setting amount_per_month); the block pays months × amount.
-- 4. Staff choose the block; only blocks that are clean, finished, not overlapping a claim and within the deadline are offered.
--    Deadline: the end of the month after the block's last month (setting apply_within, months). Unclaimed clean blocks past the
--    deadline show as forfeited.
-- 5. A disciplinary letter issued in a month (setting disc_letters: letter template codes, default Reminder Letter RML) makes
--    the month not clean.
-- 6. HR / Admin may apply late for someone, with a reason; it goes through the normal check and approval.
-- 7. Terms & Conditions (setting tc: version, text), accepted with every application (version and time kept).
-- 8. HR check list: clock in/out, meetings and training, no disciplinary matter.
-- Safe to run again.

alter table public.cms_rw_att_claims add column if not exists tc_version int;
alter table public.cms_rw_att_claims add column if not exists tc_accepted_at timestamptz;
alter table public.cms_rw_att_claims add column if not exists late boolean not null default false;
alter table public.cms_rw_att_claims add column if not exists late_reason text;

-- settings (keeps anything already set)
update public.cms_rw_settings set value = jsonb_set(value, '{att}', coalesce(value->'att', '{}'::jsonb)
  || jsonb_build_object(
    'amount_per_month', coalesce(value->'att'->'amount_per_month', '100'::jsonb),
    'apply_within', coalesce(value->'att'->'apply_within', '1'::jsonb),
    'disc_letters', coalesce(value->'att'->'disc_letters', '["RML"]'::jsonb),
    'checks', '["Clock in / out records checked: no late arrival, early leave or missing punch in these months", "Attended every monthly meeting and training", "No disciplinary matter: no reminder, warning or show-cause letter, suspension, inquiry or misconduct"]'::jsonb,
    'tc', coalesce(value->'att'->'tc', jsonb_build_object('version', 1, 'text',
$tc$1. Reward. RM100 for each month of a qualifying block of 3 consecutive months (RM300 per block), paid through payroll after HR checks it and Admin or a Director approves it. Applying does not guarantee payment.
2. Each month in the block must have: no leave of any kind (including half-day, medical, emergency and unpaid leave); no late arrival, early leave or missing clock-in / clock-out in the attendance records; every monthly meeting and training attended.
3. Eligible staff: confirmed (not on probation), full time, employed for the whole of each month in the block.
4. Not entitled if, in any month of the block or before the payment is made: a resignation letter was given or the staff member is serving a notice period; a termination notice was issued; any reminder, warning or show-cause letter, suspension, domestic inquiry or other disciplinary action was issued or started; misconduct or a breach of company policy is found (even if found later); there was absence without approved leave; attendance, leave or claim records were falsified or misused.
5. Apply by the end of the month after the block's last month. Unclaimed blocks are forfeited and cannot be carried over. Blocks cannot overlap. Late applications only through HR, with a reason and approval.
6. The company's decision is final. The company may hold the reward while a matter is reviewed, and may recover a reward later found not to have been due, as the law allows.
7. The company may change or end the scheme; changes apply to blocks starting after the change.
8. By applying, the staff member confirms the information is true and accepts these terms.$tc$))))
where key = 'incentives';

-- the person's employment: payroll record first, Employee Master otherwise
create or replace function private.cms_rw_emp(p uuid) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  with e as (select m.* from public.eppd_employments m join public.eppd_employees ee on ee.id = m.employee_id
              where ee.employee_master_id = p order by m.join_date desc nulls last, m.id desc limit 1),
       em as (select * from public.employee_master where id = p)
  select coalesce(
    (select jsonb_build_object('src', 'payroll', 'join', e.join_date, 'conf', e.confirmation_status,
        'conf_label', coalesce((select l.label from public.eppd_lookups l where l.category = 'confirmation_status' and l.code = e.confirmation_status), e.confirmation_status),
        'confirmed_on', e.confirmed_date, 'full_time', coalesce(e.job_status, 'FT') = 'FT' and coalesce(e.confirmation_status, '') <> 'PT',
        'job', e.job_status, 'letter', coalesce(e.resignation_letter_date, (select resignation_letter_date from em)), 'last_day', e.resigned_date) from e),
    (select jsonb_build_object('src', 'master', 'join', em.start_date, 'conf', case when em.confirmation_status = 'confirmed' then 'C' when em.confirmation_status = 'probation' then 'UP' else null end,
        'conf_label', coalesce(em.confirmation_status, 'unknown'), 'confirmed_on', null,
        'full_time', em.employment_type is null or em.employment_type ~* '^(permanent )?full[- ]?time$', 'job', em.employment_type,
        'letter', em.resignation_letter_date, 'last_day', null) from em)) $$;

create or replace function private.cms_rw_att_person(p uuid) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  with s as (select private.cms_rw_inc()->'att' a), e as (select private.cms_rw_emp(p) j)
  select jsonb_build_object('ok', cardinality(r.x) = 0, 'reasons', to_jsonb(r.x), 'source', e.j->>'src')
  from s, e, lateral (select array_remove(array[
      case when e.j is null then 'No employment record' end,
      case when not coalesce((s.a->>'allow_probation')::boolean, false) and coalesce(e.j->>'conf', '') not in ('C', 'PT') then
        case when e.j->>'conf' = 'UP' then 'On probation (not confirmed yet)' else 'Not a confirmed employee (' || coalesce(e.j->>'conf_label', 'unknown') || ')' end end,
      case when not coalesce((s.a->>'allow_part_time')::boolean, false) and not coalesce((e.j->>'full_time')::boolean, true) then 'Part time' end,
      case when (e.j->>'letter')::date <= private.cms_rw_today() then 'Resignation letter dated ' || to_char((e.j->>'letter')::date, 'DD Mon YYYY') || ' (notice period)' end], null) x) r $$;

create or replace function private.cms_rw_att_month(p uuid, p_month date) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  with mm as (select date_trunc('month', p_month)::date a, (date_trunc('month', p_month) + interval '1 month - 1 day')::date b),
  s as (select private.cms_rw_inc()->'att' a), e as (select private.cms_rw_emp(p) j),
  lv as (select l.leave_type, l.days, l.date_from, l.date_to from public.eppd_leave_records l join public.eppd_employees ee on ee.id = l.employee_id, mm
         where ee.employee_master_id = p and coalesce(l.status, 'taken') = 'taken' and l.date_from <= mm.b and coalesce(l.date_to, l.date_from) >= mm.a),
  dl as (select coalesce(r.letter_date, r.issued_at::date) d, r.template_code from public.hr_letter_records r, mm, s
         where r.employee_id = p and r.status <> 'void' and (r.status = 'issued' or r.issued_at is not null)
           and exists (select 1 from jsonb_array_elements_text(coalesce(s.a->'disc_letters', '["RML"]'::jsonb)) c where r.template_code = c.value or r.template_code like c.value || '\_%')
           and coalesce(r.letter_date, r.issued_at::date) between mm.a and mm.b)
  select jsonb_build_object('month', mm.a, 'finished', mm.b < private.cms_rw_today(),
    'reasons', to_jsonb(array_remove(array[
      case when mm.b >= private.cms_rw_today() then 'Month not finished' end,
      case when (e.j->>'join') is null or (e.j->>'join')::date > mm.a then 'Not employed for the whole month' end,
      case when not coalesce((s.a->>'allow_probation')::boolean, false)
             and (coalesce(e.j->>'conf', '') <> 'C' or ((e.j->>'confirmed_on') is not null and (e.j->>'confirmed_on')::date > mm.a)) then
        case when (e.j->>'confirmed_on') is not null and (e.j->>'confirmed_on')::date > mm.a then 'On probation (confirmed ' || to_char((e.j->>'confirmed_on')::date, 'DD Mon YYYY') || ')' else 'On probation' end end,
      case when (e.j->>'letter')::date <= mm.b then 'Resignation letter dated ' || to_char((e.j->>'letter')::date, 'DD Mon YYYY') end,
      case when exists (select 1 from lv) then 'Leave: ' || (select string_agg(leave_type || ' ' || to_char(date_from, 'DD Mon') || case when coalesce(date_to, date_from) <> date_from then '–' || to_char(date_to, 'DD Mon') else '' end, ', ' order by date_from) from lv) end,
      case when exists (select 1 from dl) then 'Disciplinary letter: ' || (select string_agg(template_code || ' ' || to_char(d, 'DD Mon'), ', ' order by d) from dl) end], null)))
  from mm, s, e $$;

-- blocks a person may apply for: [{start, end, deadline}] latest first. p_late: ignore the deadline (HR late application).
create or replace function private.cms_rw_att_options(p uuid, p_late boolean default false) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare s jsonb := private.cms_rw_inc()->'att'; n int := coalesce((s->>'months')::int, 3); w int := coalesce((s->>'apply_within')::int, 1);
        t date := private.cms_rw_today(); cm date := date_trunc('month', private.cms_rw_today())::date; k int; e date; st date; dl date; out jsonb := '[]'::jsonb; blk jsonb;
begin
  for k in 1..12 loop
    e := (cm - make_interval(months => k))::date; st := (e - make_interval(months => n - 1))::date;
    dl := (e + make_interval(months => w + 1) - interval '1 day')::date;
    continue when not p_late and t > dl;
    continue when exists (select 1 from public.cms_rw_att_claims c where c.person_id = p and c.status in ('submitted', 'checked', 'approved', 'declined')
                                   and c.start_month <= e and (c.start_month + make_interval(months => c.months - 1))::date >= st);
    blk := private.cms_rw_att_block(p, st, n);
    continue when exists (select 1 from jsonb_array_elements(blk) x where jsonb_array_length(x->'reasons') > 0);
    out := out || jsonb_build_array(jsonb_build_object('start', st, 'end', e, 'deadline', dl, 'late', t > dl));
  end loop;
  return out;
end $$;

-- clean blocks whose deadline passed without an application (latest first, not overlapping each other or a claim)
create or replace function private.cms_rw_att_forfeited(p uuid) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare s jsonb := private.cms_rw_inc()->'att'; n int := coalesce((s->>'months')::int, 3); w int := coalesce((s->>'apply_within')::int, 1);
        t date := private.cms_rw_today(); cm date := date_trunc('month', private.cms_rw_today())::date; k int; e date; st date; dl date; out jsonb := '[]'::jsonb; lim date := null;
        since date;
begin
  -- only from when the scheme ran in the CMS
  since := coalesce((s->>'since')::date, '2026-11-01');
  for k in 1..12 loop
    e := (cm - make_interval(months => k))::date; st := (e - make_interval(months => n - 1))::date;
    dl := (e + make_interval(months => w + 1) - interval '1 day')::date;
    continue when t <= dl or dl < since;
    continue when lim is not null and e >= lim;
    continue when exists (select 1 from public.cms_rw_att_claims c where c.person_id = p and c.status in ('submitted', 'checked', 'approved', 'declined')
                                   and c.start_month <= e and (c.start_month + make_interval(months => c.months - 1))::date >= st);
    continue when exists (select 1 from jsonb_array_elements(private.cms_rw_att_block(p, st, n)) x where jsonb_array_length(x->'reasons') > 0);
    out := out || jsonb_build_array(jsonb_build_object('start', st, 'end', e, 'deadline', dl)); lim := st;
  end loop;
  return out;
end $$;

create or replace function public.cms_rw_my_rewards() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('rewards'); s jsonb := private.cms_rw_inc(); n int := coalesce((s->'att'->>'months')::int, 3); t date := private.cms_rw_today(); rr record;
        opts jsonb; pm numeric := nullif(s->'att'->>'amount_per_month', '')::numeric; el jsonb := private.cms_rw_att_person(v);
begin
  for rr in select id from public.cms_rw_referrals where referrer_id = v and status = 'approved' loop perform private.cms_rw_ref_sync(rr.id); end loop;
  opts := case when (el->>'ok')::boolean then private.cms_rw_att_options(v, false) else '[]'::jsonb end;
  return jsonb_build_object('today', t, 'name', private.cms_rw_name(v), 'person_id', v,
    'att', jsonb_build_object('months', n, 'amount', s->'att'->'amount', 'amount_per_month', pm, 'block_amount', case when pm is null then null else pm * n end,
      'apply_within', coalesce((s->'att'->>'apply_within')::int, 1), 'checks', s->'att'->'checks', 'tc', s->'att'->'tc',
      'eligible', el, 'options', opts, 'suggest', opts->0->>'start', 'deadline', opts->0->>'deadline',
      'forfeited', case when (el->>'ok')::boolean then private.cms_rw_att_forfeited(v) else '[]'::jsonb end,
      'grid', (select jsonb_agg(private.cms_rw_att_month(v, (date_trunc('month', t) - make_interval(months => g))::date) order by g desc) from generate_series(1, 12) g),
      'claims', coalesce((select jsonb_agg(private.cms_rw_att_json(c) order by c.start_month desc) from public.cms_rw_att_claims c where c.person_id = v), '[]'::jsonb)),
    'ref', jsonb_build_object('milestones', s->'ref'->'milestones', 'hint', s->'ref'->'hint',
      'list', coalesce((select jsonb_agg(private.cms_rw_ref_json(r) order by r.created_at desc) from public.cms_rw_referrals r where r.referrer_id = v), '[]'::jsonb)));
end $$;

-- staff apply (T&C acceptance required)
drop function if exists public.cms_rw_att_apply(date, text);
create or replace function public.cms_rw_att_apply(p_start date, p_words text, p_accept boolean default false) returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('rewards'); s jsonb := private.cms_rw_inc(); n int := coalesce((s->'att'->>'months')::int, 3); st date := date_trunc('month', p_start)::date; el jsonb; x uuid;
begin
  el := private.cms_rw_att_person(v);
  if not (el->>'ok')::boolean then raise exception 'Not in the Full Attendance scheme: %', (select string_agg(value, '; ') from jsonb_array_elements_text(el->'reasons')); end if;
  if not coalesce(p_accept, false) then raise exception 'Read and accept the Terms & Conditions first.'; end if;
  if length(btrim(coalesce(p_words, ''))) < 3 or length(p_words) > 120 then raise exception 'Give your 3 words for these months.'; end if;
  if not exists (select 1 from jsonb_array_elements(private.cms_rw_att_options(v, false)) o where (o->>'start')::date = st) then
    raise exception 'These months cannot be applied for: every month must be clean and finished, not overlap an earlier application, and the deadline (end of the month after the last month) must not have passed.';
  end if;
  insert into public.cms_rw_att_claims (person_id, start_month, months, words, detail, created_by, tc_version, tc_accepted_at)
  values (v, st, n, btrim(p_words), private.cms_rw_att_block(v, st, n), auth.uid(), coalesce((s->'att'->'tc'->>'version')::int, 1), now()) returning id into x;
  perform private.cms_log('rewards.att_apply', 'cms_rw_att_claims', x::text, null, private.cms_rw_name(v) || ': Full Attendance applied for ' || to_char(st, 'Mon YYYY') || ' – ' || to_char((st + make_interval(months => n - 1))::date, 'Mon YYYY'),
    jsonb_build_object('tc_version', coalesce((s->'att'->'tc'->>'version')::int, 1)));
  return x;
end $$;
revoke all on function public.cms_rw_att_apply(date, text, boolean) from public, anon;
grant execute on function public.cms_rw_att_apply(date, text, boolean) to authenticated;

-- HR / Admin: blocks someone may still get (deadline ignored) and a late application on their behalf
create or replace function public.cms_rw_att_late_options(p_person uuid) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  perform private.cms_require('rewards', 'E');
  return jsonb_build_object('eligible', private.cms_rw_att_person(p_person), 'options', private.cms_rw_att_options(p_person, true));
end $$;
revoke all on function public.cms_rw_att_late_options(uuid) from public, anon;
grant execute on function public.cms_rw_att_late_options(uuid) to authenticated;

create or replace function public.cms_rw_att_late(p_person uuid, p_start date, p_words text, p_reason text, p_accept boolean default false) returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare s jsonb := private.cms_rw_inc(); n int := coalesce((s->'att'->>'months')::int, 3); st date := date_trunc('month', p_start)::date; el jsonb; x uuid;
begin
  perform private.cms_require('rewards', 'E');
  el := private.cms_rw_att_person(p_person);
  if not (el->>'ok')::boolean then raise exception 'Not in the Full Attendance scheme: %', (select string_agg(value, '; ') from jsonb_array_elements_text(el->'reasons')); end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'Give the reason for the late application.'; end if;
  if not coalesce(p_accept, false) then raise exception 'Confirm the staff member accepts the Terms & Conditions.'; end if;
  if not exists (select 1 from jsonb_array_elements(private.cms_rw_att_options(p_person, true)) o where (o->>'start')::date = st) then
    raise exception 'These months cannot be applied for: every month must be clean and finished, and must not overlap an earlier application.';
  end if;
  insert into public.cms_rw_att_claims (person_id, start_month, months, words, detail, created_by, tc_version, tc_accepted_at, late, late_reason)
  values (p_person, st, n, nullif(btrim(coalesce(p_words, '')), ''), private.cms_rw_att_block(p_person, st, n), auth.uid(), coalesce((s->'att'->'tc'->>'version')::int, 1), now(), true, btrim(p_reason)) returning id into x;
  perform private.cms_log('rewards.att_late', 'cms_rw_att_claims', x::text, null, private.cms_rw_name(p_person) || ': late Full Attendance application for ' || to_char(st, 'Mon YYYY') || ' – ' || to_char((st + make_interval(months => n - 1))::date, 'Mon YYYY'),
    jsonb_build_object('reason', btrim(p_reason)));
  return x;
end $$;
revoke all on function public.cms_rw_att_late(uuid, date, text, text, boolean) from public, anon;
grant execute on function public.cms_rw_att_late(uuid, date, text, text, boolean) to authenticated;

-- claim JSON: who applied, late, T&C
create or replace function private.cms_rw_att_json(c cms_rw_att_claims) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select to_jsonb(c) || jsonb_build_object('name', private.cms_rw_name(c.person_id), 'employee_id', (select employee_id from public.employee_master where id = c.person_id),
    'end_month', (c.start_month + make_interval(months => c.months - 1))::date, 'now', private.cms_rw_att_block(c.person_id, c.start_month, c.months),
    'eligible_now', private.cms_rw_att_person(c.person_id),
    'applied_by_name', private.cms_user_name(c.created_by),
    'checked_by_name', private.cms_user_name(c.checked_by), 'decided_by_name', private.cms_user_name(c.decided_by)) $$;

-- approval: amount defaults to months × amount per month; the person must still be eligible (e.g. no resignation letter since)
create or replace function public.cms_rw_att_decide(p_id uuid, p_approve boolean, p_amount numeric, p_note text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare c public.cms_rw_att_claims; ln record; blk jsonb; amt numeric; el jsonb;
begin
  perform private.cms_rw_need_boss();
  select * into c from public.cms_rw_att_claims where id = p_id for update;
  if c.id is null or c.status <> 'checked' then raise exception 'This application is not waiting for approval.'; end if;
  if not p_approve then
    if length(btrim(coalesce(p_note, ''))) < 3 then raise exception 'Give the reason.'; end if;
    update public.cms_rw_att_claims set status = 'declined', decided_by = auth.uid(), decided_at = now(), decide_note = btrim(p_note) where id = c.id;
    perform private.cms_log('rewards.att_decline', 'cms_rw_att_claims', c.id::text, null, private.cms_rw_name(c.person_id) || ': Full Attendance declined', jsonb_build_object('reason', p_note));
    return null;
  end if;
  amt := coalesce(nullif(p_amount, 0), nullif(private.cms_rw_inc()->'att'->>'amount_per_month', '')::numeric * c.months);
  if coalesce(amt, 0) <= 0 then raise exception 'Give the amount.'; end if;
  el := private.cms_rw_att_person(c.person_id);
  if not (el->>'ok')::boolean then raise exception 'No longer eligible: %', (select string_agg(value, '; ') from jsonb_array_elements_text(el->'reasons')); end if;
  blk := private.cms_rw_att_block(c.person_id, c.start_month, c.months);
  if exists (select 1 from jsonb_array_elements(blk) e where jsonb_array_length(e->'reasons') > 0) then raise exception 'A month in this block is no longer clean (a leave record or letter was added?). Check the months.'; end if;
  select * into ln from private.cms_rw_line(c.person_id, 'FULL_ATT', amt, private.cms_rw_today(),
    'Full Attendance · ' || to_char(c.start_month, 'Mon YYYY') || ' – ' || to_char((c.start_month + make_interval(months => c.months - 1))::date, 'Mon YYYY'));
  update public.cms_rw_att_claims set status = 'approved', amount = round(amt, 2), decided_by = auth.uid(), decided_at = now(), decide_note = nullif(btrim(coalesce(p_note, '')), ''),
    allowance_id = ln.allowance_id, pay_month = ln.pay_month where id = c.id;
  perform private.cms_log('rewards.att_approve', 'cms_rw_att_claims', c.id::text, null, private.cms_rw_name(c.person_id) || ': Full Attendance RM ' || round(amt, 2) || ' approved for the ' || to_char(ln.pay_month, 'Mon YYYY') || ' payroll', '{}'::jsonb);
  return jsonb_build_object('pay_month', ln.pay_month, 'in_payroll', ln.allowance_id is not null);
end $$;

-- settings: amount per month, deadline, probation months, part time, T&C (a changed text gets the next version)
create or replace function public.cms_rw_inc_settings_set(p jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare o jsonb := private.cms_rw_inc(); n jsonb := o; ms jsonb := '[]'::jsonb; m jsonb; tc jsonb;
begin
  perform private.cms_rw_need_boss();
  if p ? 'att' then
    if nullif(p->'att'->>'amount_per_month', '') is not null and (p->'att'->>'amount_per_month')::numeric <= 0 then raise exception 'Full Attendance amount per month: more than RM 0, or blank.'; end if;
    if coalesce((p->'att'->>'months')::int, 0) not between 1 and 12 then raise exception 'Full Attendance block: 1 to 12 months.'; end if;
    if coalesce((p->'att'->>'apply_within')::int, 1) not between 1 and 12 then raise exception 'Apply within: 1 to 12 months.'; end if;
    tc := coalesce(o->'att'->'tc', jsonb_build_object('version', 0, 'text', ''));
    if p->'att' ? 'tc_text' and btrim(coalesce(p->'att'->>'tc_text', '')) <> btrim(coalesce(tc->>'text', '')) then
      if length(btrim(p->'att'->>'tc_text')) < 20 then raise exception 'Terms & Conditions: give the text.'; end if;
      tc := jsonb_build_object('version', coalesce((tc->>'version')::int, 0) + 1, 'text', btrim(p->'att'->>'tc_text'), 'updated_at', now());
    end if;
    n := jsonb_set(n, '{att}', (o->'att') || jsonb_build_object(
      'amount_per_month', case when nullif(p->'att'->>'amount_per_month', '') is null then null else round((p->'att'->>'amount_per_month')::numeric, 2) end,
      'months', (p->'att'->>'months')::int, 'apply_within', coalesce((p->'att'->>'apply_within')::int, 1),
      'allow_probation', coalesce((p->'att'->>'allow_probation')::boolean, false), 'allow_part_time', coalesce((p->'att'->>'allow_part_time')::boolean, false), 'tc', tc));
  end if;
  if p ? 'ref' then
    for m in select value from jsonb_array_elements(coalesce(p->'ref'->'milestones', '[]'::jsonb)) loop
      if coalesce((m->>'month')::int, 0) not between 1 and 60 then raise exception 'Referral milestone month: 1 to 60.'; end if;
      ms := ms || jsonb_build_array(jsonb_build_object('month', (m->>'month')::int, 'amount', case when nullif(m->>'amount', '') is null then null else round((m->>'amount')::numeric, 2) end));
    end loop;
    if jsonb_array_length(ms) = 0 then raise exception 'Give at least one referral milestone.'; end if;
    n := jsonb_set(n, '{ref}', (o->'ref') || jsonb_build_object('milestones', ms, 'hold_until_confirmed', coalesce((p->'ref'->>'hold_until_confirmed')::boolean, true)));
  end if;
  update public.cms_rw_settings set value = n, updated_by = auth.uid(), updated_at = now() where key = 'incentives';
  perform private.cms_log('rewards.inc_settings', 'cms_rw_settings', 'incentives', null, 'Full Attendance / Referral settings saved', jsonb_build_object('before', o, 'after', n));
  return n;
end $$;
