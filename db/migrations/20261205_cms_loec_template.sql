-- v2026.12.05 · Offer letter (LOEC) wording as a versioned template (CLC 5 Dec 2026)
-- The wording lives in hr_letter_templates (code LOEC) with every version in hr_letter_template_versions (2.0, 2.1, …); the layout
-- (letterhead, numbering, tables, signature, appendices) stays in the CMS. HR with "Change letter templates" edits and submits; someone
-- with the new special permission "Approve offer letter wording" (Admin by default), never the editor, approves it as the next version.
-- Each offer letter keeps the version it was made with (a draft picks up the newest; issued letters never change).

insert into public.cms_modules (code, label, grp, phase, sort_order, kind, parent, acts, description, from_phase, locked)
select 'letters.loec_template', 'Approve offer letter wording', m.grp, 0, 1039, 'special', 'letters', 'V',
       'Approve or send back changes to the offer letter (LOEC) wording; approved changes become the next template version', null, false
from public.cms_modules m where m.code = 'letters'
on conflict (code) do nothing;
insert into public.cms_role_permissions (role_code, module_code, actions) values ('admin', 'letters.loec_template', 'V') on conflict (role_code, module_code) do nothing;
insert into public.cms_role_permission_defaults (role_code, module_code, actions) values ('admin', 'letters.loec_template', 'V') on conflict (role_code, module_code) do nothing;

create or replace function private.cms_loec_tpl_version() returns text language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select version from public.hr_letter_templates where code = 'LOEC' and version ~ '^[0-9]+\.[0-9]+$'), '2.0');
$$;

create or replace function public.cms_loec_template_get() returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare t public.hr_letter_templates;
begin
  if not (public.cms_can('letters', 'V') or public.cms_can('letters.templates', 'V') or public.cms_can('letters.loec_template', 'V')) then raise exception 'You do not have access to this.'; end if;
  select * into t from public.hr_letter_templates where code = 'LOEC';
  return jsonb_build_object('version', private.cms_loec_tpl_version(), 'body', t.body, 'pending', t.pending,
    'can_edit', public.cms_can('letters.templates', 'V'), 'can_approve', public.cms_can('letters.loec_template', 'V'), 'me', auth.uid(),
    'versions', coalesce((select jsonb_agg(jsonb_build_object('version', v.version, 'at', v.created_at, 'by', private.cms_user_name(v.actor_id), 'reason', v.reason,
        'letters', (select count(*) from public.eaf_loec_records l where l.template_version = v.version and l.status not in ('cancelled'))) order by v.created_at desc)
      from public.hr_letter_template_versions v where v.code = 'LOEC' and v.version ~ '^[0-9]+\.[0-9]+$'), '[]'::jsonb));
end $$;

create or replace function public.cms_loec_template_version(p_version text) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  if not (public.cms_can('letters', 'V') or public.cms_can('letters.templates', 'V') or public.cms_can('letters.loec_template', 'V')) then raise exception 'You do not have access to this.'; end if;
  return (select jsonb_build_object('version', v.version, 'body', v.body, 'at', v.created_at, 'reason', v.reason) from public.hr_letter_template_versions v
          where v.code = 'LOEC' and v.version = p_version order by v.created_at desc limit 1);
end $$;

