-- MyEden Group CMS V1.0 · v2026.12.01 · SCF approval, Return for changes, claimant person link (CLC 1 Dec 2026)
-- 1. SCF needs approval again (Finance, Admin, Director; Approver role removed from SCF). Unpaid SCF claims wait for approval.
-- 2. "Return for changes" (with reason) for SCF, OTCF, MTCF and TEC (CMS TEC): the claim goes back to the claimant as a draft,
--    they correct it in the CMS and send it again. Revision columns added to OTCF, MTCF and TEC.
-- 3. Every claim form stores the claimant's Employee Master person (person_id). New claims: set by the CMS from the person the claim
--    is for, or (claims from the form apps) by a trigger: name match, else the submitting login's linked person. Names shown from the
--    Employee Master; the name typed on the form is kept as it was. Existing claims are linked by a separate, confirmed backfill.
-- Safe to run again.

-- 1 ── SCF approval on; roles
update public.meg_forms_workflow_config set requires_approval = true, updated_at = now() where form_code = 'scf' and not requires_approval;
update public.cms_role_permissions set actions = 'VEA' where role_code = 'finance' and module_code = 'scf' and actions = 'VE';
update public.cms_role_permissions set actions = 'V' where role_code = 'approver' and module_code = 'scf' and actions = 'VA';

