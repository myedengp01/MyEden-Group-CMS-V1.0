-- MyEden Group CMS V1.0 · v2026.12.01 · Claimant name from the CMS record, with confirmation (CLC 1 Dec 2026)
-- (Before this file, a one-off data step linked the existing claims to their person after CLC confirmed the dry run and saved
--  4 name spellings as name matches. It is in the Audit Log as "claims.person_link"; staff names are not kept in this repository.)
--
-- 1. meg_claim_identity(form): the signed-in login's own staff record (name, ID, company, department, designation), whether the
--    login may claim for other people (CMS "Create" on that claim module), and then the staff list to choose from.
-- 2. SCF / OTCF / MTCF: when a claim is sent (or sent again), it must belong to a person, the login must be that person or allowed
--    to claim for others, and the claimant name must have been confirmed (name_confirmed_at). The CMS forms confirm in the CMS.
-- Safe to run again.

do $$ declare t text; begin
  foreach t in array array['scf_submissions', 'otcf_submissions', 'mtcf_submissions'] loop
    execute format('alter table public.%I add column if not exists name_confirmed_at timestamptz', t);
  end loop;
end $$;

create or replace function public.meg_claim_identity(p_form text) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v_mod text := private.cms_claim_module(lower(coalesce(p_form, ''))); me uuid; em public.employee_master; can_b boolean;
begin
  if auth.uid() is null then raise exception 'Please sign in' using errcode = '42501'; end if;
  if lower(coalesce(p_form, '')) not in ('scf', 'otcf', 'mtcf') then raise exception 'Unknown form'; end if;
  select ul.employee_master_id into me from public.cms_user_links ul where ul.user_id = auth.uid() limit 1;
  if me is not null then select * into em from public.employee_master where id = me; end if;
  can_b := public.cms_can(v_mod, 'C');
  return jsonb_build_object(
    'me', case when em.id is null then null else jsonb_build_object('id', em.id, 'name', em.employee_name, 'employee_id', em.employee_id,
      'company', private.cms_canon(em.company_code), 'department', coalesce(em.department, ''),
      'designation', coalesce(nullif(split_part(coalesce(em.job_title_level, ''), '|', 2), ''), em.approved_job_title, '')) end,
    'can_behalf', can_b,
    'staff', case when can_b then coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'name', e.employee_name, 'employee_id', e.employee_id,
        'company', private.cms_canon(e.company_code), 'department', coalesce(e.department, ''),
        'designation', coalesce(nullif(split_part(coalesce(e.job_title_level, ''), '|', 2), ''), e.approved_job_title, '')) order by e.employee_name)
      from public.employee_master e where e.employee_name is not null
        and (e.employment_status in ('active', 'onboarding') or coalesce(e.actual_last_working_date, e.required_last_working_date) >= (now() at time zone 'Asia/Kuala_Lumpur')::date - 120)), '[]'::jsonb)
      else '[]'::jsonb end);
end $$;
revoke all on function public.meg_claim_identity(text) from public, anon;
grant execute on function public.meg_claim_identity(text) to authenticated;

-- on send: a person, the right login, and a confirmed name
create or replace function private.cms_claim_submit_check() returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
declare v_form text := case tg_table_name when 'scf_submissions' then 'scf' when 'otcf_submissions' then 'otcf' else 'mtcf' end;
        v_mod text; me uuid; via_cms boolean := coalesce(current_setting('cms.claim_confirmed', true), '') = 'true';
begin
  if lower(coalesce(new.status, '')) <> 'submitted' or (tg_op = 'UPDATE' and lower(coalesce(old.status, '')) = 'submitted') then return new; end if;
  if auth.uid() is null then return new; end if;                      -- server / service jobs
  if via_cms then                                                     -- CMS forms: who the claim is for is checked by the CMS
    new.name_confirmed_at := coalesce(new.name_confirmed_at, now()); return new;
  end if;
  if new.person_id is null then new.person_id := private.cms_claim_guess_person(to_jsonb(new)); end if;
  select ul.employee_master_id into me from public.cms_user_links ul where ul.user_id = auth.uid() limit 1;
  v_mod := private.cms_claim_module(v_form);
  if me is null and not public.cms_can(v_mod, 'C') then
    raise exception 'Your login is not linked to your staff record yet. Ask HR.' using errcode = '42501';
  end if;
  if new.person_id is null then raise exception 'Choose the person this claim is for.' using errcode = '23502'; end if;
  if new.person_id is distinct from me and not public.cms_can(v_mod, 'C') then
    raise exception 'You can only make claims for yourself.' using errcode = '42501';
  end if;
  if new.name_confirmed_at is null then raise exception 'Confirm the claimant name before you submit (reload the page if you do not see the tick box).' using errcode = '23502'; end if;
  return new;
end $$;

do $$ declare t text; begin
  foreach t in array array['scf_submissions', 'otcf_submissions', 'mtcf_submissions'] loop
    execute format('drop trigger if exists cms_claim_submit_check_trg on public.%I', t);
    -- named to run after cms_claim_person_trg (alphabetical order of triggers)
    execute format('create trigger cms_claim_submit_check_trg before insert or update on public.%I for each row execute function private.cms_claim_submit_check()', t);
  end loop;
end $$;

-- CMS forms: the confirmation tick is required to send; it marks the session for the check above
do $m$ declare r record; d text; ins text; begin
  for r in select * from (values ('cms_scf_save'), ('cms_otcf_save'), ('cms_mtcf_save')) x(fn) loop
    select pg_get_functiondef(format('public.%I(uuid,jsonb,boolean)', r.fn)::regprocedure) into d;
    if position('cms.claim_confirmed' in d) > 0 then continue; end if;
    ins := E'\nbegin\n  -- cms name confirmation\n  if p_submit and coalesce((p->>''name_confirmed'')::boolean, false) is not true then raise exception ''Tick the box to confirm the claimant name.''; end if;\n'
        || E'  perform set_config(''cms.claim_confirmed'', case when p_submit then ''true'' else '''' end, true);\n';
    if (select count(*) from regexp_matches(d, E'\nbegin\n', 'g')) <> 1 then raise exception '% has changed; not patched', r.fn; end if;
    d := replace(d, E'\nbegin\n', ins);
    execute d;
  end loop;
end $m$;

revoke all on function private.cms_claim_submit_check() from public, anon, authenticated;
