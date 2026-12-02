-- MyEden Group CMS V1.0 · v2026.12.02 · Late OTCF claims (CLC 2 Dec 2026)
-- An approved OTCF claim for a month whose payroll is already finalised, submitted after that month was finalised,
-- can be pulled into the current payroll month. Its time entries keep the real work date and carry pay_period
-- (the payroll month that pays them); payroll prices them at the rate of the month the work was done.
-- pay_period null = paid in the month of work_date (every entry before this change). Safe to run again.

alter table public.eppd_time_entries add column if not exists pay_period date;
alter table public.eppd_time_entries drop constraint if exists eppd_time_entries_pay_period_chk;
alter table public.eppd_time_entries add constraint eppd_time_entries_pay_period_chk
  check (pay_period is null or (pay_period = date_trunc('month', pay_period)::date and pay_period > date_trunc('month', work_date)::date));
create index if not exists eppd_time_entries_pay_period_idx on public.eppd_time_entries (pay_period) where pay_period is not null;

create or replace function public.eppd_save_otcf_pull(p jsonb) returns jsonb language plpgsql set search_path to 'public' as $function$
declare x jsonb; n int := 0; v_added int;
begin
  if not (public.eppd_has_role(array['admin','hr']) or public.cms_can('payroll', 'E')) then raise exception 'Only HR and admins can pull overtime claims.'; end if;
  for x in select * from jsonb_array_elements(coalesce(p->'links', '[]'::jsonb)) loop
    insert into public.eppd_otcf_links (otcf_name, employee_id) values (x->>'otcf_name', (x->>'employee_id')::bigint)
    on conflict (otcf_name) do update set employee_id = excluded.employee_id;
  end loop;
  for x in select * from jsonb_array_elements(coalesce(p->'entries', '[]'::jsonb)) loop
    -- a late claim is paid in a month that is still open
    if nullif(x->>'pay_period', '') is not null and exists (select 1 from public.eppd_pay_runs r where r.period = (x->>'pay_period')::date and r.status = 'finalised') then
      raise exception 'Payroll % is finalised; late claims cannot be added to it.', to_char((x->>'pay_period')::date, 'Mon YYYY');
    end if;
    insert into public.eppd_time_entries (employee_id, work_date, category, hours, from_time, to_time, source,
           otcf_submission_id, otcf_serial, otcf_line, note, pay_period)
    values ((x->>'employee_id')::bigint, (x->>'work_date')::date, x->>'category', (x->>'hours')::numeric,
            nullif(x->>'from_time', '')::time, nullif(x->>'to_time', '')::time, 'otcf',
            x->>'otcf_submission_id', x->>'otcf_serial', (x->>'otcf_line')::int, x->>'note', nullif(x->>'pay_period', '')::date)
    on conflict (otcf_submission_id, otcf_line, category) where otcf_submission_id is not null do nothing;
    get diagnostics v_added = row_count; n := n + v_added;
  end loop;
  perform public.eppd_log_summary('eppd_time_entries', 'OTCF_PULL', jsonb_build_object('month', p->>'month', 'entries_added', n,
    'late', (select count(*) from jsonb_array_elements(coalesce(p->'entries', '[]'::jsonb)) e where nullif(e->>'pay_period', '') is not null)));
  return jsonb_build_object('entries_added', n);
end $function$;
