-- MyEden Group CMS V1.0 · v2026.12.03 · Hire requests: HR requests, Admin approves (CLC 3 Dec 2026)
-- Hiring creates the person, Employee ID and payroll record together, so it needs Edit on People, Onboarding and Paying companies.
-- HR (Onboarding Edit) can now fill the Hire form and send it as a hire request; whoever has the new special permission
-- "Approve hires" (onboarding.approve; Admin by default, changeable in Roles) approves it, and the hire runs then.
-- Safe to run again.

insert into public.cms_modules (code, label, grp, phase, sort_order, kind, parent, acts, description, from_phase, locked)
values ('onboarding.approve', 'Approve hires', 'Recruitment', 0, 1022, 'special', 'onboarding', 'V',
        'Approve a hire request from HR: creates the person, Employee ID and payroll record', null, false)
on conflict (code) do nothing;
insert into public.cms_role_permissions (role_code, module_code, actions) values ('admin', 'onboarding.approve', 'V') on conflict (role_code, module_code) do nothing;
insert into public.cms_role_permission_defaults (role_code, module_code, actions) values ('admin', 'onboarding.approve', 'V') on conflict (role_code, module_code) do nothing;

create table if not exists public.cms_hire_requests (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  employer text,
  join_date date,
  application_id text,
  handoff_id text,
  person_id uuid,
  payload jsonb not null,
  loec jsonb,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  requested_by uuid default auth.uid(),
  requested_at timestamptz not null default now(),
  decided_by uuid,
  decided_at timestamptz,
  note text,
  result jsonb
);
alter table public.cms_hire_requests enable row level security;   -- through the functions below only
create index if not exists cms_hire_requests_pending on public.cms_hire_requests (status) where status = 'pending';

-- the hire and the offer-letter terms skip their own permission checks when run from an approved request
do $m$ declare d text; a text; b text; begin
  d := pg_get_functiondef('public.cms_hire(jsonb)'::regprocedure);
  if position('cms.hire_approved' in d) = 0 then
    a := E'  if coalesce((p->>''manual'')::boolean, false) then perform private.cms_require(''people'', ''C'', v_employer);\n  else perform private.cms_require(''onboarding'', ''E'', v_employer); end if;\n  perform private.cms_require(''people'', ''E'', v_employer);\n  perform private.cms_require(''payroll.paying'', ''E'');\n';
    b := E'  if coalesce(current_setting(''cms.hire_approved'', true), '''') <> ''true'' then   -- v2026.12.03: approved hire request\n' || a || E'  end if;\n';
    if position(a in d) = 0 then raise exception 'cms_hire has changed; not patched'; end if;
    execute replace(d, a, b);
  end if;
  d := pg_get_functiondef('public.cms_hire_loec_apply(uuid,jsonb)'::regprocedure);
  if position('cms.hire_approved' in d) = 0 then
    a := E'  perform private.cms_require(''onboarding'', ''E'');\n';
    if position(a in d) = 0 then raise exception 'cms_hire_loec_apply has changed; not patched'; end if;
    execute replace(d, a, E'  if coalesce(current_setting(''cms.hire_approved'', true), '''') <> ''true'' then perform private.cms_require(''onboarding'', ''E''); end if;\n');
  end if;
end $m$;

create or replace function private.cms_hire_req_json(r public.cms_hire_requests) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object('id', r.id, 'name', r.name, 'employer', r.employer, 'join_date', r.join_date, 'application_id', r.application_id, 'handoff_id', r.handoff_id,
    'person_id', r.person_id, 'status', r.status, 'payload', r.payload, 'loec', r.loec, 'requested_at', r.requested_at, 'requested_by_name', private.cms_user_name(r.requested_by),
    'decided_at', r.decided_at, 'decided_by_name', private.cms_user_name(r.decided_by), 'note', r.note, 'result', r.result,
    'company_name', (select c.name from public.eppd_companies c where c.id = nullif(r.payload->>'company_id', '')::bigint),
    'department_name', (select d.code || coalesce(' · ' || nullif(d.name, d.code), '') from public.eppd_departments d where d.id = nullif(r.payload->>'department_id', '')::bigint),
    'job_title_name', coalesce((select t.name from public.eppd_job_titles t where t.id = nullif(r.payload->>'job_title_id', '')::bigint), r.payload->>'job_title_name')) $$;

