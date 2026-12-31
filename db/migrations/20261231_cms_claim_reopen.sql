-- Reopen an approved claim (CLC 31 Dec 2026): OTCF, SCF and MTCF.
-- Admin / Super Admin / Director / HR (never the person who approved it), with a reason, choose:
--   'waiting' = back to waiting for approval, or 'return' = return to the claimant for changes.
-- They must answer "Is it already processed for payroll / payment?": yes = refused. Even on "no" it is refused when the
-- claim is marked paid or (OTCF) its hours are already in payroll (eppd_time_entries). Nothing in payroll is changed.
-- The old approval, the answer and the old signed-PDF link are kept in cms_claim_reopens, the revision history and the audit log.

create table if not exists public.cms_claim_reopens (
  id uuid primary key default gen_random_uuid(),
  form_code text not null, submission_id text not null, serial_no text, company_code text,
  mode text not null check (mode in ('waiting', 'return')),
  reason text not null, payroll_answer boolean not null default false,
  prev_status text, prev_approved_by uuid, prev_approved_by_name text, prev_approved_at timestamptz, prev_pdf_url text,
  reopened_by uuid, reopened_by_name text, reopened_at timestamptz not null default now(),
  notified_at timestamptz
);
create index if not exists cms_claim_reopens_sub on public.cms_claim_reopens (form_code, submission_id);
alter table public.cms_claim_reopens enable row level security;
revoke all on public.cms_claim_reopens from anon, authenticated;

create or replace function private.cms_claim_can_reopen() returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from public.cms_user_roles r where r.user_id = auth.uid() and r.role_code in ('admin', 'super_admin', 'director', 'hr'))
$$;
revoke all on function private.cms_claim_can_reopen() from public, anon, authenticated;

create or replace function public.cms_claim_reopen(p_form text, p_id text, p_mode text, p_reason text, p_payroll_processed boolean)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare v_form text := lower(coalesce(p_form, '')); v_mode text := lower(coalesce(p_mode, '')); v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_tbl text; j jsonb; v_company text; v_name text; v_paid boolean := false; pr record; rid uuid; r jsonb; v_now timestamptz := now();
  has_pdf boolean;
