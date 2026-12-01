-- Question bank v3.1 (PRI-026): categories H–L, per-category use (assessment and practice / practice only / off),
-- per-question approval and "exclude from assessment", reference links, and mastery over assessment questions only.
-- Imported questions arrive NOT approved: staff never see them until an editor approves them (one by one or a whole category).
-- Safe to run again.

alter table public.cms_rw_categories add column if not exists use text not null default 'assessment';
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'cms_rw_categories_use_chk') then
    alter table public.cms_rw_categories add constraint cms_rw_categories_use_chk check (use in ('assessment', 'practice', 'off'));
  end if;
end $$;

alter table public.cms_rw_questions
  add column if not exists code text,
  add column if not exists level text,
  add column if not exists critical boolean not null default false,
  add column if not exists ref_url text,
  add column if not exists ref_title text,
  add column if not exists ref_checked date,
  add column if not exists procedure_note text,
  add column if not exists exclude_assessment boolean not null default false,
  add column if not exists approved_at timestamptz,
  add column if not exists approved_by uuid;
create unique index if not exists cms_rw_questions_code_uq on public.cms_rw_questions (code) where code is not null;

insert into public.cms_rw_categories (code, name, sort, practical, use) values
  ('H', '{"en":"Medication & Special Needs Care","zh":"用药与特殊需要照护","ms":"Penjagaan Ubat & Keperluan Khas"}', 8, '[]', 'practice'),
  ('I', '{"en":"Child Behaviour & Emotional Development","zh":"儿童行为与情绪发展","ms":"Tingkah Laku & Perkembangan Emosi Kanak-kanak"}', 9, '[]', 'practice'),
  ('J', '{"en":"Security, Data Privacy & Confidentiality","zh":"安全、资料隐私与保密","ms":"Keselamatan, Privasi Data & Kerahsiaan"}', 10, '[]', 'practice'),
  ('K', '{"en":"Incident Reporting & Crisis Management","zh":"事故报告与危机管理","ms":"Pelaporan Insiden & Pengurusan Krisis"}', 11, '[]', 'practice'),
  ('L', '{"en":"Professional Ethics & MyEden L.O.V.E.S.","zh":"职业道德与 MyEden L.O.V.E.S.","ms":"Etika Profesional & MyEden L.O.V.E.S."}', 12, '[]', 'practice')
on conflict (code) do nothing;

-- which questions may be drawn
create or replace function private.cms_rw_q_ok(q public.cms_rw_questions, p_kind text) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select q.retired_at is null and q.approved_at is not null and exists (select 1 from public.cms_rw_categories c where c.code = q.category
    and case when p_kind = 'assessment' then c.use = 'assessment' and not q.exclude_assessment else c.use in ('assessment', 'practice') end) $$;

-- mastery: only questions that count for assessments (A–G by default: 350 when all approved)
create or replace function private.cms_rw_mastery(p_person uuid) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  with q as (select id from public.cms_rw_questions x where private.cms_rw_q_ok(x, 'assessment')),
  last as (select distinct on (a.question_id) a.question_id, a.correct from public.cms_rw_answers a join q on q.id = a.question_id
           where a.person_id = p_person order by a.question_id, a.answered_at desc)
  select jsonb_build_object('total', (select count(*) from q), 'answered', (select count(*) from last), 'correct', (select count(*) from last where correct),
    'pct', case when (select count(*) from q) > 0 and (select count(*) from last) = (select count(*) from q)
      then round(100.0 * (select count(*) from last where correct) / (select count(*) from q), 1) end,
    'progress', case when (select count(*) from q) > 0 then round(100.0 * (select count(*) from last where correct) / (select count(*) from q), 1) else 0 end);
$$;