create or replace function public.cms_loec_template_save(p_body text, p_reason text, p_submit boolean) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare t public.hr_letter_templates; me text := private.cms_my_name();
begin
  perform private.cms_require('letters.templates', 'V');
  select * into t from public.hr_letter_templates where code = 'LOEC' for update;
  if t.code is null then raise exception 'The offer letter template is missing.'; end if;
  if nullif(btrim(coalesce(p_body, '')), '') is null then raise exception 'The template has no wording.'; end if;
  if octet_length(p_body) > 200000 then raise exception 'The template is too long.'; end if;
  if p_body !~ '(^|\n)# ' then raise exception 'The template has no headings (# HEADING).'; end if;
  if nullif(btrim(coalesce(p_reason, '')), '') is null then raise exception 'Give the reason for the change.'; end if;
  if p_body = t.body then raise exception 'Nothing changed from version %.', private.cms_loec_tpl_version(); end if;
  update public.hr_letter_templates set pending = jsonb_build_object('body', p_body, 'reason', btrim(p_reason), 'by', auth.uid(), 'by_name', me, 'at', now(),
         'base', private.cms_loec_tpl_version()) || case when p_submit then jsonb_build_object('submitted_at', now()) else '{}'::jsonb end, updated_at = now()
   where code = 'LOEC';
  perform private.cms_log('letter_template.change_requested', 'hr_letter_templates', 'LOEC', null,
    'Offer letter (LOEC) wording change ' || case when p_submit then 'sent for approval' else 'saved as a draft' end || ': ' || btrim(p_reason), '{}'::jsonb);
  return jsonb_build_object('submitted', p_submit);
end $$;

create or replace function public.cms_loec_template_discard() returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare t public.hr_letter_templates;
begin
  select * into t from public.hr_letter_templates where code = 'LOEC' for update;
  if t.pending is null then return; end if;
  if (t.pending->>'by')::uuid is distinct from auth.uid() and not public.cms_can('letters.loec_template', 'V') then raise exception 'Only the person who made the change, or an approver, can discard it.'; end if;
  update public.hr_letter_templates set pending = null, updated_at = now() where code = 'LOEC';
  perform private.cms_log('letter_template.change_discarded', 'hr_letter_templates', 'LOEC', null, 'Offer letter (LOEC) wording change discarded', '{}'::jsonb);
end $$;