-- 2 ── revision columns (SCF already has them; TEC V1 is read-only history)
do $$ declare t text; begin
  foreach t in array array['otcf_submissions', 'mtcf_submissions', 'tec_v2_submissions'] loop
    execute format('alter table public.%I add column if not exists revision_required boolean not null default false,
      add column if not exists revision_reason text, add column if not exists revision_returned_at timestamptz,
      add column if not exists revision_returned_by uuid, add column if not exists revision_returned_by_name text,
      add column if not exists revision_count integer not null default 0, add column if not exists revision_last_resubmitted_at timestamptz', t);
  end loop;
end $$;

-- 3 ── person_id on every claim table (OTCF already has it)
do $$ declare t text; begin
  foreach t in array array['scf_submissions', 'mtcf_submissions', 'tec_submissions', 'tec_v2_submissions', 'prfaf_submissions', 'otcf_submissions'] loop
    execute format('alter table public.%I add column if not exists person_id uuid', t);
    execute format('create index if not exists %I on public.%I (person_id)', t || '_person_idx', t);
  end loop;
end $$;

-- the person a claim belongs to: the stored person_id, else (older claims) the name match as before
create or replace function private.cms_claim_pid(j jsonb) returns table(id uuid, employee_id text, name text) language sql stable security definer set search_path = public, pg_temp as $$
  select em.id, em.employee_id::text, em.employee_name from public.employee_master em where em.id = nullif(j->>'person_id', '')::uuid
  union all
  select x.id, x.employee_id, (select e.employee_name from public.employee_master e where e.id = x.id)
    from private.cms_claim_person(coalesce(nullif(j->>'claimed_by', ''), nullif(j->>'claimant_name', ''), nullif(j->>'emp_name', ''), nullif(j->>'teacher_name', ''), nullif(j->>'submitted_by_name', ''))) x
   where nullif(j->>'person_id', '') is null
  limit 1 $$;

-- proposed person for a claim row (insert trigger and backfill): name match; the submitting login's linked person only when the form has no name or an email
create or replace function private.cms_claim_guess_person(j jsonb) returns uuid language plpgsql stable security definer set search_path = public, pg_temp as $$
declare nm text := coalesce(nullif(btrim(j->>'claimed_by'), ''), nullif(btrim(j->>'claimant_name'), ''), nullif(btrim(j->>'emp_name'), ''),
                            nullif(btrim(j->>'teacher_name'), ''), nullif(btrim(j->>'submitted_by_name'), ''));
        v_by text := coalesce(nullif(j->>'submitted_by', ''), nullif(j->>'requested_by_user_id', '')); v uuid;
begin
  if nm is not null then select x.id into v from private.cms_claim_person(nm) x; end if;
  if v is null and v_by is not null and (nm is null or position('@' in nm) > 0) then  -- a login may have claimed for someone else
    select ul.employee_master_id into v from public.cms_user_links ul where ul.user_id::text = v_by limit 1;
  end if;
  return v;
end $$;

create or replace function private.cms_claim_set_person() returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if new.person_id is null then new.person_id := private.cms_claim_guess_person(to_jsonb(new)); end if;
  return new;
end $$;

do $$ declare t text; begin
  foreach t in array array['scf_submissions', 'mtcf_submissions', 'tec_submissions', 'tec_v2_submissions', 'prfaf_submissions', 'otcf_submissions'] loop
    execute format('drop trigger if exists cms_claim_person_trg on public.%I', t);
    execute format('create trigger cms_claim_person_trg before insert on public.%I for each row execute function private.cms_claim_set_person()', t);
  end loop;
end $$;

-- linking a name to a person (People › claimant matching) also links the claims under that name that have no person yet
create or replace function public.cms_claimant_match(p_name text, p_person uuid) returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare t text; n int := 0; k int;
begin
  if not (public.cms_is_super_admin() or public.cms_can('people.link', 'V')) then raise exception 'You do not have access to this.'; end if;
  if private.cms_norm_name(p_name) is null then raise exception 'No name to match.'; end if;
  if p_person is null then
    delete from public.cms_claimant_aliases where name_norm = private.cms_norm_name(p_name);
    return;
  end if;
  if not exists (select 1 from public.employee_master where id = p_person) then raise exception 'Person not found.'; end if;
  insert into public.cms_claimant_aliases (name_norm, name_seen, person_id, created_by, created_by_name)
  values (private.cms_norm_name(p_name), btrim(p_name), p_person, auth.uid(), private.cms_user_name(auth.uid()))
  on conflict (name_norm) do update set person_id = excluded.person_id, name_seen = excluded.name_seen, created_by = excluded.created_by,
    created_by_name = excluded.created_by_name, created_at = now();
  foreach t in array array['scf_submissions', 'mtcf_submissions', 'tec_submissions', 'tec_v2_submissions', 'prfaf_submissions', 'otcf_submissions'] loop
    execute format($q$update public.%I x set person_id = $1 where x.person_id is null and private.cms_norm_name(coalesce(nullif(to_jsonb(x)->>'claimed_by', ''),
      nullif(to_jsonb(x)->>'claimant_name', ''), nullif(to_jsonb(x)->>'emp_name', ''), nullif(to_jsonb(x)->>'teacher_name', ''), nullif(to_jsonb(x)->>'submitted_by_name', ''))) = private.cms_norm_name($2)$q$, t)
      using p_person, p_name;
    get diagnostics k = row_count; n := n + k;
  end loop;
  insert into public.employee_events (employee_id_ref, event_type, note, payload, changed_by)
  values (p_person, 'claimant_name_matched', 'Claims under the name "' || btrim(p_name) || '" linked to this person', jsonb_build_object('name', btrim(p_name), 'claims_linked', n), auth.uid());
end $$;

-- 4 ── lists, claim view and My Claims read the stored person; returned claims stay visible in the lists
do $m$ declare d text; begin
  select pg_get_functiondef('public.cms_claims(text)'::regprocedure) into d;
  if position('cms_claim_pid' in d) = 0 then
    d := replace(d, $o$select * into per from private.cms_claim_person(v_claimant);$o$, $n$select * into per from private.cms_claim_pid(j);$n$);
    d := replace(d, $o$claimant_name := v_claimant;$o$, $n$claimant_name := coalesce(per.name, v_claimant);$n$);
    d := replace(d, $o$if v_status = 'draft' then continue; end if;$o$, $n$if v_status = 'draft' and lower(coalesce(j->>'revision_required', 'false')) <> 'true' then continue; end if;$n$);
    d := replace(d, $o$stage := case
        when v_status = 'disapproved' then 'disapproved'$o$, $n$stage := case
        when v_status = 'draft' then 'returned'
        when v_status = 'disapproved' then 'disapproved'$n$);
    d := replace(d, $o$display_status := case stage when 'disapproved' then 'Disapproved'$o$, $n$display_status := case stage when 'returned' then 'Returned for changes' when 'disapproved' then 'Disapproved'$n$);
    if position('cms_claim_pid(j)' in d) = 0 or position('per.name, v_claimant' in d) = 0 or position('''returned''' in d) = 0 or position('Returned for changes' in d) = 0
       or position('revision_required' in d) = 0 then raise exception 'cms_claims has changed; not patched'; end if;
    execute d;
  end if;

  select pg_get_functiondef('public.cms_claim(text,text)'::regprocedure) into d;
  if position('cms_claim_pid' in d) = 0 then
    d := replace(d, $o$select * into per from private.cms_claim_person(coalesce(j->>'claimed_by', j->>'claimant_name', j->>'emp_name', j->>'teacher_name', j->>'submitted_by_name'));$o$,
                    $n$select * into per from private.cms_claim_pid(j);$n$);
    d := replace(d, $o$jsonb_build_object('id', per.id, 'employee_id', per.employee_id)$o$, $n$jsonb_build_object('id', per.id, 'employee_id', per.employee_id, 'name', per.name)$n$);
    d := replace(d, $o$'can_approve', public.cms_can(v_mod, 'A', v_company),$o$,
                    $n$'can_approve', public.cms_can(v_mod, 'A', v_company), 'can_return', lower(p_form) in ('scf', 'otcf', 'mtcf', 'tec-v2'),$n$);
    if position('cms_claim_pid(j)' in d) = 0 or position('per.name)' in d) = 0 or position('can_return' in d) = 0 then raise exception 'cms_claim has changed; not patched'; end if;
    execute d;
  end if;

  select pg_get_functiondef('public.cms_my_claims()'::regprocedure) into d;
  if position('cms_claim_pid' in d) = 0 then
    d := replace(d, $o$select * into per from private.cms_claim_person(v_claimant);$o$, $n$select * into per from private.cms_claim_pid(j);$n$);
    if position('cms_claim_pid(j)' in d) = 0 then raise exception 'cms_my_claims has changed; not patched'; end if;
    execute d;
  end if;
end $m$;

-- 5 ── CMS claim forms store the person the claim is for (tutors: none), and a resent returned claim clears the return flag
do $m$ declare r record; d text; ins text; begin
  for r in select * from (values ('cms_scf_save', 'scf_submissions', '(w->>''id'')::uuid'), ('cms_otcf_save', 'otcf_submissions', '(w->>''id'')::uuid'),
      ('cms_mtcf_save', 'mtcf_submissions', '(w->>''id'')::uuid'), ('cms_tec_save', 'tec_v2_submissions', 'case when w->>''kind'' = ''staff'' then (w->>''id'')::uuid end')) x(fn, tbl, pid) loop
    select pg_get_functiondef(format('public.%I(uuid,jsonb,boolean)', r.fn)::regprocedure) into d;
    if position('-- cms person link' in d) > 0 then continue; end if;
    ins := format(E'\n  -- cms person link\n  update public.%I set person_id = %s where id = s.id and person_id is distinct from %s;\n'
      || E'  if p_submit then update public.%I set revision_required = false, revision_last_resubmitted_at = case when revision_required then now() else revision_last_resubmitted_at end where id = s.id and revision_required; end if;',
      r.tbl, r.pid, r.pid, r.tbl);
    if (select count(*) from regexp_matches(d, E'\n  return jsonb_build_object\\(''id'', s\\.id', 'g')) <> 1 then raise exception '% has changed; not patched', r.fn; end if;
    d := replace(d, E'\n  return jsonb_build_object(''id'', s.id', ins || E'\n  return jsonb_build_object(''id'', s.id');
    execute d;
  end loop;
end $m$;

-- 6 ── decide: approve / disapprove / return for changes (SCF, OTCF, MTCF, TEC) and mark as done (TEC)
create or replace function public.cms_claim_decide(p_form text, p_id text, p_decision text, p_reason text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_form text := lower(coalesce(p_form, ''));
  v_dec text := lower(coalesce(p_decision, ''));
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_mod text := private.cms_claim_module(p_form);
  v_tbl text := private.cms_claim_table(p_form);
  j jsonb; v_company text; v_name text; v_now timestamptz := now(); r jsonb;
begin
  if v_form not in ('scf', 'otcf', 'mtcf', 'tec', 'tec-v2') then raise exception 'Approve % claims in its own module', upper(v_form); end if;
  if v_form in ('scf', 'otcf', 'mtcf') and v_dec not in ('approve', 'disapprove', 'return') then raise exception 'Choose approve, disapprove or return for changes'; end if;
  if v_form = 'tec' and v_dec <> 'done' then raise exception 'TEC V1 claims are marked as done'; end if;
  if v_form = 'tec-v2' and v_dec not in ('done', 'return') then raise exception 'Teacher tuition claims are marked as done or returned for changes'; end if;
  if v_dec = 'disapprove' and v_reason is null then raise exception 'Give a reason for disapproving'; end if;
  if v_dec = 'return' and v_reason is null then raise exception 'Give the reason the claim is returned (what to change)'; end if;

  j := private.cms_claim_row(v_form, p_id);
  if j is null then raise exception 'Claim not found'; end if;
  v_company := private.cms_canon(nullif(j->>'company_code', ''));
  perform private.cms_require(v_mod, 'A', v_company);
  if lower(coalesce(j->>'status', '')) <> 'submitted' then raise exception 'This claim is no longer waiting (it is %)', coalesce(j->>'status', 'unknown'); end if;
  if (j->>'submitted_by') = auth.uid()::text or (nullif(j->>'person_id', '') is not null and (j->>'person_id')::uuid = private.cms_me_person()) then
    raise exception 'You cannot decide your own claim';
  end if;
  if private.cms_needs_director(j->>'submitted_by') and not private.cms_is_director(auth.uid()) then
    raise exception 'This claim was submitted by a Super Admin or Admin, so it must be decided by the CEO / a Director' using errcode = '42501';
  end if;
  if v_form in ('tec', 'tec-v2') and not (public.is_form_approver(v_form) or public.is_form_admin(v_form)) then
    raise exception 'Your MEG-FORMS account is not an approver for %', upper(v_form) using errcode = '42501';
  end if;

  select coalesce(nullif(p.full_name, ''), u.email) into v_name from auth.users u left join public.profiles p on p.id = u.id where u.id = auth.uid();

  if v_dec = 'return' then
    execute format('update public.%I set status = ''draft'', revision_required = true, revision_reason = $1, revision_returned_at = $2, revision_returned_by = auth.uid(),
        revision_returned_by_name = $3, revision_count = coalesce(revision_count, 0) + 1 where id::text = $4 returning to_jsonb(%I.*)', v_tbl, v_tbl)
      into r using v_reason, v_now, v_name, p_id;
  elsif v_dec = 'approve' then
    execute format('update public.%I set status = ''approved'', approval_token = $1, approved_by = auth.uid(), approved_by_name = $2, approved_at = $3
        where id::text = $4 returning to_jsonb(%I.*)', v_tbl, v_tbl)
      into r using private.cms_approval_token(), v_name, v_now, p_id;
  elsif v_dec = 'disapprove' then
    execute format('update public.%I set status = ''disapproved'', disapproval_reason = $1, disapproved_by = auth.uid(), disapproved_by_name = $2, disapproved_at = $3
        %s where id::text = $4 returning to_jsonb(%I.*)', v_tbl, case when v_form = 'mtcf' then ', approved_by = auth.uid(), approved_by_name = $2, approved_at = $3' else '' end, v_tbl)
      into r using v_reason, v_name, v_now, p_id;
  else
    execute format('update public.%I set status = ''done'', done_by = auth.uid(), done_by_name = $1, done_at = $2 where id::text = $3 returning to_jsonb(%I.*)', v_tbl, v_tbl)
      into r using v_name, v_now, p_id;
  end if;

  perform private.cms_log('claim.' || v_dec, v_form, p_id, v_company,
    upper(v_form) || ' ' || coalesce(j->>'serial_no', p_id) || ': ' ||
      case v_dec when 'approve' then 'approved' when 'disapprove' then 'disapproved' when 'return' then 'returned for changes' else 'marked as done' end,
    jsonb_build_object('reason', v_reason));
  return r - 'approval_token';
end $$;

-- 7 ── SCF email info: claimant from the person, approvers, the decision and its reason
create or replace function public.cms_scf_notify_info(p_id uuid) returns jsonb language sql stable security definer set search_path = public, auth, pg_temp as $$
  select jsonb_build_object('serial_no', s.serial_no, 'status', s.status, 'total', s.total, 'company_code', s.company_code,
    'claimed_by', coalesce((select x.name from private.cms_claim_pid(to_jsonb(s)) x), s.claimed_by),
    'period', concat_ws(' ', s.period_from, case when s.period_to is distinct from s.period_from then '– ' || s.period_to end, s.period_year),
    'paid', coalesce(s.payment_confirmed, false) or exists (select 1 from public.meg_forms_finance_status f where f.form_code = 'scf' and f.submission_id = s.id::text and f.payment_done),
    'returned', s.status = 'draft' and coalesce(s.revision_required, false), 'revision_reason', s.revision_reason, 'returned_by', s.revision_returned_by_name,
    'approved_by', s.approved_by_name, 'disapproval_reason', s.disapproval_reason, 'disapproved_by', s.disapproved_by_name,
    'claimant_email', coalesce((select u.email from public.cms_user_links l join auth.users u on u.id = l.user_id
                                 where l.employee_master_id = (select x.id from private.cms_claim_pid(to_jsonb(s)) x) limit 1),
                               (select nullif(btrim(e.email), '') from public.employee_master e where e.id = (select x.id from private.cms_claim_pid(to_jsonb(s)) x)),
                               (select u.email from auth.users u where u.id = s.submitted_by)),
    'approvers', coalesce(public.cms_claim_mail_info('scf', s.id::text)->'approvers', '[]'::jsonb),
    'processors', coalesce(public.cms_claim_mail_info('scf', s.id::text)->'processors', '[]'::jsonb))
  from public.scf_submissions s where s.id = p_id and s.deleted_at is null;
$$;

revoke all on function private.cms_claim_pid(jsonb), private.cms_claim_guess_person(jsonb), private.cms_claim_set_person() from public, anon, authenticated;

select private.cms_log('claims.workflow', 'meg_forms_workflow_config', 'scf', null,
  'SCF approval switched on (Finance, Admin, Director approve; Approver role removed from SCF); Return for changes for SCF, OTCF, MTCF, TEC; claims linked to the claimant person',
  jsonb_build_object('unpaid_scf_now_waiting', (select count(*) from public.scf_submissions where deleted_at is null and status = 'submitted' and not coalesce(payment_confirmed, false))));

-- 8 ── MTCF / TEC claim readers use the stored person first
do $m$ declare d text; begin
  select pg_get_functiondef('public.cms_mtcf_get(uuid)'::regprocedure) into d;
  if position('s.person_id' in d) = 0 then
    d := replace(d, '(select id from private.cms_claim_person(s.claimant_name))', 'coalesce(s.person_id, (select id from private.cms_claim_person(s.claimant_name)))');
    if position('s.person_id' in d) = 0 then raise exception 'cms_mtcf_get changed'; end if;
    execute d;
  end if;
  select pg_get_functiondef('public.cms_tec_get(uuid)'::regprocedure) into d;
  if position('s.person_id' in d) = 0 then
    d := replace(d, '(select id from private.cms_claim_person(s.teacher_name))', 'coalesce(s.person_id, (select id from private.cms_claim_person(s.teacher_name)))');
    if position('s.person_id' in d) = 0 then raise exception 'cms_tec_get changed'; end if;
    execute d;
  end if;
end $m$;

-- 9 ── claim emails go to the claimant person's login (a claim made for someone else no longer emails only the preparer)
do $m$ declare d text; begin
  select pg_get_functiondef('public.cms_claim_mail_info(text,text)'::regprocedure) into d;
  if position('cms_claim_pid' in d) = 0 then
    d := replace(d, $o$'claimant_email', (select u.email from auth.users u where u.id::text = v_by),$o$,
      $n$'claimant_email', coalesce((select u.email from public.cms_user_links l join auth.users u on u.id = l.user_id
          where l.employee_master_id = (select x.id from private.cms_claim_pid(j) x) limit 1), (select u.email from auth.users u where u.id::text = v_by)),$n$);
    if position('cms_claim_pid' in d) = 0 then raise exception 'cms_claim_mail_info changed'; end if;
    execute d;
  end if;
end $m$;