-- practice in practice-only categories (H–L by default) over the 12 months to p_to: evidence for the Personal Development Award
create or replace function private.cms_rw_pd_practice(p_person uuid, p_to date) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object('answers', count(*), 'right', count(*) filter (where a.correct),
    'questions', count(distinct a.question_id), 'pct', round(100.0 * count(*) filter (where a.correct) / nullif(count(*), 0)))
  from public.cms_rw_answers a join public.cms_rw_attempts t on t.id = a.attempt_id and t.kind = 'practice'
  join public.cms_rw_questions q on q.id = a.question_id join public.cms_rw_categories c on c.code = q.category and c.use = 'practice'
  where a.person_id = p_person and a.answered_at::date between (p_to - interval '12 months')::date and p_to $$;

create or replace function private.cms_rw_award_elig(p_code text, p_person uuid, p_to date) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  with a as (select * from public.cms_rw_awards where code = p_code), m as (select * from public.employee_master where id = p_person),
  sv as (select (p_to - coalesce(m.original_group_join_date, m.start_date)) d from m)
  select jsonb_build_object('ok', coalesce(array_length(x.r, 1), 0) = 0, 'reasons', to_jsonb(coalesce(x.r, '{}')), 'service_days', (select d from sv))
    || case when p_code = 'PERSONAL_DEV' then jsonb_build_object('practice', private.cms_rw_pd_practice(p_person, p_to)) else '{}'::jsonb end
  from (select array_remove(array[
    case when not a.allow_probation and coalesce(m.confirmation_status, '') <> 'confirmed' then 'On probation' end,
    case when not a.allow_part_time and m.employment_type ~* 'part' then 'Part time' end,
    case when m.employment_type ~* 'temporary|intern|short-term' then 'Temporary / intern' end,
    case when m.resignation_letter_date is not null and m.resignation_letter_date <= p_to then 'Resignation letter dated ' || to_char(m.resignation_letter_date, 'DD Mon YYYY') end,
    case when a.code = 'RISING_STAR' and (m.confirmation_date is null or m.confirmation_date < (p_to - interval '18 months')::date) then 'Not confirmed within the last 18 months' end,
    case when a.code = 'LONG_SERVICE' and coalesce((select d from sv), 0) < 2190 then 'Less than 6 years of service' end], null) r from a, m) x $$;