create or replace function public.cms_loec_template_review(p_approve boolean, p_note text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare t public.hr_letter_templates; me text := private.cms_my_name(); cur text; nv text;
begin
  perform private.cms_require('letters.loec_template', 'V');
  select * into t from public.hr_letter_templates where code = 'LOEC' for update;
  if t.pending is null or not (t.pending ? 'submitted_at') then raise exception 'Nothing is waiting for approval.'; end if;
  if (t.pending->>'by')::uuid = auth.uid() then raise exception 'You made this change, so someone else approves it.'; end if;
  if not p_approve and nullif(btrim(coalesce(p_note, '')), '') is null then raise exception 'Give the reason for sending it back.'; end if;
  if p_approve then
    cur := private.cms_loec_tpl_version();
    nv := split_part(cur, '.', 1) || '.' || (split_part(cur, '.', 2)::int + 1);
    while exists (select 1 from public.hr_letter_template_versions where code = 'LOEC' and version = nv) loop nv := split_part(nv, '.', 1) || '.' || (split_part(nv, '.', 2)::int + 1); end loop;
    update public.hr_letter_templates set body = t.pending->>'body', version = nv, pending = null, reviewed_by = auth.uid(), reviewed_by_name = me, reviewed_at = now(),
           review_note = nullif(btrim(coalesce(p_note, '')), ''), updated_at = now() where code = 'LOEC';
    insert into public.hr_letter_template_versions (code, version, title, body, actor_id, reason)
    values ('LOEC', nv, t.title, t.pending->>'body', (t.pending->>'by')::uuid, (t.pending->>'reason') || ' · approved by ' || me);
    perform private.cms_log('letter_template.approved', 'hr_letter_templates', 'LOEC', null, 'Offer letter (LOEC) wording version ' || nv || ' approved: ' || (t.pending->>'reason'), jsonb_build_object('version', nv, 'from', cur));
    return jsonb_build_object('version', nv);
  end if;
  update public.hr_letter_templates set pending = (pending - 'submitted_at') || jsonb_build_object('rejected', btrim(p_note), 'rejected_by', me), updated_at = now() where code = 'LOEC';
  perform private.cms_log('letter_template.sent_back', 'hr_letter_templates', 'LOEC', null, 'Offer letter (LOEC) wording change sent back: ' || btrim(p_note), '{}'::jsonb);
  return jsonb_build_object('sent_back', true);
end $$;

revoke all on function public.cms_loec_template_get(), public.cms_loec_template_version(text), public.cms_loec_template_save(text, text, boolean),
  public.cms_loec_template_discard(), public.cms_loec_template_review(boolean, text) from public, anon;
grant execute on function public.cms_loec_template_get(), public.cms_loec_template_version(text), public.cms_loec_template_save(text, text, boolean),
  public.cms_loec_template_discard(), public.cms_loec_template_review(boolean, text) to authenticated;

-- the general template tools leave the offer letter alone (it has its own editor and approval)
do $$ declare d text; f text; begin
  foreach f in array array['public.cms_letter_template_save(jsonb)', 'public.cms_letter_template_review(text,boolean,text)'] loop
    select pg_get_functiondef(f::regprocedure) into d;
    if position('select * into t from public.hr_letter_templates where code = ' in d) = 0 then raise exception '% has changed; not patched', f; end if;
    if position('LOEC_OWN_EDITOR' in d) = 0 then
      d := regexp_replace(d, '(\nbegin\n)', E'\\1  if coalesce(' || case when f like '%review%' then 'p_code' else 'p->>''code''' end
           || E', '''') = ''LOEC'' then raise exception ''The offer letter wording is changed in HR Letters › Templates › Offer letter (LOEC) wording.''; end if;   -- LOEC_OWN_EDITOR\n');
      execute d;
    end if;
  end loop;
end $$;

-- offer letters record the template version: a draft takes the newest, a revision starts on the newest, issued letters keep theirs
do $$ declare d text; begin
  select pg_get_functiondef('public.cms_loec_save(uuid,jsonb)'::regprocedure) into d;
  if position('v_rev, ''2.0'', ''draft''' in d) = 0 or position('update public.eaf_loec_records set terms_snapshot = t,' in d) = 0 then raise exception 'cms_loec_save has changed; not patched'; end if;
  d := replace(d, 'v_rev, ''2.0'', ''draft''', 'v_rev, private.cms_loec_tpl_version(), ''draft''');
  d := replace(d, 'update public.eaf_loec_records set terms_snapshot = t,', 'update public.eaf_loec_records set terms_snapshot = t, template_version = private.cms_loec_tpl_version(),');
  execute d;
  select pg_get_functiondef('public.cms_loec_revise(uuid,text)'::regprocedure) into d;
  if position('v_rev, ''2.0'', ''draft''' in d) = 0 then raise exception 'cms_loec_revise has changed; not patched'; end if;
  execute replace(d, 'v_rev, ''2.0'', ''draft''', 'v_rev, private.cms_loec_tpl_version(), ''draft''');
  select pg_get_functiondef('public.cms_loec_get(uuid)'::regprocedure) into d;
  if position('''source'', coalesce(l.source, ''eaf''),' in d) = 0 or position('''can_prepare'',' in d) = 0 then raise exception 'cms_loec_get has changed; not patched'; end if;
  d := replace(d, '''source'', coalesce(l.source, ''eaf''),', '''source'', coalesce(l.source, ''eaf''), ''template_version'', l.template_version,');
  d := replace(d, '''can_prepare'',', '''template'', jsonb_build_object(''version'', private.cms_loec_tpl_version(), ''body'', (select body from public.hr_letter_templates where code = ''LOEC'')),
    ''template_bodies'', (select coalesce(jsonb_object_agg(v.version, v.body), ''{}''::jsonb) from public.hr_letter_template_versions v where v.code = ''LOEC''
       and v.version in (select l2.template_version from public.eaf_loec_records l2 where l2.application_id = a.id)),
    ''can_prepare'',');
  execute d;
end $$;