-- HR: send the filled Hire form as a request
create or replace function public.cms_hire_request(p jsonb, p_loec jsonb default null) returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare v_employer text := private.cms_canon(upper(nullif(btrim(p->>'employer'), ''))); x uuid;
begin
  perform private.cms_require('onboarding', 'E', v_employer);
  if length(btrim(coalesce(p->>'name', ''))) < 2 then raise exception 'Give the name.'; end if;
  if nullif(p->>'join_date', '') is null then raise exception 'Enter the start date.'; end if;
  if exists (select 1 from public.cms_hire_requests r where r.status = 'pending'
              and ((nullif(p->>'application_id', '') is not null and r.application_id = p->>'application_id')
                or (nullif(p->>'handoff_id', '') is not null and r.handoff_id = p->>'handoff_id')
                or (nullif(p->>'person_id', '') is not null and r.person_id = (p->>'person_id')::uuid))) then
    raise exception 'A hire request for this person is already waiting for approval.';
  end if;
  insert into public.cms_hire_requests (name, employer, join_date, application_id, handoff_id, person_id, payload, loec)
  values (upper(btrim(p->>'name')), v_employer, (p->>'join_date')::date, nullif(p->>'application_id', ''), nullif(p->>'handoff_id', ''), nullif(p->>'person_id', '')::uuid, p, p_loec)
  returning id into x;
  perform private.cms_log('onboarding.hire_request', 'cms_hire_requests', x::text, v_employer, upper(btrim(p->>'name')) || ': hire request sent for approval', jsonb_build_object('join_date', p->>'join_date'));
  return x;
end $$;

create or replace function public.cms_hire_requests() returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  perform private.cms_require('onboarding', 'V');
  return jsonb_build_object('can_approve', public.cms_can('onboarding.approve', 'V'), 'can_request', public.cms_can('onboarding', 'E'),
    'list', coalesce((select jsonb_agg(private.cms_hire_req_json(r) order by r.status <> 'pending', r.requested_at desc) from public.cms_hire_requests r
                       where r.status = 'pending' or r.decided_at > now() - interval '30 days' or r.requested_at > now() - interval '30 days'), '[]'::jsonb));
end $$;

-- Approver: approve (runs the hire) or reject (reason). Requester or approver: cancel a pending request.
create or replace function public.cms_hire_decide(p_id uuid, p_approve boolean, p_note text default null) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare r public.cms_hire_requests; res jsonb;
begin
  select * into r from public.cms_hire_requests where id = p_id for update;
  if r.id is null or r.status <> 'pending' then raise exception 'This hire request is not waiting for approval.'; end if;
  if not public.cms_can('onboarding.approve', 'V') then raise exception 'Only people allowed to approve hires can do this (Roles: Approve hires).' using errcode = '42501'; end if;
  if not p_approve then
    if length(btrim(coalesce(p_note, ''))) < 3 then raise exception 'Give the reason.'; end if;
    update public.cms_hire_requests set status = 'rejected', decided_by = auth.uid(), decided_at = now(), note = btrim(p_note) where id = r.id;
    perform private.cms_log('onboarding.hire_reject', 'cms_hire_requests', r.id::text, r.employer, r.name || ': hire request sent back', jsonb_build_object('reason', btrim(p_note)));
    return null;
  end if;
  perform set_config('cms.hire_approved', 'true', true);
  res := public.cms_hire(r.payload);
  if r.loec is not null and nullif(res->>'person_id', '') is not null then
    perform public.cms_hire_loec_apply((res->>'person_id')::uuid, r.loec);
  end if;
  perform set_config('cms.hire_approved', '', true);
  update public.cms_hire_requests set status = 'approved', decided_by = auth.uid(), decided_at = now(), note = nullif(btrim(coalesce(p_note, '')), ''), result = res,
    person_id = coalesce(r.person_id, nullif(res->>'person_id', '')::uuid) where id = r.id;
  perform private.cms_log('onboarding.hire_approve', 'cms_hire_requests', r.id::text, r.employer, r.name || ': hire approved' || coalesce(' · Employee ID ' || (res->>'employee_id'), ''), '{}'::jsonb);
  return res;
end $$;

create or replace function public.cms_hire_cancel(p_id uuid) returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare r public.cms_hire_requests;
begin
  select * into r from public.cms_hire_requests where id = p_id for update;
  if r.id is null or r.status <> 'pending' then raise exception 'This hire request is not waiting for approval.'; end if;
  if r.requested_by is distinct from auth.uid() and not public.cms_can('onboarding.approve', 'V') then raise exception 'Only the person who sent it can withdraw it.' using errcode = '42501'; end if;
  update public.cms_hire_requests set status = 'cancelled', decided_by = auth.uid(), decided_at = now() where id = r.id;
  perform private.cms_log('onboarding.hire_cancel', 'cms_hire_requests', r.id::text, r.employer, r.name || ': hire request withdrawn', '{}'::jsonb);
end $$;

revoke all on function public.cms_hire_request(jsonb, jsonb) from public, anon;
revoke all on function public.cms_hire_requests() from public, anon;
revoke all on function public.cms_hire_decide(uuid, boolean, text) from public, anon;
revoke all on function public.cms_hire_cancel(uuid) from public, anon;
grant execute on function public.cms_hire_request(jsonb, jsonb), public.cms_hire_requests(), public.cms_hire_decide(uuid, boolean, text), public.cms_hire_cancel(uuid) to authenticated;