create or replace function public.cms_rw_start(p_kind text, p_enrol uuid, p_lang text, p_category text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('certs'); s jsonb := private.cms_rw_set(); e public.cms_rw_enrolments; p public.cms_rw_periods; a public.cms_rw_attempts;
  n int := coalesce((s->>'questions')::int, 20); own int := coalesce((s->>'own')::int, 10); v_lang text := case when p_lang in ('en', 'zh', 'ms') then p_lang else 'en' end;
  ids uuid[] := '{}'; its jsonb := '[]'::jsonb; r record; t date := private.cms_rw_today();
begin
  if p_kind not in ('assessment', 'practice') then raise exception 'Unknown kind.'; end if;
  if p_kind = 'assessment' then
    select * into e from public.cms_rw_enrolments where id = p_enrol and person_id = v;
    if e.id is null or e.status <> 'active' then raise exception 'This certificate is not active.'; end if;
    perform private.cms_rw_sync(e.id);
    select * into p from public.cms_rw_periods where enrolment_id = e.id order by period_start desc limit 1;
    if p.id is null or p.status <> 'open' then raise exception 'There is no assessment open for this certificate now.'; end if;
    if t < p.opens_on then raise exception 'The assessment for this period opens on %.', to_char(p.opens_on, 'DD Mon YYYY'); end if;
    select * into a from public.cms_rw_attempts where person_id = v and period_id = p.id and submitted_at is null and started_at > now() - interval '24 hours' order by started_at desc limit 1;
  else
    if p_category is not null and not exists (select 1 from public.cms_rw_categories where code = p_category and use in ('assessment', 'practice')) then raise exception 'This category is not open for practice.'; end if;
    select * into a from public.cms_rw_attempts where person_id = v and kind = 'practice' and submitted_at is null and category is not distinct from p_category and started_at > now() - interval '24 hours' order by started_at desc limit 1;
  end if;
  if a.id is not null then
    if a.lang <> v_lang then update public.cms_rw_attempts set lang = v_lang where id = a.id returning * into a; end if;
    return private.cms_rw_attempt_json(a);
  end if;
  if p_kind = 'assessment' then
    select coalesce(array_agg(id), '{}') into ids from (select id from public.cms_rw_questions x where private.cms_rw_q_ok(x, 'assessment') and category = e.category order by random() limit own) x;
    ids := ids || coalesce((select array_agg(id) from (select id from public.cms_rw_questions x where private.cms_rw_q_ok(x, 'assessment') and category <> e.category order by random() limit greatest(n - cardinality(ids), 0)) y), '{}');
    if cardinality(ids) < n then ids := ids || coalesce((select array_agg(id) from (select id from public.cms_rw_questions x where private.cms_rw_q_ok(x, 'assessment') and id <> all(ids) order by random() limit n - cardinality(ids)) z), '{}'); end if;
  else
    select coalesce(array_agg(id), '{}') into ids from (select id from public.cms_rw_questions x where private.cms_rw_q_ok(x, 'practice') and (p_category is null or category = p_category) order by random() limit n) x;
  end if;
  if cardinality(ids) = 0 then raise exception 'There are no approved questions here yet.'; end if;
  for r in select q.id, jsonb_array_length(q.options) k from unnest(ids) with ordinality u(id, o) join public.cms_rw_questions q on q.id = u.id order by random() loop
    its := its || jsonb_build_array(jsonb_build_object('q', r.id, 'o', (select jsonb_agg(g order by random()) from generate_series(0, r.k - 1) g)));
  end loop;
  insert into public.cms_rw_attempts (person_id, enrolment_id, period_id, kind, lang, category, items, total, pass_pct)
  values (v, e.id, p.id, p_kind, v_lang, case when p_kind = 'practice' then p_category else e.category end, its, jsonb_array_length(its), coalesce((s->>'pass_pct')::numeric, 80))
  returning * into a;
  return private.cms_rw_attempt_json(a);
end $$;

-- review shows the reading link next to the video
create or replace function private.cms_rw_review_json(a public.cms_rw_attempts) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object('id', a.id, 'kind', a.kind, 'lang', a.lang, 'category', a.category, 'score', a.score, 'total', a.total, 'pass_pct', a.pass_pct, 'passed', a.passed,
    'started_at', a.started_at, 'submitted_at', a.submitted_at, 'type', (select type_code from public.cms_rw_enrolments where id = a.enrolment_id),
    'items', coalesce((select jsonb_agg(jsonb_build_object('n', it.n, 'cat', q.category, 'q', private.cms_rw_txt(q.q, a.lang), 'video', q.video_url, 'ref', q.ref_url, 'ref_title', q.ref_title,
        'chosen', a.answers->((it.n - 1)::int), 'right', (select (o.k - 1) from jsonb_array_elements_text(it.j->'o') with ordinality o(v, k) where o.v::int = q.correct),
        'o', (select jsonb_agg(jsonb_build_object('t', private.cms_rw_txt(q.options->(o.v::int)->'t', a.lang), 'why', private.cms_rw_txt(q.options->(o.v::int)->'why', a.lang),
                'ok', o.v::int = q.correct) order by o.k) from jsonb_array_elements_text(it.j->'o') with ordinality o(v, k)))
      order by it.n) from jsonb_array_elements(a.items) with ordinality it(j, n) join public.cms_rw_questions q on q.id = (it.j->>'q')::uuid), '[]'::jsonb)) $$;

create or replace function private.cms_rw_cat_json(c public.cms_rw_categories) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object('code', c.code, 'name', c.name, 'practical', c.practical, 'use', c.use,
    'count', (select count(*) from public.cms_rw_questions x where x.category = c.code and private.cms_rw_q_ok(x, case when c.use = 'assessment' then 'assessment' else 'practice' end)),
    'practice_count', (select count(*) from public.cms_rw_questions x where x.category = c.code and private.cms_rw_q_ok(x, 'practice')),
    'assess_count', (select count(*) from public.cms_rw_questions q where q.category = c.code and q.retired_at is null and q.approved_at is not null and not q.exclude_assessment),
    'unapproved', (select count(*) from public.cms_rw_questions q where q.category = c.code and q.retired_at is null and q.approved_at is null),
    'all', (select count(*) from public.cms_rw_questions q where q.category = c.code and q.retired_at is null)) $$;

create or replace function public.cms_rw_my() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := private.cms_self_require('certs'); r record; s jsonb := private.cms_rw_set();
begin
  for r in select id from public.cms_rw_enrolments where person_id = v and status = 'active' loop perform private.cms_rw_sync(r.id); end loop;
  return jsonb_build_object('today', private.cms_rw_today(), 'name', private.cms_rw_name(v), 'mastery', private.cms_rw_mastery(v),
    'settings', jsonb_build_object('periods', s->'periods', 'open_days', s->'open_days', 'pass_pct', s->'pass_pct', 'questions', s->'questions', 'amount', s->'amount', 'allowance_from', s->'allowance_from', 'practical_months', s->'practical_months'),
    'categories', coalesce((select jsonb_agg(jsonb_build_object('code', c.code, 'name', c.name, 'use', c.use,
        'count', (select count(*) from public.cms_rw_questions x where x.category = c.code and private.cms_rw_q_ok(x, 'practice'))) order by c.sort)
      from public.cms_rw_categories c where c.use <> 'off'), '[]'::jsonb),
    'enrolments', coalesce((select jsonb_agg(private.cms_rw_enrol_json(e) order by e.created_at desc) from public.cms_rw_enrolments e where e.person_id = v and e.status in ('awaiting_ack', 'active', 'ended')), '[]'::jsonb),
    'attempts', coalesce((select jsonb_agg(to_jsonb(x) order by x.started_at desc) from (select a.id, a.kind, a.lang, a.category, a.score, a.total, a.passed, a.started_at, a.submitted_at,
        (select type_code from public.cms_rw_enrolments where id = a.enrolment_id) type from public.cms_rw_attempts a where a.person_id = v order by a.started_at desc limit 30) x), '[]'::jsonb),
    'grants', coalesce((select jsonb_agg(to_jsonb(x) order by x.from_month) from (select kind, from_month, to_month, amount, reason from public.cms_rw_grants
        where person_id = v and revoked_at is null and to_month >= date_trunc('month', private.cms_rw_today())) x), '[]'::jsonb),
    'practicals', coalesce((select jsonb_agg(to_jsonb(x)) from (select distinct on (category) category, done_on, passed, assessor_name,
        (done_on + make_interval(months => coalesce((s->>'practical_months')::int, 6)))::date due_on from public.cms_rw_practicals where person_id = v and retired_at is null order by category, done_on desc) x), '[]'::jsonb));
end $$;

create or replace function public.cms_rw_questions() returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  perform private.cms_require('rewards', 'V');
  return coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'code', q.code, 'category', q.category, 'q', q.q, 'options', q.options, 'correct', q.correct, 'video_url', q.video_url, 'video_search', q.video_search,
    'level', q.level, 'critical', q.critical, 'ref_url', q.ref_url, 'ref_title', q.ref_title, 'ref_checked', q.ref_checked, 'procedure_note', q.procedure_note,
    'exclude_assessment', q.exclude_assessment, 'approved', q.approved_at is not null, 'approved_at', q.approved_at, 'approved_by', private.cms_user_name(q.approved_by),
    'retired', q.retired_at is not null, 'answered', (select count(*) from public.cms_rw_answers a where a.question_id = q.id),
    'right_pct', (select round(100.0 * count(*) filter (where a.correct) / nullif(count(*), 0)) from public.cms_rw_answers a where a.question_id = q.id)) order by q.category, q.sort, q.created_at) from public.cms_rw_questions q), '[]'::jsonb);
