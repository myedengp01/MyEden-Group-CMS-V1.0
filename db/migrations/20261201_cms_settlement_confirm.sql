-- MyEden Group CMS V1.0 · v2026.12.01 · Final settlement switched on, with an "HR has not confirmed it yet" reminder (CLC 1 Dec 2026)
-- 1. Payroll › Policies › Modules: "Final settlement for leavers" on (it was off, so saved final settlements were not reaching payroll).
--    The default stays "pay out the unused annual leave automatically".
-- 2. Reminder "leavers' final settlement not confirmed": every leaver (resignation, contract end, termination …) whose last working day
--    is in a payroll month that is not finalised yet (from three months back to next month) and whose final settlement HR has not saved.
--    Before, it only counted resignation records and only this month and next, so on 1 December it already dropped November's leavers.
-- Safe to run again.

-- 1 · switch on (logged once)
do $m$ begin
  if coalesce((select (value->>'settlement')::boolean from public.eppd_policies where key = 'modules'), false) is not true then
    update public.eppd_policies set value = value || '{"settlement": true}'::jsonb where key = 'modules';
    perform private.cms_log('payroll.settings', 'eppd_policies', 'modules', null, 'Final settlement for leavers switched on',
      jsonb_build_object('module', 'settlement', 'before', false, 'after', true, 'by', 'CLC (approved 1 Dec 2026)'));
  end if;
end $m$;

-- 2 · reminder
do $m$ declare d text; a text; b text; begin
  d := pg_get_functiondef('public.cms_resignation_tasks()'::regprocedure);
  if position('eppd_pay_runs pr where pr.period = date_trunc(''month'', m.resigned_date)' in d) > 0 then return; end if;
  a := $a$coalesce((select jsonb_agg(jsonb_build_object('person_id', r.person_id, 'name', em.employee_name, 'end', r.employment_end))
       from public.cms_resignations r join public.employee_master em on em.id = r.person_id
      where r.status = 'recorded' and r.employment_end >= date_trunc('month', today)::date and r.employment_end < (date_trunc('month', today) + interval '2 months')::date
        and not exists (select 1 from public.eppd_settlements s where s.employment_id = r.employment_id and (s.al_mode = 'custom' or s.notice_mode <> 'none' or s.al_mode = 'none'))), '[]'::jsonb)$a$;
  b := $b$coalesce((select jsonb_agg(jsonb_build_object('person_id', em.id, 'name', coalesce(em.employee_name, ee.full_name), 'end', m.resigned_date) order by m.resigned_date)
       from public.eppd_employments m join public.eppd_employees ee on ee.id = m.employee_id left join public.employee_master em on em.id = ee.employee_master_id
      where m.resigned_date >= (date_trunc('month', today) - interval '3 months')::date and m.resigned_date < (date_trunc('month', today) + interval '2 months')::date
        and not exists (select 1 from public.eppd_pay_runs pr where pr.period = date_trunc('month', m.resigned_date)::date and pr.status = 'finalised')
        and not exists (select 1 from public.eppd_settlements s where s.employment_id = m.id)), '[]'::jsonb)$b$;
  if position(a in d) = 0 then raise exception 'cms_resignation_tasks has changed; reminder not patched'; end if;
  execute replace(d, a, b);
end $m$;
