-- MyEden Group CMS V1.0 · people whose employment has ended become Former by themselves (CLC 29 Dec 2026)
-- Why: the CMS resignation flow (Profile › Employment) records the letter, notice and employment end in payroll and on the employee record,
-- but nothing changed employment_status to 'former' after the last day, so leavers stayed under People › Active.
--  * private.cms_mark_former: status → former, employment history ('resigned', effective the employment end), employee event, audit log
--  * private.cms_leavers_due(dry): everyone still active / serving notice whose latest employment ended before today (Malaysia time)
--  * nightly at 00:07 (pg_cron 'cms-leavers-daily'), and at once when an employment end already in the past is saved (trigger)
--  * a rejoin adds a new employment with no end date, so the latest employment is open again and nothing changes

create or replace function private.cms_mark_former(p_person uuid, p_end date, p_note text)
returns boolean language plpgsql security definer set search_path = public, pg_temp as $$
declare em public.employee_master; prev text; seq int;
begin
  select * into em from public.employee_master where id = p_person for update;
  if em.id is null or em.employment_status <> 'active' then return false; end if;
  prev := em.employment_status;
  update public.employee_master set employment_status = 'former', actual_last_working_date = coalesce(actual_last_working_date, p_end), updated_at = now() where id = em.id;
  if em.company_code in ('MEG', 'HD', 'ABP', 'MEH') then
    select coalesce(max(sequence_no), 0) + 1 into seq from public.employee_employment_history where employee_id_ref = em.id;
    insert into public.employee_employment_history (employee_id_ref, sequence_no, event_type, company_code, effective_from, department, job_title, employment_type, note, source_type, source_payload, created_by)
    values (em.id, seq, 'resigned', em.company_code, p_end, em.department, em.approved_job_title, em.employment_type, p_note, 'system', jsonb_build_object('by', 'cms_leavers'), auth.uid());
  end if;
  insert into public.employee_events (employee_id_ref, event_type, note, payload, changed_by)
  values (em.id, 'employment_resigned', p_note, jsonb_build_object('effective_date', p_end, 'previous_status', prev, 'new_status', 'former', 'by', 'cms_leavers'), auth.uid());
  perform private.cms_log('employment.former', 'employee_master', em.id::text, private.cms_canon(em.company_code),
    em.employee_name || ': now Former (employment ended ' || to_char(p_end, 'DD Mon YYYY') || ')', jsonb_build_object('employment_end', p_end, 'note', p_note));
  return true;
end $$;

create or replace function private.cms_leavers_due(p_dry boolean default true)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare td date := (now() at time zone 'Asia/Kuala_Lumpur')::date; r record; res jsonb := '[]'::jsonb;
begin
  for r in
    select em.id, em.employee_name, em.company_code, l.resigned_date, l.leaving_reason
      from public.employee_master em
      join lateral (select m.resigned_date, m.leaving_reason from public.eppd_employees ee join public.eppd_employments m on m.employee_id = ee.id
                     where ee.employee_master_id = em.id order by m.join_date desc nulls last, m.id desc limit 1) l on true
     where em.employment_status = 'active' and l.resigned_date is not null and l.resigned_date < td
     order by em.employee_name loop
    res := res || jsonb_build_object('person_id', r.id, 'name', r.employee_name, 'company', r.company_code, 'employment_end', r.resigned_date, 'reason', r.leaving_reason);
    if not p_dry then perform private.cms_mark_former(r.id, r.resigned_date, 'Employment ended ' || to_char(r.resigned_date, 'DD Mon YYYY') || ' (set to Former by the CMS)'); end if;
  end loop;
  return res;
end $$;

-- an employment end saved that is already in the past (e.g. recorded late): Former at once
create or replace function private.cms_former_on_end()
returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
declare pid uuid; latest bigint;
begin
  if new.resigned_date is null or new.resigned_date >= (now() at time zone 'Asia/Kuala_Lumpur')::date then return new; end if;
  select employee_master_id into pid from public.eppd_employees where id = new.employee_id;
  if pid is null then return new; end if;
  select m.id into latest from public.eppd_employments m where m.employee_id = new.employee_id order by m.join_date desc nulls last, m.id desc limit 1;
  if latest = new.id then perform private.cms_mark_former(pid, new.resigned_date, 'Employment ended ' || to_char(new.resigned_date, 'DD Mon YYYY') || ' (recorded after the last day)'); end if;
  return new;
end $$;
drop trigger if exists cms_former_on_end on public.eppd_employments;
create trigger cms_former_on_end after insert or update of resigned_date on public.eppd_employments for each row execute function private.cms_former_on_end();

revoke all on function private.cms_mark_former(uuid, date, text) from public, anon, authenticated;
revoke all on function private.cms_leavers_due(boolean) from public, anon, authenticated;
revoke all on function private.cms_former_on_end() from public, anon, authenticated;

do $c$
begin
  perform cron.unschedule(jobid) from cron.job where jobname = 'cms-leavers-daily';
  perform cron.schedule('cms-leavers-daily', '7 16 * * *', $j$select private.cms_leavers_due(false)$j$);
end $c$;