end $$;

-- admin categories now carry use and counts
do $$ declare d text; begin
  select pg_get_functiondef('public.cms_rw_admin()'::regprocedure) into d;
  if position('private.cms_rw_cat_json(c)' in d) = 0 then
    d := replace(d, $x$jsonb_build_object('code', code, 'name', name, 'practical', practical, 'count', (select count(*) from public.cms_rw_questions q where q.category = c.code and q.retired_at is null))$x$, 'private.cms_rw_cat_json(c)');
    if position('private.cms_rw_cat_json(c)' in d) = 0 then raise exception 'cms_rw_admin: categories block not found'; end if;
    execute d;
  end if;
end $$;

create or replace function public.cms_rw_question_save(p jsonb) returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := nullif(p->>'id', '')::uuid; o jsonb := p->'options'; i int; old public.cms_rw_questions;
begin
  perform private.cms_require('rewards', 'E');
  if not exists (select 1 from public.cms_rw_categories where code = p->>'category') then raise exception 'Choose the category.'; end if;
  if length(btrim(coalesce(p->'q'->>'en', ''))) < 5 then raise exception 'Give the question in English.'; end if;
  if jsonb_typeof(o) <> 'array' or jsonb_array_length(o) <> 3 then raise exception 'Give 3 answers.'; end if;
  for i in 0..2 loop
    if length(btrim(coalesce(o->i->'t'->>'en', ''))) = 0 then raise exception 'Answer % needs English text.', chr(65 + i); end if;
  end loop;
  if coalesce((p->>'correct')::int, -1) not between 0 and 2 then raise exception 'Mark the correct answer.'; end if;
  if nullif(btrim(coalesce(p->>'video_url', '')), '') is not null and p->>'video_url' !~* '^https://' then raise exception 'The video link must start with https://'; end if;
  if nullif(btrim(coalesce(p->>'ref_url', '')), '') is not null and p->>'ref_url' !~* '^https://' then raise exception 'The reading link must start with https://'; end if;
  if v is null then
    insert into public.cms_rw_questions (category, q, options, correct, video_url, video_search, ref_url, ref_title, ref_checked, procedure_note, level, critical, exclude_assessment, sort, updated_by, approved_at, approved_by)
    values (p->>'category', p->'q', o, (p->>'correct')::int, nullif(btrim(coalesce(p->>'video_url', '')), ''), nullif(btrim(coalesce(p->>'video_search', '')), ''),
      nullif(btrim(coalesce(p->>'ref_url', '')), ''), nullif(btrim(coalesce(p->>'ref_title', '')), ''), case when nullif(btrim(coalesce(p->>'ref_url', '')), '') is not null then private.cms_rw_today() end,
      nullif(btrim(coalesce(p->>'procedure_note', '')), ''), nullif(p->>'level', ''), coalesce((p->>'critical')::boolean, false), coalesce((p->>'exclude_assessment')::boolean, false),
      coalesce((select max(sort) from public.cms_rw_questions where category = p->>'category'), 0) + 1, auth.uid(),
      case when coalesce((p->>'approved')::boolean, true) then now() end, case when coalesce((p->>'approved')::boolean, true) then auth.uid() end) returning id into v;
  else
    select * into old from public.cms_rw_questions where id = v;
    if old.id is null then raise exception 'Question not found.'; end if;
    update public.cms_rw_questions set category = p->>'category', q = p->'q', options = o, correct = (p->>'correct')::int,
      video_url = nullif(btrim(coalesce(p->>'video_url', '')), ''), video_search = nullif(btrim(coalesce(p->>'video_search', '')), ''),
      ref_url = case when p ? 'ref_url' then nullif(btrim(coalesce(p->>'ref_url', '')), '') else ref_url end,
      ref_title = case when p ? 'ref_title' then nullif(btrim(coalesce(p->>'ref_title', '')), '') else ref_title end,
      ref_checked = case when p ? 'ref_url' and nullif(btrim(coalesce(p->>'ref_url', '')), '') is distinct from old.ref_url then case when nullif(btrim(coalesce(p->>'ref_url', '')), '') is not null then private.cms_rw_today() end else ref_checked end,
      procedure_note = case when p ? 'procedure_note' then nullif(btrim(coalesce(p->>'procedure_note', '')), '') else procedure_note end,
      level = case when p ? 'level' then nullif(p->>'level', '') else level end, critical = coalesce((p->>'critical')::boolean, critical),
      exclude_assessment = coalesce((p->>'exclude_assessment')::boolean, exclude_assessment),
      updated_by = auth.uid(), updated_at = now() where id = v;
  end if;
  perform private.cms_log('rewards.question', 'cms_rw_questions', v::text, null, 'Question ' || case when old.id is not null then 'saved' else 'added' end || ': ' || left(p->'q'->>'en', 80), '{}'::jsonb);
  return v;