begin
  if v_form not in ('otcf', 'scf', 'mtcf') then raise exception 'Only OTCF, SCF and MTCF approvals can be reopened.'; end if;
  if v_mode not in ('waiting', 'return') then raise exception 'Choose: back to waiting for approval, or return to the claimant for changes.'; end if;
  if v_reason is null then raise exception 'Give the reason for reopening.'; end if;
  if p_payroll_processed is null then raise exception 'Answer the payroll question first.'; end if;
  if not private.cms_claim_can_reopen() then raise exception 'Only Admin, Super Admin, Director or HR can reopen an approval.' using errcode = '42501'; end if;
  v_tbl := private.cms_claim_table(v_form);
  j := private.cms_claim_row(v_form, p_id);
  if j is null then raise exception 'Claim not found'; end if;
  v_company := private.cms_canon(nullif(j->>'company_code', ''));
  if lower(coalesce(j->>'status', '')) <> 'approved' then raise exception 'Only an approved claim can be reopened (this one is %).', coalesce(j->>'status', 'unknown'); end if;
  if (j->>'approved_by') = auth.uid()::text then raise exception 'You approved this claim, so someone else must reopen it.' using errcode = '42501'; end if;
  if p_payroll_processed then
    raise exception 'This claim has been processed for payroll, so it cannot be reopened. Correct it through payroll instead (for example an adjustment in the next month).';
  end if;
  select coalesce(f.payment_done, false) into v_paid from public.meg_forms_finance_status f where lower(f.form_code) = v_form and f.submission_id = p_id;
  if coalesce(v_paid, false) or (v_form = 'scf' and coalesce((j->>'payment_confirmed')::boolean, false)) then
    raise exception 'Payment is marked done for this claim. Undo the payment first, then reopen it.';
  end if;
  if v_form = 'otcf' then
    select count(*) n, round(sum(hours), 2) h, string_agg(distinct to_char(coalesce(pay_period, date_trunc('month', work_date)::date), 'Mon YYYY'), ', ') months
      into pr from public.eppd_time_entries where otcf_submission_id = p_id;
    if pr.n > 0 then
      raise exception 'The system found % h from this claim already in payroll (%), so it cannot be reopened. Correct it through payroll instead.', pr.h, pr.months;
    end if;
  end if;

  select coalesce(nullif(p.full_name, ''), u.email) into v_name from auth.users u left join public.profiles p on p.id = u.id where u.id = auth.uid();
  has_pdf := j ? 'pdf_url';
  insert into public.cms_claim_reopens (form_code, submission_id, serial_no, company_code, mode, reason, payroll_answer, prev_status, prev_approved_by, prev_approved_by_name, prev_approved_at, prev_pdf_url, reopened_by, reopened_by_name)
  values (v_form, p_id, j->>'serial_no', v_company, v_mode, v_reason, p_payroll_processed, j->>'status', nullif(j->>'approved_by', '')::uuid, j->>'approved_by_name', nullif(j->>'approved_at', '')::timestamptz,
          case when has_pdf then j->>'pdf_url' end, auth.uid(), v_name)
  returning id into rid;

  perform set_config('cms.claim_confirmed', 'true', true);   -- the claimant already confirmed their name when they first sent it
  if v_mode = 'waiting' then
    execute format('update public.%I set status = ''submitted'', approval_token = null, approved_by = null, approved_by_name = null, approved_at = null%s
        where id::text = $1 returning to_jsonb(%I.*)', v_tbl, case when has_pdf then ', pdf_url = null' else '' end, v_tbl)
      into r using p_id;
  else
    execute format('update public.%I set status = ''draft'', approval_token = null, approved_by = null, approved_by_name = null, approved_at = null%s,
        revision_required = true, revision_reason = $2, revision_returned_at = $3, revision_returned_by = auth.uid(), revision_returned_by_name = $4, revision_count = coalesce(revision_count, 0) + 1
        where id::text = $1 returning to_jsonb(%I.*)', v_tbl, case when has_pdf then ', pdf_url = null' else '' end, v_tbl)
      into r using p_id, v_reason, v_now, v_name;
  end if;
  insert into public.meg_forms_revision_history (form_code, submission_id, action, reason, actor_id, actor_name)
  values (v_form, p_id, case when v_mode = 'waiting' then 'approval_reopened' else 'approval_reopened_returned' end,
          format('Approval by %s on %s reopened: %s', coalesce(j->>'approved_by_name', '?'), coalesce(to_char((j->>'approved_at')::timestamptz at time zone 'Asia/Kuala_Lumpur', 'DD Mon YYYY HH24:MI'), '?'), v_reason), auth.uid(), v_name);
  perform private.cms_log('claim.reopen', v_form, p_id, v_company,
    upper(v_form) || ' ' || coalesce(j->>'serial_no', p_id) || ': approval reopened — ' || case when v_mode = 'waiting' then 'back to waiting for approval' else 'returned to the claimant for changes' end,
    jsonb_build_object('reason', v_reason, 'mode', v_mode, 'payroll_processed_answer', p_payroll_processed, 'prev_approved_by_name', j->>'approved_by_name', 'prev_approved_at', j->>'approved_at', 'reopen_id', rid));
  return jsonb_build_object('reopen_id', rid, 'mode', v_mode, 'status', r->>'status', 'serial_no', j->>'serial_no');
end $$;
revoke all on function public.cms_claim_reopen(text, text, text, text, boolean) from public, anon;
grant execute on function public.cms_claim_reopen(text, text, text, text, boolean) to authenticated;

-- the reopens of one claim (shown on the claim)
create or replace function public.cms_claim_reopens_list(p_form text, p_id text)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare j jsonb := private.cms_claim_row(lower(p_form), p_id);
begin
  if j is null then raise exception 'Claim not found'; end if;
  perform private.cms_require(private.cms_claim_module(lower(p_form)), 'V', private.cms_canon(nullif(j->>'company_code', '')));
  return coalesce((select jsonb_agg(jsonb_build_object('at', x.reopened_at, 'by', x.reopened_by_name, 'mode', x.mode, 'reason', x.reason, 'prev_approved_by_name', x.prev_approved_by_name, 'prev_approved_at', x.prev_approved_at, 'prev_pdf_url', x.prev_pdf_url) order by x.reopened_at desc)
    from public.cms_claim_reopens x where x.form_code = lower(p_form) and x.submission_id = p_id), '[]'::jsonb);
end $$;
revoke all on function public.cms_claim_reopens_list(text, text) from public, anon;
grant execute on function public.cms_claim_reopens_list(text, text) to authenticated;

-- for the claim-reopen-notify edge function (service role only): who to email, sent once
create or replace function public.cms_claim_reopen_notify_info(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare x public.cms_claim_reopens; j jsonb;
begin
  select * into x from public.cms_claim_reopens where id = p_id and notified_at is null;
  if x.id is null then return null; end if;
  j := private.cms_claim_row(x.form_code, x.submission_id);
  return jsonb_build_object('form', x.form_code, 'serial_no', x.serial_no, 'mode', x.mode, 'reason', x.reason, 'by', x.reopened_by_name, 'at', x.reopened_at,
    'approver_name', x.prev_approved_by_name, 'approved_at', x.prev_approved_at,
    'approver_email', (select u.email from auth.users u where u.id = x.prev_approved_by),
    'claimant_name', coalesce(j->>'emp_name', j->>'claimed_by', j->>'claimant_name'),
    'claimant_email', (select u.email from auth.users u where u.id::text = j->>'submitted_by'));
end $$;
create or replace function public.cms_claim_reopen_notify_mark(p_id uuid) returns void language sql security definer set search_path = public, pg_temp as $$
  update public.cms_claim_reopens set notified_at = now() where id = p_id and notified_at is null
$$;
revoke all on function public.cms_claim_reopen_notify_info(uuid) from public, anon, authenticated;
revoke all on function public.cms_claim_reopen_notify_mark(uuid) from public, anon, authenticated;
grant execute on function public.cms_claim_reopen_notify_info(uuid) to service_role;
grant execute on function public.cms_claim_reopen_notify_mark(uuid) to service_role;
