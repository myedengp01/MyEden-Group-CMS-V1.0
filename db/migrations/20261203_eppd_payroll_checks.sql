-- MyEden Group CMS V1.0 · v2026.12.03 · Payroll month: checks before finalising (CLC 3 Dec 2026)
-- The payroll month lists irregularities for HR to fix or confirm before submitting:
--   final settlement vs the current leave balance · changes since the draft was saved · unpaid leave while annual leave is available ·
--   annual leave over the balance · leave on a non-working day / after the last day · overtime on a full leave day ·
--   salary and allowance changes from last month.
-- 1. eppd_payroll_check_acks: "seen, it is right" per month and check, kept with the figures it was confirmed for (fingerprint):
--    if the figures change, the check shows again.
-- 2. eppd_payroll_changes(period, since): leave, overtime, salary, allowance, settlement and claim changes made after the draft was
--    saved, for the payroll month (the audit log itself is admin-only). Safe to run again.

create table if not exists public.eppd_payroll_check_acks (
  id bigint generated always as identity primary key,
  period date not null,
  check_key text not null,
  fingerprint text not null default '',
  note text,
  acked_by uuid default auth.uid(),
  acked_by_name text,
  acked_at timestamptz not null default now(),
  unique (period, check_key)
);
alter table public.eppd_payroll_check_acks enable row level security;
drop policy if exists "CMS payroll prepare" on public.eppd_payroll_check_acks;
create policy "CMS payroll prepare" on public.eppd_payroll_check_acks for all to authenticated
  using (public.cms_can('payroll.prepare', 'V') or public.eppd_has_role(array['admin', 'hr']))
  with check (public.cms_can('payroll.prepare', 'V') or public.eppd_has_role(array['admin', 'hr']));
drop policy if exists "CMS payroll read" on public.eppd_payroll_check_acks;
create policy "CMS payroll read" on public.eppd_payroll_check_acks for select to authenticated using (public.cms_can('payroll', 'V'));
grant select, insert, update, delete on public.eppd_payroll_check_acks to authenticated;

create or replace function public.eppd_payroll_changes(p_period date, p_since timestamptz)
returns table (at timestamptz, who text, tbl text, action text, employee_id bigint, old_data jsonb, new_data jsonb)
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v_from date := date_trunc('month', p_period)::date; v_to date := (date_trunc('month', p_period) + interval '1 month - 1 day')::date;
begin
  if not (public.cms_can('payroll.prepare', 'V') or public.eppd_has_role(array['admin', 'hr'])) then
    raise exception 'Only payroll preparers can see changes.' using errcode = '42501';
  end if;
  return query
  with a as (
    select l.*, coalesce(l.new_data, l.old_data) d from public.eppd_audit_log l
     where l.at > p_since and l.action in ('INSERT', 'UPDATE', 'DELETE')
       and l.table_name in ('eppd_leave_records', 'eppd_time_entries', 'eppd_salary_history', 'eppd_allowances', 'eppd_settlements', 'eppd_claims')
  )
  select a.at, coalesce(a.user_email, 'system'), a.table_name, a.action,
         coalesce((a.d->>'employee_id')::bigint,
           (select m.employee_id from public.eppd_assignments s join public.eppd_employments m on m.id = s.employment_id where s.id = (a.d->>'assignment_id')::bigint),
           (select m.employee_id from public.eppd_employments m where m.id = (a.d->>'employment_id')::bigint)),
         a.old_data, a.new_data
    from a
   where case a.table_name
           when 'eppd_leave_records' then exists (select 1 from (values (a.old_data), (a.new_data)) v(x) where v.x is not null
                                                   and (v.x->>'date_from')::date <= v_to and coalesce(v.x->>'date_to', v.x->>'date_from')::date >= v_from)
           when 'eppd_time_entries' then exists (select 1 from (values (a.old_data), (a.new_data)) v(x) where v.x is not null
                                                   and (((v.x->>'work_date')::date between v_from and v_to and v.x->>'pay_period' is null) or (v.x->>'pay_period')::date = v_from))
           when 'eppd_claims' then (a.d->>'pay_period')::date = v_from
           else true end
   order by a.at;
end $$;
revoke all on function public.eppd_payroll_changes(date, timestamptz) from public, anon;
grant execute on function public.eppd_payroll_changes(date, timestamptz) to authenticated;