end $$;

-- approve / unapprove questions (one, several, or a whole category)
create or replace function public.cms_rw_question_approve(p_ids uuid[], p_category text, p_approve boolean) returns int language plpgsql security definer set search_path = public, pg_temp as $$
declare n int;
begin
  perform private.cms_require('rewards', 'E');
  if coalesce(cardinality(p_ids), 0) = 0 and p_category is null then raise exception 'Choose the questions.'; end if;
  update public.cms_rw_questions set approved_at = case when p_approve then now() end, approved_by = case when p_approve then auth.uid() end, updated_at = now()
  where retired_at is null and (approved_at is not null) <> p_approve
    and ((p_ids is not null and id = any(p_ids)) or (p_category is not null and p_ids is null and category = p_category));
  get diagnostics n = row_count;
  perform private.cms_log('rewards.question_approve', 'cms_rw_questions', coalesce(p_category, case when cardinality(p_ids) = 1 then p_ids[1]::text end), null,
    n || ' question(s) ' || case when p_approve then 'approved' else 'set back to not approved' end || coalesce(' in category ' || p_category, ''),
    jsonb_build_object('ids', to_jsonb(p_ids), 'category', p_category, 'approve', p_approve));
  return n;
end $$;

create or replace function public.cms_rw_question_exclude(p_id uuid, p_exclude boolean) returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform private.cms_require('rewards', 'E');
  update public.cms_rw_questions set exclude_assessment = p_exclude, updated_by = auth.uid(), updated_at = now() where id = p_id;
  if not found then raise exception 'Question not found.'; end if;
  perform private.cms_log('rewards.question', 'cms_rw_questions', p_id::text, null, 'Question ' || case when p_exclude then 'excluded from assessments (practice only)' else 'included in assessments again' end, '{}'::jsonb);
