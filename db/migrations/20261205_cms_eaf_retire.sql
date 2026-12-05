-- v2026.12.05 · MEG-EAF V2 retired: the CMS is the only place for applications, Office Use and offer letters (CLC 5 Dec 2026)
-- Nothing is deleted: tables, records, history and the old functions all stay; only the old ways in are closed.
-- 1. Offer letters (LOEC) not made by the CMS are always refused (no longer depends on the "loec_builder" setting).
create or replace function public.cms_loec_cms_only() returns trigger language plpgsql set search_path = public, pg_temp as $$
begin
  if coalesce(new.source, 'eaf') <> 'cms' then
    raise exception 'Offer letters (LOEC) are prepared and issued in the MyEden Group CMS only (MEG-EAF V2 is retired). Open the applicant there: Recruitment › Applications.';
  end if;
  return new;
end $$;
update public.cms_settings set value = coalesce(value, '{}'::jsonb) || jsonb_build_object('mode', 'cms', 'retired', '2026-12-05') where key = 'loec_builder';

-- 2. The old MEG-EAF V2 pages' functions can no longer be called (functions kept; CMS functions that use them internally still work).
do $$ declare f text; begin
  foreach f in array array[
    'eaf_v2_create_loec_revision(uuid,text,text,uuid,text,jsonb)',
    'eaf_v2_gateway_consume_invitation(uuid)', 'eaf_v2_gateway_create_invitation(text,timestamp with time zone,integer)',
    'eaf_v2_gateway_get_access_log(integer)', 'eaf_v2_gateway_list_invitations()', 'eaf_v2_gateway_log_app_open(text)',
    'eaf_v2_gateway_log_login()', 'eaf_v2_gateway_my_access()', 'eaf_v2_gateway_revoke_invitation(uuid)',
    'eaf_v2_gateway_set_app_mode(text,text)', 'eaf_v2_gateway_set_user_access(uuid,text,boolean)', 'eaf_v2_gateway_staff_directory()',
    'eaf_v2_gateway_validate_invitation(uuid)', 'eaf_v2_set_staff_permissions(uuid,jsonb)', 'eaf_v2_staff_directory()',
    'eaf_v2_set_recruitment_family_open(uuid,boolean)', 'eaf_v2_set_recruitment_open(uuid,boolean)'] loop
    execute format('revoke execute on function public.%s from public, anon, authenticated', f);
  end loop;
end $$;

-- 3. No direct writes to applications, drafts or offer letters from a browser (the old pages wrote straight into these tables,
--    including an open "anyone can submit" rule that skipped the invitation check). The CMS writes through its own checked functions.
do $$ declare t text; c text; begin
  foreach t in array array['eaf_applications', 'eaf_drafts', 'eaf_loec_records'] loop
    foreach c in array array['insert', 'update', 'delete'] loop
      execute format('drop policy if exists %I on public.%I', 'cms_only_' || c, t);
      if c = 'insert' then execute format('create policy %I on public.%I as restrictive for insert to anon, authenticated with check (false)', 'cms_only_' || c, t);
      else execute format('create policy %I on public.%I as restrictive for %s to anon, authenticated using (false)', 'cms_only_' || c, t, c); end if;
    end loop;
  end loop;
end $$;

select private.cms_log('system.eaf_retire', 'cms_settings', 'loec_builder', null, 'MEG-EAF V2 retired: offer letters CMS only (always), old page functions closed, no direct writes to applications / drafts / offer letters',
  jsonb_build_object('migration', '20261205_cms_eaf_retire'));
