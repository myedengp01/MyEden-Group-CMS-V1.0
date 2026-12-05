-- v2026.12.05 · Offer letter: "Print draft / PDF" is recorded like other letters; the full application knows when the applicant is already an employee
create or replace function public.cms_loec_draft_printed(p_application uuid, p_loec uuid) returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare a public.eaf_applications; co text; l public.eaf_loec_records; nm text;
begin
  select * into a from public.eaf_applications where id = p_application;
  if a.id is null then raise exception 'Application not found.'; end if;
  co := private.cms_canon(upper(coalesce(a.company_code, a.payload->>'companyCode', 'meg')));
  if not (public.cms_can('recruitment', 'V', co) or public.cms_can('onboarding', 'V', co) or private.cms_loec_can_approve()) then raise exception 'You do not have access to this.'; end if;
  if p_loec is not null then select * into l from public.eaf_loec_records where id = p_loec and application_id = a.id; end if;
  nm := upper(coalesce(nullif(btrim(a.payload->>'nameEnglish'), ''), a.applicant_name));
  if l.id is not null and exists (select 1 from public.hr_letter_records r where r.id = l.id) then
    insert into public.hr_letter_audit (letter_id, actor_id, action, event_snapshot)
    values (l.id, auth.uid(), 'draft_printed', jsonb_build_object('source', 'cms', 'status', l.status, 'reference', l.document_id, 'version', l.template_version));
  end if;
  perform private.cms_log('letter.draft_printed', 'eaf_applications', a.id::text, co,
    nm || ': offer letter (LOEC) printed before issue (' || coalesce(case when l.approved_at is not null then 'approved' else l.status end, 'not saved') || ')' || coalesce(' · ' || l.document_id, ''),
    jsonb_build_object('loec', l.id, 'status', coalesce(l.status, 'new')));
end $$;
revoke all on function public.cms_loec_draft_printed(uuid, uuid) from public, anon;
grant execute on function public.cms_loec_draft_printed(uuid, uuid) to authenticated;

do $$ declare d text; begin
  select pg_get_functiondef('public.cms_app_hr(uuid)'::regprocedure) into d;
  if position('''can_offer'',' in d) = 0 then raise exception 'cms_app_hr has changed; not patched'; end if;
  if position('''person'',' in d) = 0 then
    execute replace(d, '''can_offer'',', '''person'', (select jsonb_build_object(''employee_id'', em.employee_id, ''status'', em.employment_status) from public.employee_master em
        where em.source_application_id = a.id limit 1),
    ''can_offer'',');
  end if;
end $$;