end $$;

-- category use: assessment and practice / practice only / off. Assessments need enough approved questions first.
create or replace function public.cms_rw_category_use(p_code text, p_use text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare c public.cms_rw_categories; s jsonb := private.cms_rw_set(); have int; need int := greatest(coalesce((s->>'own')::int, 10), 1);
begin
  perform private.cms_rw_need_boss();
  if p_use not in ('assessment', 'practice', 'off') then raise exception 'Unknown setting.'; end if;
  select * into c from public.cms_rw_categories where code = p_code;
  if c.code is null then raise exception 'Unknown category.'; end if;
  if p_use = 'assessment' then
    select count(*) into have from public.cms_rw_questions q where q.category = p_code and q.retired_at is null and q.approved_at is not null and not q.exclude_assessment;
    if have < need then raise exception 'Category % has % approved assessment question(s); at least % are needed (the number drawn from a certificate''s own category). Approve more questions first.', p_code, have, need; end if;
  end if;
  if p_use <> 'assessment' and exists (select 1 from public.cms_rw_cert_rules r where r.category = p_code and r.eligible) then
    raise exception 'Category % is the own category of a certificate that earns the allowance. Change that certificate rule first.', p_code;
  end if;
  update public.cms_rw_categories set use = p_use where code = p_code;
  perform private.cms_log('rewards.category_use', 'cms_rw_categories', p_code, null, 'Category ' || p_code || ': ' ||
    case p_use when 'assessment' then 'assessment and practice' when 'practice' then 'practice only' else 'off' end, jsonb_build_object('before', c.use, 'after', p_use));
  return private.cms_rw_cat_json((select x from public.cms_rw_categories x where code = p_code));
end $$;

create or replace function public.cms_rw_category_practical(p_code text, p_list jsonb) returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare old jsonb;
begin
  perform private.cms_require('rewards', 'E');
  if jsonb_typeof(p_list) <> 'array' then raise exception 'Give a list.'; end if;
  select practical into old from public.cms_rw_categories where code = p_code;
  if not found then raise exception 'Unknown category.'; end if;
  update public.cms_rw_categories set practical = (select coalesce(jsonb_agg(btrim(x)), '[]'::jsonb) from jsonb_array_elements_text(p_list) x where btrim(x) <> '') where code = p_code;
  perform private.cms_log('rewards.category_practical', 'cms_rw_categories', p_code, null, 'Practical checks for category ' || p_code || ' updated', jsonb_build_object('before', old, 'after', p_list));
end $$;

create or replace function public.cms_rw_question_import(p jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare it jsonb; added int := 0; skipped int := 0; bad int := 0; i int; ok boolean;
begin
  perform private.cms_require('rewards', 'E');
  if jsonb_typeof(p) <> 'array' or jsonb_array_length(p) = 0 then raise exception 'The file has no questions.'; end if;
  if jsonb_array_length(p) > 1000 then raise exception 'At most 1000 questions in one file.'; end if;
  for it in select value from jsonb_array_elements(p) loop
    ok := jsonb_typeof(it) = 'object' and exists (select 1 from public.cms_rw_categories where code = it->>'c') and length(btrim(coalesce(it->'q'->>'en', ''))) >= 5
      and jsonb_typeof(it->'o') = 'array' and jsonb_array_length(it->'o') = 3 and coalesce((it->>'k')::int, -1) between 0 and 2;
    if ok then for i in 0..2 loop if length(btrim(coalesce(it->'o'->i->'t'->>'en', ''))) = 0 then ok := false; end if; end loop; end if;
    if not ok then bad := bad + 1; continue; end if;
    if exists (select 1 from public.cms_rw_questions where (nullif(it->>'id', '') is not null and code = it->>'id')
        or (category = it->>'c' and lower(btrim(q->>'en')) = lower(btrim(it->'q'->>'en')))) then skipped := skipped + 1; continue; end if;
    insert into public.cms_rw_questions (code, category, q, options, correct, video_url, video_search, ref_url, ref_title, ref_checked, procedure_note, level, critical, sort, updated_by)
    values (nullif(it->>'id', ''), it->>'c', it->'q', it->'o', (it->>'k')::int, case when it->>'url' ~* '^https://' then it->>'url' end, nullif(btrim(coalesce(it->>'v', '')), ''),
      case when it->>'ref_url' ~* '^https://' then it->>'ref_url' end, nullif(btrim(coalesce(it->>'ref_title', '')), ''),
      case when it->>'ref_checked' ~ '^\d{4}-\d{2}-\d{2}$' then (it->>'ref_checked')::date end, nullif(btrim(coalesce(it->>'procedure', '')), ''),
      nullif(it->>'level', ''), coalesce((it->>'critical')::boolean, false),
      coalesce((select max(sort) from public.cms_rw_questions where category = it->>'c'), 0) + 1, auth.uid());
    added := added + 1;
  end loop;
  perform private.cms_log('rewards.question_import', 'cms_rw_questions', null, null, 'Question bank import: ' || added || ' added (not yet approved), ' || skipped || ' already there, ' || bad || ' not valid', '{}'::jsonb);
  return jsonb_build_object('added', added, 'skipped', skipped, 'bad', bad);
end $$;

revoke all on function private.cms_rw_q_ok(public.cms_rw_questions, text), private.cms_rw_pd_practice(uuid, date), private.cms_rw_cat_json(public.cms_rw_categories) from public, anon, authenticated;
revoke all on function public.cms_rw_question_approve(uuid[], text, boolean), public.cms_rw_question_exclude(uuid, boolean), public.cms_rw_category_use(text, text), public.cms_rw_category_practical(text, jsonb) from public, anon;
grant execute on function public.cms_rw_question_approve(uuid[], text, boolean), public.cms_rw_question_exclude(uuid, boolean), public.cms_rw_category_use(text, text), public.cms_rw_category_practical(text, jsonb) to authenticated;
