-- Finance › Company Bills (CLC 1 Jan 2027): recurring company bills — rentals, utilities, telco, loans and any category added later.
-- Register of bill items per category and premises, monthly payments with adjustment lines, bills / receipts, follow-up notes,
-- price history, budgets, reminders (bell, 7 days before the due day), unusual-amount flags (30% above the 6-month average).
-- Recording only (no approval). Finance / Admin by default; payee bank details behind their own permission.

-- ------------------------------------------------------------------ permissions
insert into public.cms_modules (code, label, grp, kind, parent, acts, phase, sort_order, description, locked, act_labels) values
  ('bills', 'Company Bills', 'Finance', 'section', null, 'VCEX', 4, 80, 'Recurring company bills: rentals, utilities, telco, loans — what is due, what is paid, reports', false,
   '{"V":"See bills, payments and reports","C":"Record payments","E":"Change or undo payments, notes","X":"Export"}'::jsonb),
  ('bills.manage', 'Company Bills: set-up', 'Finance', 'special', null, 'VE', 4, 1080, 'Categories, premises, bill items, rates, budgets and settings', false,
   '{"E":"Add and change categories, premises, bill items, budgets and settings"}'::jsonb),
  ('bills.payee', 'Company Bills: payee bank details', 'Finance', 'special', null, 'V', 4, 1081, 'See landlords'' and payees'' bank accounts, account holders and billing emails', false,
   '{"V":"See payee bank details"}'::jsonb)
on conflict (code) do nothing;
insert into public.cms_role_permissions (role_code, module_code, actions) values
  ('admin', 'bills', 'VCEX'), ('admin', 'bills.manage', 'VE'), ('admin', 'bills.payee', 'V'),
  ('finance', 'bills', 'VCEX'), ('finance', 'bills.manage', 'VE'), ('finance', 'bills.payee', 'V'),
  ('director', 'bills', 'VX'), ('director', 'bills.manage', 'V'), ('director', 'bills.payee', 'V')
on conflict do nothing;

-- ------------------------------------------------------------------ tables
create table if not exists public.cms_bill_categories (
  id uuid primary key default gen_random_uuid(),
  parent_id uuid references public.cms_bill_categories(id),
  name text not null, kind text not null default 'other' check (kind in ('rental', 'utility', 'telco', 'loan', 'other')),
  color text, icon text, usage_unit text, sort_order int not null default 100, active boolean not null default true,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(), updated_by uuid
);
create unique index if not exists cms_bill_categories_name on public.cms_bill_categories (coalesce(parent_id, '00000000-0000-0000-0000-000000000000'::uuid), lower(name));

create table if not exists public.cms_bill_premises (
  id uuid primary key default gen_random_uuid(),
  code text not null unique, name text not null, address text, site_id uuid references public.cms_att_sites(id), is_centre boolean not null default true,
  company_code text, active boolean not null default true, sort_order int not null default 100, note text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(), updated_by uuid
);

create table if not exists public.cms_bill_items (
  id uuid primary key default gen_random_uuid(),
  category_id uuid not null references public.cms_bill_categories(id),
  premises_id uuid references public.cms_bill_premises(id),
  company_code text not null,
  name text not null, provider text, account_no text,
  account_name text, payee_bank text, payee_account text, billing_email text,          -- payee details (bills.payee)
  pay_method text not null default 'transfer' check (pay_method in ('transfer', 'auto_debit', 'card', 'cash', 'cheque', 'online', 'other')),
  expected_amount numeric(12,2), amount_varies boolean not null default false,
  frequency text not null default 'monthly' check (frequency in ('monthly', 'quarterly', 'half_yearly', 'yearly')),
  due_day int check (due_day between 1 and 31), cycle_note text,
  start_date date not null, end_date date, status text not null default 'active' check (status in ('active', 'paused', 'ended')), end_reason text,
  remind_days int not null default 7 check (remind_days between 0 and 60),
  track_usage boolean not null default false, usage_unit text,
  details jsonb not null default '{}'::jsonb, note text, sort_order int not null default 100,
  created_by uuid, created_at timestamptz not null default now(), updated_by uuid, updated_at timestamptz not null default now()
);
create index if not exists cms_bill_items_cat on public.cms_bill_items (category_id);

create table if not exists public.cms_bill_rates (
  id uuid primary key default gen_random_uuid(),
  item_id uuid not null references public.cms_bill_items(id) on delete cascade,
  effective_from date not null, amount numeric(12,2) not null, reason text,
  created_by uuid, created_by_name text, created_at timestamptz not null default now(),
  unique (item_id, effective_from)
);

create table if not exists public.cms_bill_payments (
  id uuid primary key default gen_random_uuid(),
  item_id uuid not null references public.cms_bill_items(id) on delete cascade,
  period date not null check (extract(day from period) = 1),
  status text not null default 'paid' check (status in ('paid', 'part', 'skipped', 'paid_unknown')),
  base_amount numeric(12,2), amount numeric(12,2),              -- amount = base + adjustments (what was actually paid)
  paid_on date, reference text, method text, usage numeric(14,3), bill_date date, note text,
  source text not null default 'manual' check (source in ('manual', 'import', 'bulk')),
  recorded_by uuid, recorded_by_name text, recorded_at timestamptz not null default now(), updated_by uuid, updated_at timestamptz not null default now(),
  unique (item_id, period)
);
create index if not exists cms_bill_payments_period on public.cms_bill_payments (period);

create table if not exists public.cms_bill_adjustments (
  id uuid primary key default gen_random_uuid(),
  payment_id uuid not null references public.cms_bill_payments(id) on delete cascade,
  amount numeric(12,2) not null, reason text not null, sort_order int not null default 0,
  created_by uuid, created_at timestamptz not null default now()
);

create table if not exists public.cms_bill_files (
  id uuid primary key default gen_random_uuid(),
  item_id uuid not null references public.cms_bill_items(id) on delete cascade,
  payment_id uuid references public.cms_bill_payments(id) on delete cascade,
  kind text not null default 'bill' check (kind in ('bill', 'receipt', 'agreement', 'stamping', 'other')),
  path text not null, name text, size int, mime text,
  uploaded_by uuid, uploaded_by_name text, uploaded_at timestamptz not null default now()
);

create table if not exists public.cms_bill_notes (
  id uuid primary key default gen_random_uuid(),
  item_id uuid not null references public.cms_bill_items(id) on delete cascade,
  period date, note text not null, follow_up date, done_at timestamptz, done_by_name text,
  created_by uuid, created_by_name text, created_at timestamptz not null default now()
);

create table if not exists public.cms_bill_budgets (
  id uuid primary key default gen_random_uuid(),
  year int not null, category_id uuid not null references public.cms_bill_categories(id), company_code text not null default '',
  amount numeric(14,2) not null, updated_by uuid, updated_at timestamptz not null default now(),
  unique (year, category_id, company_code)
);

create table if not exists public.cms_bill_settings (key text primary key, value jsonb not null, updated_at timestamptz not null default now(), updated_by uuid);
insert into public.cms_bill_settings (key, value) values
  ('anomaly_pct', '30'), ('anomaly_months', '6'), ('remind_days', '7'), ('renewal_days', '60'),
  ('tracking_from', '"2027-01-01"'),          -- months before this are history: missing payments are "not recorded", not overdue
  ('budget_alert_pct', '90')
on conflict (key) do nothing;

do $$ begin
  execute 'alter table public.cms_bill_categories enable row level security';
  execute 'alter table public.cms_bill_premises enable row level security';
  execute 'alter table public.cms_bill_items enable row level security';
  execute 'alter table public.cms_bill_rates enable row level security';
  execute 'alter table public.cms_bill_payments enable row level security';
  execute 'alter table public.cms_bill_adjustments enable row level security';
  execute 'alter table public.cms_bill_files enable row level security';
  execute 'alter table public.cms_bill_notes enable row level security';
  execute 'alter table public.cms_bill_budgets enable row level security';
  execute 'alter table public.cms_bill_settings enable row level security';
end $$;
revoke all on public.cms_bill_categories, public.cms_bill_premises, public.cms_bill_items, public.cms_bill_rates, public.cms_bill_payments,
  public.cms_bill_adjustments, public.cms_bill_files, public.cms_bill_notes, public.cms_bill_budgets, public.cms_bill_settings from anon, authenticated;

-- starting categories (editable)
do $$
declare r uuid; u uuid; t uuid; l uuid;
begin
  if exists (select 1 from public.cms_bill_categories) then return; end if;
  insert into public.cms_bill_categories (name, kind, color, icon, sort_order) values ('Rental', 'rental', '#257de0', 'building', 10) returning id into r;
  insert into public.cms_bill_categories (name, kind, color, icon, sort_order) values ('Utilities', 'utility', '#f47230', 'sparkle', 20) returning id into u;
  insert into public.cms_bill_categories (name, kind, color, icon, sort_order) values ('Telco', 'telco', '#00b894', 'phone', 30) returning id into t;
  insert into public.cms_bill_categories (name, kind, color, icon, sort_order) values ('Loans', 'loan', '#f2a600', 'wallet', 40) returning id into l;
  insert into public.cms_bill_categories (parent_id, name, kind, color, sort_order) values
    (r, 'Centre premises', 'rental', '#257de0', 11), (r, 'Staff housing', 'rental', '#84b9f3', 12),
    (u, 'Electricity (TNB)', 'utility', '#f47230', 21), (u, 'Water (SAJ)', 'utility', '#257de0', 22), (u, 'Sewage (Indah Water)', 'utility', '#6a4ce2', 23),
    (t, 'Fixed internet', 'telco', '#00b894', 31), (t, 'Mobile', 'telco', '#ee7fac', 32),
    (l, 'Hire purchase (vehicles)', 'loan', '#f2a600', 41), (l, 'Mortgage / SME loan', 'loan', '#ec4647', 42);
  update public.cms_bill_categories set usage_unit = 'kWh' where name = 'Electricity (TNB)';
  update public.cms_bill_categories set usage_unit = 'm³' where name = 'Water (SAJ)';
end $$;

-- ------------------------------------------------------------------ storage (bills, receipts, agreements)
insert into storage.buckets (id, name, public) values ('cms-bills', 'cms-bills', false) on conflict (id) do nothing;
drop policy if exists "cms bills upload" on storage.objects;
create policy "cms bills upload" on storage.objects for insert to authenticated with check (bucket_id = 'cms-bills' and (public.cms_can('bills', 'C') or public.cms_can('bills.manage', 'E')));
drop policy if exists "cms bills read" on storage.objects;
create policy "cms bills read" on storage.objects for select to authenticated using (bucket_id = 'cms-bills' and public.cms_can('bills', 'V'));
drop policy if exists "cms bills delete" on storage.objects;
create policy "cms bills delete" on storage.objects for delete to authenticated using (bucket_id = 'cms-bills' and (public.cms_can('bills', 'E') or public.cms_can('bills.manage', 'E')));

-- ------------------------------------------------------------------ helpers
create or replace function private.cms_bill_set(k text) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select value from public.cms_bill_settings where key = k
$$;
create or replace function private.cms_bill_name() returns text language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(private.cms_my_name(), (select email from auth.users where id = auth.uid()))
$$;
-- is a bill item due in this month (by frequency, start / end)?
create or replace function private.cms_bill_due_in(i public.cms_bill_items, p date) returns boolean language sql immutable as $$
  select p >= date_trunc('month', i.start_date)::date and (i.end_date is null or p <= date_trunc('month', i.end_date)::date)
     and ((extract(year from p) * 12 + extract(month from p)) - (extract(year from i.start_date) * 12 + extract(month from i.start_date)))::int
         % (case i.frequency when 'quarterly' then 3 when 'half_yearly' then 6 when 'yearly' then 12 else 1 end) = 0
$$;
create or replace function private.cms_bill_due_date(i public.cms_bill_items, p date) returns date language sql immutable as $$
  select case when i.due_day is null then null else (p + (least(i.due_day, extract(day from (p + interval '1 month' - interval '1 day'))::int) - 1))::date end
$$;
-- expected amount for a month: the rate in force, else the item amount; a varying bill uses the average of the last 3 payments
create or replace function private.cms_bill_expected(i public.cms_bill_items, p date) returns numeric language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(
    (select r.amount from public.cms_bill_rates r where r.item_id = i.id and r.effective_from <= (p + interval '1 month' - interval '1 day')::date order by r.effective_from desc limit 1),
    case when i.amount_varies then (select round(avg(x.amount), 2) from (select y.amount from public.cms_bill_payments y where y.item_id = i.id and y.period < p and y.amount is not null and y.status in ('paid', 'part') order by y.period desc limit 3) x) end,
    i.expected_amount)
$$;
-- unusual amount: base amount above (1 + pct) × average of the previous N months (at least 3 of them)
create or replace function private.cms_bill_unusual(i public.cms_bill_items, p date, amt numeric, use_usage boolean default false) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select case when x.n >= 3 and amt is not null and x.a > 0 and amt > x.a * (1 + coalesce((private.cms_bill_set('anomaly_pct'))::numeric, 30) / 100)
    then jsonb_build_object('avg', round(x.a, 2), 'pct', round((amt / x.a - 1) * 100), 'n', x.n) end
  from (select count(*) n, avg(case when use_usage then y.usage else coalesce(y.base_amount, y.amount) end) a from (select * from public.cms_bill_payments y0 where y0.item_id = i.id and y0.period < p and y0.period >= (p - make_interval(months => coalesce((private.cms_bill_set('anomaly_months'))::int, 6)))
          and y0.status in ('paid', 'part') and (case when use_usage then y0.usage else coalesce(y0.base_amount, y0.amount) end) is not null) y) x
$$;
create or replace function private.cms_bill_item_json(i public.cms_bill_items) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select to_jsonb(i) - (case when public.cms_can('bills.payee', 'V', private.cms_canon(i.company_code)) then '{}'::text[] else array['account_name', 'payee_bank', 'payee_account', 'billing_email'] end)
    || jsonb_build_object('payee_hidden', not public.cms_can('bills.payee', 'V', private.cms_canon(i.company_code)))
$$;
revoke all on function private.cms_bill_set(text), private.cms_bill_name(), private.cms_bill_due_in(public.cms_bill_items, date), private.cms_bill_due_date(public.cms_bill_items, date),
  private.cms_bill_expected(public.cms_bill_items, date), private.cms_bill_unusual(public.cms_bill_items, date, numeric, boolean), private.cms_bill_item_json(public.cms_bill_items) from public, anon, authenticated;

-- ------------------------------------------------------------------ set-up: everything the screens need
create or replace function public.cms_bills_setup()
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  perform private.cms_require('bills', 'V');
  return jsonb_build_object(
    'categories', (select coalesce(jsonb_agg(to_jsonb(c) order by c.sort_order, c.name), '[]'::jsonb) from public.cms_bill_categories c),
    'premises', (select coalesce(jsonb_agg(to_jsonb(p) || jsonb_build_object('site', s.name) order by p.sort_order, p.code), '[]'::jsonb) from public.cms_bill_premises p left join public.cms_att_sites s on s.id = p.site_id),
    'items', (select coalesce(jsonb_agg(private.cms_bill_item_json(i) order by i.sort_order, i.name), '[]'::jsonb) from public.cms_bill_items i where public.cms_can('bills', 'V', private.cms_canon(i.company_code))),
    'sites', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'code', s.code, 'name', s.name, 'units', s.unit_codes) order by s.sort_order), '[]'::jsonb) from public.cms_att_sites s where s.is_active),
    'companies', (select coalesce(jsonb_agg(jsonb_build_object('code', c.code, 'name', coalesce(c.short_name, c.name)) order by c.sort_order), '[]'::jsonb) from public.eppd_companies c where c.is_active),
    'settings', (select jsonb_object_agg(key, value) from public.cms_bill_settings),
    'can', jsonb_build_object('record', public.cms_can('bills', 'C'), 'edit', public.cms_can('bills', 'E'), 'export', public.cms_can('bills', 'X'),
      'manage', public.cms_can('bills.manage', 'E'), 'payee', public.cms_can('bills.payee', 'V')),
    'today', (now() at time zone 'Asia/Kuala_Lumpur')::date);
end $$;

-- ------------------------------------------------------------------ set-up saves
create or replace function public.cms_bills_category_save(p jsonb)
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := nullif(p->>'id', '')::uuid; par uuid := nullif(p->>'parent_id', '')::uuid; nm text := nullif(btrim(coalesce(p->>'name', '')), ''); k text := coalesce(nullif(p->>'kind', ''), 'other');
begin
  perform private.cms_require('bills.manage', 'E');
  if nm is null then raise exception 'Give the category a name.'; end if;
  if k not in ('rental', 'utility', 'telco', 'loan', 'other') then raise exception 'Unknown category type.'; end if;
  if par is not null and (par = v or exists (select 1 from public.cms_bill_categories where id = par and parent_id is not null)) then raise exception 'A sub-category sits under a main category.'; end if;
  if v is null then
    insert into public.cms_bill_categories (parent_id, name, kind, color, icon, usage_unit, sort_order, active, updated_by)
    values (par, nm, k, nullif(p->>'color', ''), nullif(p->>'icon', ''), nullif(p->>'usage_unit', ''), coalesce(nullif(p->>'sort_order', '')::int, 100), coalesce((p->>'active')::boolean, true), auth.uid())
    returning id into v;
  else
    update public.cms_bill_categories set parent_id = par, name = nm, kind = k, color = nullif(p->>'color', ''), icon = nullif(p->>'icon', ''), usage_unit = nullif(p->>'usage_unit', ''),
      sort_order = coalesce(nullif(p->>'sort_order', '')::int, sort_order), active = coalesce((p->>'active')::boolean, active), updated_at = now(), updated_by = auth.uid() where id = v;
    if not found then raise exception 'Category not found.'; end if;
  end if;
  perform private.cms_log('bills.category', 'cms_bill_categories', v::text, null, 'Bill category saved: ' || nm, p);
  return v;
end $$;

create or replace function public.cms_bills_premises_save(p jsonb)
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := nullif(p->>'id', '')::uuid; c text := upper(nullif(btrim(coalesce(p->>'code', '')), '')); nm text := nullif(btrim(coalesce(p->>'name', '')), '');
begin
  perform private.cms_require('bills.manage', 'E');
  if c is null or nm is null then raise exception 'Give the premises a code (e.g. E1) and a name.'; end if;
  if v is null then
    insert into public.cms_bill_premises (code, name, address, site_id, is_centre, company_code, active, sort_order, note, updated_by)
    values (c, nm, nullif(p->>'address', ''), nullif(p->>'site_id', '')::uuid, coalesce((p->>'is_centre')::boolean, true), nullif(p->>'company_code', ''), coalesce((p->>'active')::boolean, true),
            coalesce(nullif(p->>'sort_order', '')::int, 100), nullif(p->>'note', ''), auth.uid()) returning id into v;
  else
    update public.cms_bill_premises set code = c, name = nm, address = nullif(p->>'address', ''), site_id = nullif(p->>'site_id', '')::uuid, is_centre = coalesce((p->>'is_centre')::boolean, true),
      company_code = nullif(p->>'company_code', ''), active = coalesce((p->>'active')::boolean, active), sort_order = coalesce(nullif(p->>'sort_order', '')::int, sort_order), note = nullif(p->>'note', ''),
      updated_at = now(), updated_by = auth.uid() where id = v;
    if not found then raise exception 'Premises not found.'; end if;
  end if;
  perform private.cms_log('bills.premises', 'cms_bill_premises', v::text, null, 'Premises saved: ' || c || ' ' || nm, p);
  return v;
end $$;

create or replace function public.cms_bills_item_save(p jsonb)
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := nullif(p->>'id', '')::uuid; o public.cms_bill_items; nm text := nullif(btrim(coalesce(p->>'name', '')), ''); co text := nullif(p->>'company_code', '');
  amt numeric := nullif(p->>'expected_amount', '')::numeric; payee boolean;
begin
  perform private.cms_require('bills.manage', 'E');
  if nm is null then raise exception 'Give the bill a name.'; end if;
  if nullif(p->>'category_id', '') is null then raise exception 'Choose the category.'; end if;
  if co is null then raise exception 'Choose the paying company.'; end if;
  if nullif(p->>'start_date', '') is null then raise exception 'Enter the start date (the first month billed).'; end if;
  if nullif(p->>'end_date', '') is not null and (p->>'end_date')::date < (p->>'start_date')::date then raise exception 'The end date is before the start date.'; end if;
  payee := public.cms_can('bills.payee', 'V', private.cms_canon(co));
  if v is null then
    insert into public.cms_bill_items (category_id, premises_id, company_code, name, provider, account_no, account_name, payee_bank, payee_account, billing_email, pay_method,
      expected_amount, amount_varies, frequency, due_day, cycle_note, start_date, end_date, status, end_reason, remind_days, track_usage, usage_unit, details, note, sort_order, created_by, updated_by)
    values ((p->>'category_id')::uuid, nullif(p->>'premises_id', '')::uuid, co, nm, nullif(p->>'provider', ''), nullif(p->>'account_no', ''),
      case when payee then nullif(p->>'account_name', '') end, case when payee then nullif(p->>'payee_bank', '') end, case when payee then nullif(p->>'payee_account', '') end, case when payee then nullif(p->>'billing_email', '') end,
      coalesce(nullif(p->>'pay_method', ''), 'transfer'), amt, coalesce((p->>'amount_varies')::boolean, false), coalesce(nullif(p->>'frequency', ''), 'monthly'), nullif(p->>'due_day', '')::int, nullif(p->>'cycle_note', ''),
      (p->>'start_date')::date, nullif(p->>'end_date', '')::date, coalesce(nullif(p->>'status', ''), 'active'), nullif(p->>'end_reason', ''),
      coalesce(nullif(p->>'remind_days', '')::int, (private.cms_bill_set('remind_days'))::int, 7), coalesce((p->>'track_usage')::boolean, false), nullif(p->>'usage_unit', ''),
      coalesce(p->'details', '{}'::jsonb), nullif(p->>'note', ''), coalesce(nullif(p->>'sort_order', '')::int, 100), auth.uid(), auth.uid())
    returning id into v;
    if amt is not null then
      insert into public.cms_bill_rates (item_id, effective_from, amount, reason, created_by, created_by_name)
      values (v, date_trunc('month', (p->>'start_date')::date)::date, amt, 'Starting amount', auth.uid(), private.cms_bill_name());
    end if;
  else
    select * into o from public.cms_bill_items where id = v for update;
    if o.id is null then raise exception 'Bill item not found.'; end if;
    update public.cms_bill_items set category_id = (p->>'category_id')::uuid, premises_id = nullif(p->>'premises_id', '')::uuid, company_code = co, name = nm,
      provider = nullif(p->>'provider', ''), account_no = nullif(p->>'account_no', ''),
      account_name = case when payee then nullif(p->>'account_name', '') else account_name end, payee_bank = case when payee then nullif(p->>'payee_bank', '') else payee_bank end,
      payee_account = case when payee then nullif(p->>'payee_account', '') else payee_account end, billing_email = case when payee then nullif(p->>'billing_email', '') else billing_email end,
      pay_method = coalesce(nullif(p->>'pay_method', ''), pay_method), expected_amount = amt, amount_varies = coalesce((p->>'amount_varies')::boolean, amount_varies),
      frequency = coalesce(nullif(p->>'frequency', ''), frequency), due_day = nullif(p->>'due_day', '')::int, cycle_note = nullif(p->>'cycle_note', ''),
      start_date = (p->>'start_date')::date, end_date = nullif(p->>'end_date', '')::date, status = coalesce(nullif(p->>'status', ''), status), end_reason = nullif(p->>'end_reason', ''),
      remind_days = coalesce(nullif(p->>'remind_days', '')::int, remind_days), track_usage = coalesce((p->>'track_usage')::boolean, track_usage), usage_unit = nullif(p->>'usage_unit', ''),
      details = coalesce(p->'details', details), note = nullif(p->>'note', ''), sort_order = coalesce(nullif(p->>'sort_order', '')::int, sort_order), updated_at = now(), updated_by = auth.uid()
     where id = v;
    if amt is distinct from o.expected_amount and amt is not null and coalesce((p->>'rate_change')::boolean, true) then
      if o.expected_amount is not null and not exists (select 1 from public.cms_bill_rates where item_id = v) then
        insert into public.cms_bill_rates (item_id, effective_from, amount, reason, created_by, created_by_name)
        values (v, date_trunc('month', o.start_date)::date, o.expected_amount, 'Starting amount', auth.uid(), private.cms_bill_name()) on conflict do nothing;
      end if;
      insert into public.cms_bill_rates (item_id, effective_from, amount, reason, created_by, created_by_name)
      values (v, coalesce(date_trunc('month', nullif(p->>'rate_from', '')::date)::date, date_trunc('month', (now() at time zone 'Asia/Kuala_Lumpur')::date)::date), amt, nullif(p->>'rate_reason', ''), auth.uid(), private.cms_bill_name())
      on conflict (item_id, effective_from) do update set amount = excluded.amount, reason = excluded.reason;
    end if;
  end if;
  perform private.cms_log('bills.item', 'cms_bill_items', v::text, private.cms_canon(co), 'Bill item saved: ' || nm, p - 'payee_account' - 'account_name' - 'billing_email' - 'payee_bank');
  return v;
end $$;

create or replace function public.cms_bills_rate_save(p_item uuid, p_from date, p_amount numeric, p_reason text, p_delete boolean default false)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform private.cms_require('bills.manage', 'E');
  if p_delete then delete from public.cms_bill_rates where item_id = p_item and effective_from = date_trunc('month', p_from)::date; return; end if;
  if p_amount is null or p_from is null then raise exception 'Enter the month and the amount.'; end if;
  insert into public.cms_bill_rates (item_id, effective_from, amount, reason, created_by, created_by_name)
  select i.id, date_trunc('month', i.start_date)::date, i.expected_amount, 'Starting amount', auth.uid(), private.cms_bill_name()
    from public.cms_bill_items i where i.id = p_item and i.expected_amount is not null and not exists (select 1 from public.cms_bill_rates r where r.item_id = p_item)
  on conflict do nothing;
  insert into public.cms_bill_rates (item_id, effective_from, amount, reason, created_by, created_by_name)
  values (p_item, date_trunc('month', p_from)::date, p_amount, nullif(btrim(coalesce(p_reason, '')), ''), auth.uid(), private.cms_bill_name())
  on conflict (item_id, effective_from) do update set amount = excluded.amount, reason = excluded.reason;
  update public.cms_bill_items set expected_amount = (select r.amount from public.cms_bill_rates r where r.item_id = p_item order by r.effective_from desc limit 1), updated_at = now() where id = p_item;
  perform private.cms_log('bills.rate', 'cms_bill_items', p_item::text, null, 'Bill rate from ' || to_char(p_from, 'Mon YYYY') || ': RM ' || p_amount, jsonb_build_object('reason', p_reason));
end $$;

create or replace function public.cms_bills_settings_save(p jsonb)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare k text;
begin
  perform private.cms_require('bills.manage', 'E');
  for k in select jsonb_object_keys(p) loop
    if k not in ('anomaly_pct', 'anomaly_months', 'remind_days', 'renewal_days', 'tracking_from', 'budget_alert_pct') then raise exception 'Unknown setting %', k; end if;
    insert into public.cms_bill_settings (key, value, updated_at, updated_by) values (k, p->k, now(), auth.uid())
    on conflict (key) do update set value = excluded.value, updated_at = now(), updated_by = auth.uid();
  end loop;
  perform private.cms_log('bills.settings', 'cms_bill_settings', null, null, 'Company Bills settings saved', p);
end $$;

create or replace function public.cms_bills_budget_save(p_year int, p_rows jsonb)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare x jsonb;
begin
  perform private.cms_require('bills.manage', 'E');
  for x in select * from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) loop
    if nullif(x->>'amount', '') is null then
      delete from public.cms_bill_budgets where year = p_year and category_id = (x->>'category_id')::uuid and company_code = coalesce(x->>'company_code', '');
    else
      insert into public.cms_bill_budgets (year, category_id, company_code, amount, updated_by) values (p_year, (x->>'category_id')::uuid, coalesce(x->>'company_code', ''), (x->>'amount')::numeric, auth.uid())
      on conflict (year, category_id, company_code) do update set amount = excluded.amount, updated_at = now(), updated_by = auth.uid();
    end if;
  end loop;
  perform private.cms_log('bills.budget', 'cms_bill_budgets', p_year::text, null, 'Bill budgets for ' || p_year || ' saved', p_rows);
end $$;

-- ------------------------------------------------------------------ the month board
create or replace function public.cms_bills_month(p_period date)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare p date := date_trunc('month', coalesce(p_period, (now() at time zone 'Asia/Kuala_Lumpur')::date))::date; today date := (now() at time zone 'Asia/Kuala_Lumpur')::date;
  trk date := coalesce((private.cms_bill_set('tracking_from')#>>'{}')::date, '2027-01-01'); res jsonb := '[]'::jsonb; i public.cms_bill_items; y public.cms_bill_payments; dd date; st text; ex numeric;
begin
  perform private.cms_require('bills', 'V');
  for i in select * from public.cms_bill_items where public.cms_can('bills', 'V', private.cms_canon(company_code)) order by sort_order, name loop
    select * into y from public.cms_bill_payments where item_id = i.id and period = p;
    if y.id is null and (i.status = 'paused' or not private.cms_bill_due_in(i, p)) then continue; end if;
    dd := private.cms_bill_due_date(i, p); ex := private.cms_bill_expected(i, p);
    st := case when y.id is not null then y.status
               when p < trk then 'not_recorded'
               when dd is not null and dd < today then 'overdue'
               when dd is null and (p + interval '1 month')::date <= today then 'overdue'
               when dd is not null and dd - today <= i.remind_days then 'due_soon'
               else 'upcoming' end;
    res := res || jsonb_build_object('item_id', i.id, 'name', i.name, 'category_id', i.category_id, 'premises_id', i.premises_id, 'company_code', i.company_code, 'account_no', i.account_no,
      'provider', i.provider, 'pay_method', i.pay_method, 'frequency', i.frequency, 'due_date', dd, 'expected', ex, 'varies', i.amount_varies, 'track_usage', i.track_usage, 'usage_unit', i.usage_unit,
      'status', st, 'payment', case when y.id is not null then to_jsonb(y) || jsonb_build_object(
          'adjustments', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'amount', a.amount, 'reason', a.reason) order by a.sort_order, a.created_at), '[]'::jsonb) from public.cms_bill_adjustments a where a.payment_id = y.id),
          'files', (select coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'kind', f.kind, 'name', f.name, 'path', f.path) order by f.uploaded_at), '[]'::jsonb) from public.cms_bill_files f where f.payment_id = y.id)) end,
      'unusual', case when y.id is not null then private.cms_bill_unusual(i, p, coalesce(y.base_amount, y.amount)) end,
      'unusual_usage', case when y.id is not null and i.track_usage and y.usage is not null then private.cms_bill_unusual(i, p, y.usage, true) end,
      'notes_open', (select count(*) from public.cms_bill_notes n where n.item_id = i.id and n.done_at is null),
      'differs', case when y.id is not null and not i.amount_varies and ex is not null and y.base_amount is not null and y.base_amount <> ex then true else false end);
  end loop;
  return jsonb_build_object('period', p, 'today', today, 'tracking_from', trk, 'rows', res);
end $$;

-- ------------------------------------------------------------------ payments
create or replace function public.cms_bills_pay(p jsonb)
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare i public.cms_bill_items; per date := date_trunc('month', (p->>'period')::date)::date; y public.cms_bill_payments; v uuid; st text := coalesce(nullif(p->>'status', ''), 'paid');
  base numeric := nullif(p->>'base_amount', '')::numeric; adj numeric := 0; x jsonb; n int := 0;
begin
  select * into i from public.cms_bill_items where id = (p->>'item_id')::uuid;
  if i.id is null then raise exception 'Bill item not found.'; end if;
  if per is null then raise exception 'Choose the month.'; end if;
  select * into y from public.cms_bill_payments where item_id = i.id and period = per for update;
  perform private.cms_require('bills', case when y.id is null then 'C' else 'E' end, private.cms_canon(i.company_code));
  if st not in ('paid', 'part', 'skipped') then raise exception 'Unknown status.'; end if;
  if st = 'skipped' and nullif(btrim(coalesce(p->>'note', '')), '') is null then raise exception 'Say why there is no payment this month.'; end if;
  if st <> 'skipped' and base is null then raise exception 'Enter the bill amount.'; end if;
  for x in select * from jsonb_array_elements(coalesce(p->'adjustments', '[]'::jsonb)) loop
    if nullif(x->>'amount', '') is null then continue; end if;
    if nullif(btrim(coalesce(x->>'reason', '')), '') is null then raise exception 'Give the reason for each adjustment.'; end if;
    adj := adj + (x->>'amount')::numeric;
  end loop;
  if st <> 'skipped' and nullif(p->>'paid_on', '') is null then raise exception 'Enter the date paid.'; end if;
  if i.track_usage and st <> 'skipped' and nullif(p->>'usage', '') is null and coalesce((p->>'usage_required')::boolean, false) then raise exception 'Enter the usage from the bill.'; end if;
  if y.id is null then
    insert into public.cms_bill_payments (item_id, period, status, base_amount, amount, paid_on, reference, method, usage, bill_date, note, source, recorded_by, recorded_by_name, updated_by)
    values (i.id, per, st, case when st = 'skipped' then null else base end, case when st = 'skipped' then null else base + adj end, nullif(p->>'paid_on', '')::date, nullif(p->>'reference', ''),
            coalesce(nullif(p->>'method', ''), i.pay_method), nullif(p->>'usage', '')::numeric, nullif(p->>'bill_date', '')::date, nullif(btrim(coalesce(p->>'note', '')), ''), 'manual', auth.uid(), private.cms_bill_name(), auth.uid())
    returning id into v;
  else
    update public.cms_bill_payments set status = st, base_amount = case when st = 'skipped' then null else base end, amount = case when st = 'skipped' then null else base + adj end,
      paid_on = nullif(p->>'paid_on', '')::date, reference = nullif(p->>'reference', ''), method = coalesce(nullif(p->>'method', ''), method), usage = nullif(p->>'usage', '')::numeric,
      bill_date = nullif(p->>'bill_date', '')::date, note = nullif(btrim(coalesce(p->>'note', '')), ''), updated_by = auth.uid(), updated_at = now() where id = y.id;
    v := y.id;
    delete from public.cms_bill_adjustments where payment_id = v;
  end if;
  for x in select * from jsonb_array_elements(coalesce(p->'adjustments', '[]'::jsonb)) loop
    if nullif(x->>'amount', '') is null then continue; end if;
    n := n + 1;
    insert into public.cms_bill_adjustments (payment_id, amount, reason, sort_order, created_by) values (v, (x->>'amount')::numeric, btrim(x->>'reason'), n, auth.uid());
  end loop;
  perform private.cms_log(case when y.id is null then 'bills.pay' else 'bills.pay_edit' end, 'cms_bill_items', i.id::text, private.cms_canon(i.company_code),
    i.name || ' · ' || to_char(per, 'Mon YYYY') || ': ' || case st when 'skipped' then 'no payment (' || coalesce(p->>'note', '') || ')' else 'RM ' || (base + adj) || case when st = 'part' then ' (part)' else '' end end, p);
  return v;
end $$;

create or replace function public.cms_bills_pay_bulk(p_items uuid[], p_period date, p_paid_on date)
returns int language plpgsql security definer set search_path = public, pg_temp as $$
declare i public.cms_bill_items; per date := date_trunc('month', p_period)::date; n int := 0; ex numeric;
begin
  if p_paid_on is null then raise exception 'Enter the date paid.'; end if;
  for i in select * from public.cms_bill_items where id = any (p_items) loop
    perform private.cms_require('bills', 'C', private.cms_canon(i.company_code));
    if exists (select 1 from public.cms_bill_payments where item_id = i.id and period = per) then continue; end if;
    ex := private.cms_bill_expected(i, per);
    if ex is null then continue; end if;
    insert into public.cms_bill_payments (item_id, period, status, base_amount, amount, paid_on, method, source, recorded_by, recorded_by_name, updated_by)
    values (i.id, per, 'paid', ex, ex, p_paid_on, i.pay_method, 'bulk', auth.uid(), private.cms_bill_name(), auth.uid());
    n := n + 1;
  end loop;
  perform private.cms_log('bills.pay_bulk', 'cms_bill_payments', null, null, n || ' bill(s) marked paid for ' || to_char(per, 'Mon YYYY'), jsonb_build_object('items', p_items, 'paid_on', p_paid_on));
  return n;
end $$;

create or replace function public.cms_bills_pay_undo(p_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare y public.cms_bill_payments; i public.cms_bill_items;
begin
  select * into y from public.cms_bill_payments where id = p_id;
  if y.id is null then raise exception 'Payment not found.'; end if;
  select * into i from public.cms_bill_items where id = y.item_id;
  perform private.cms_require('bills', 'E', private.cms_canon(i.company_code));
  if length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'Give the reason.'; end if;
  perform private.cms_log('bills.pay_undo', 'cms_bill_items', i.id::text, private.cms_canon(i.company_code), i.name || ' · ' || to_char(y.period, 'Mon YYYY') || ': payment removed (' || p_reason || ')',
    to_jsonb(y) || jsonb_build_object('adjustments', (select jsonb_agg(to_jsonb(a)) from public.cms_bill_adjustments a where a.payment_id = y.id)));
  delete from public.cms_bill_payments where id = p_id;
end $$;

-- ------------------------------------------------------------------ files
create or replace function public.cms_bills_file_add(p jsonb)
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare i public.cms_bill_items; v uuid;
begin
  select * into i from public.cms_bill_items where id = (p->>'item_id')::uuid;
  if i.id is null then raise exception 'Bill item not found.'; end if;
  if not (public.cms_can('bills', 'C', private.cms_canon(i.company_code)) or public.cms_can('bills.manage', 'E')) then raise exception 'You cannot add files here.' using errcode = '42501'; end if;
  if coalesce(p->>'path', '') !~ ('^' || i.id::text || '/') then raise exception 'Upload the file first.'; end if;
  insert into public.cms_bill_files (item_id, payment_id, kind, path, name, size, mime, uploaded_by, uploaded_by_name)
  values (i.id, nullif(p->>'payment_id', '')::uuid, coalesce(nullif(p->>'kind', ''), 'bill'), p->>'path', left(p->>'name', 200), nullif(p->>'size', '')::int, nullif(p->>'mime', ''), auth.uid(), private.cms_bill_name())
  returning id into v;
  return v;
end $$;
create or replace function public.cms_bills_file_delete(p_id uuid)
returns text language plpgsql security definer set search_path = public, pg_temp as $$
declare f public.cms_bill_files; i public.cms_bill_items;
begin
  select * into f from public.cms_bill_files where id = p_id; if f.id is null then raise exception 'File not found.'; end if;
  select * into i from public.cms_bill_items where id = f.item_id;
  if not (public.cms_can('bills', 'E', private.cms_canon(i.company_code)) or public.cms_can('bills.manage', 'E')) then raise exception 'You cannot remove files here.' using errcode = '42501'; end if;
  delete from public.cms_bill_files where id = p_id;
  perform private.cms_log('bills.file_delete', 'cms_bill_items', i.id::text, null, i.name || ': file removed (' || coalesce(f.name, f.path) || ')', to_jsonb(f));
  return f.path;
end $$;

-- ------------------------------------------------------------------ notes and follow-ups
create or replace function public.cms_bills_note_add(p_item uuid, p_period date, p_note text, p_follow_up date)
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare i public.cms_bill_items; v uuid;
begin
  select * into i from public.cms_bill_items where id = p_item; if i.id is null then raise exception 'Bill item not found.'; end if;
  perform private.cms_require('bills', 'C', private.cms_canon(i.company_code));
  if nullif(btrim(coalesce(p_note, '')), '') is null then raise exception 'Write the note.'; end if;
  insert into public.cms_bill_notes (item_id, period, note, follow_up, created_by, created_by_name)
  values (p_item, date_trunc('month', p_period)::date, btrim(p_note), p_follow_up, auth.uid(), private.cms_bill_name()) returning id into v;
  return v;
end $$;
create or replace function public.cms_bills_note_done(p_id uuid, p_done boolean default true)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform private.cms_require('bills', 'C');
  update public.cms_bill_notes set done_at = case when p_done then now() end, done_by_name = case when p_done then private.cms_bill_name() end where id = p_id;
end $$;

-- ------------------------------------------------------------------ one bill: details, rates, 24 months, notes, files
create or replace function public.cms_bills_item_get(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare i public.cms_bill_items;
begin
  select * into i from public.cms_bill_items where id = p_id; if i.id is null then raise exception 'Bill item not found.'; end if;
  perform private.cms_require('bills', 'V', private.cms_canon(i.company_code));
  return jsonb_build_object('item', private.cms_bill_item_json(i),
    'rates', (select coalesce(jsonb_agg(to_jsonb(r) order by r.effective_from desc), '[]'::jsonb) from public.cms_bill_rates r where r.item_id = i.id),
    'payments', (select coalesce(jsonb_agg(to_jsonb(y) || jsonb_build_object('adjustments', (select coalesce(jsonb_agg(jsonb_build_object('amount', a.amount, 'reason', a.reason) order by a.sort_order), '[]'::jsonb) from public.cms_bill_adjustments a where a.payment_id = y.id),
        'files', (select count(*) from public.cms_bill_files f where f.payment_id = y.id)) order by y.period desc), '[]'::jsonb) from public.cms_bill_payments y where y.item_id = i.id),
    'notes', (select coalesce(jsonb_agg(to_jsonb(n) order by n.created_at desc), '[]'::jsonb) from public.cms_bill_notes n where n.item_id = i.id),
    'files', (select coalesce(jsonb_agg(to_jsonb(f) order by f.uploaded_at desc), '[]'::jsonb) from public.cms_bill_files f where f.item_id = i.id));
end $$;

-- ------------------------------------------------------------------ data for reports / dashboard / charts (aggregated in the browser)
create or replace function public.cms_bills_data(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare f date := date_trunc('month', p_from)::date; t date := date_trunc('month', p_to)::date;
begin
  perform private.cms_require('bills', 'V');
  if f is null or t is null or t < f then raise exception 'Choose the period.'; end if;
  if (extract(year from t) * 12 + extract(month from t)) - (extract(year from f) * 12 + extract(month from f)) > 120 then raise exception 'Choose up to ten years.'; end if;
  return jsonb_build_object('from', f, 'to', t,
    'payments', (select coalesce(jsonb_agg(jsonb_build_object('i', y.item_id, 'p', y.period, 's', y.status, 'a', y.amount, 'b', y.base_amount, 'u', y.usage, 'd', y.paid_on) order by y.period), '[]'::jsonb)
      from public.cms_bill_payments y join public.cms_bill_items i on i.id = y.item_id where y.period between f and t and public.cms_can('bills', 'V', private.cms_canon(i.company_code))),
    'budgets', (select coalesce(jsonb_agg(to_jsonb(b)), '[]'::jsonb) from public.cms_bill_budgets b where b.year between extract(year from f)::int and extract(year from t)::int),
    'rates', (select coalesce(jsonb_agg(jsonb_build_object('i', r.item_id, 'from', r.effective_from, 'a', r.amount, 'why', r.reason) order by r.effective_from), '[]'::jsonb) from public.cms_bill_rates r),
    'adjustments', (select coalesce(jsonb_agg(jsonb_build_object('i', y.item_id, 'p', y.period, 'a', a.amount, 'r', a.reason) order by y.period), '[]'::jsonb)
      from public.cms_bill_adjustments a join public.cms_bill_payments y on y.id = a.payment_id where y.period between f and t),
    'notes_open', (select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'i', n.item_id, 'note', n.note, 'follow_up', n.follow_up, 'by', n.created_by_name, 'at', n.created_at) order by n.follow_up nulls last), '[]'::jsonb)
      from public.cms_bill_notes n where n.done_at is null));
end $$;

-- ------------------------------------------------------------------ bell: due within the reminder days, overdue, renewals, follow-ups
create or replace function public.cms_bills_reminders()
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare today date := (now() at time zone 'Asia/Kuala_Lumpur')::date; trk date := coalesce((private.cms_bill_set('tracking_from')#>>'{}')::date, '2027-01-01');
  ren int := coalesce((private.cms_bill_set('renewal_days'))::int, 60); due int := 0; over int := 0; ren_n int := 0; fu int := 0; i public.cms_bill_items; m date; dd date;
begin
  if not public.cms_can('bills', 'C') then return null; end if;
  for i in select * from public.cms_bill_items where status = 'active' and public.cms_can('bills', 'V', private.cms_canon(company_code)) loop
    foreach m in array array[date_trunc('month', today)::date, (date_trunc('month', today) - interval '1 month')::date, (date_trunc('month', today) + interval '1 month')::date] loop
      if m < trk or not private.cms_bill_due_in(i, m) or exists (select 1 from public.cms_bill_payments y where y.item_id = i.id and y.period = m) then continue; end if;
      dd := coalesce(private.cms_bill_due_date(i, m), (m + interval '1 month' - interval '1 day')::date);
      if dd < today then over := over + 1; elsif dd - today <= i.remind_days then due := due + 1; end if;
    end loop;
    if coalesce(nullif(i.details->>'tenancy_end', '')::date, nullif(i.details->>'contract_end', '')::date, nullif(i.details->>'last_due', '')::date, i.end_date) between today and today + ren then ren_n := ren_n + 1; end if;
  end loop;
  select count(*) into fu from public.cms_bill_notes n join public.cms_bill_items bi on bi.id = n.item_id where n.done_at is null and n.follow_up is not null and n.follow_up <= today and public.cms_can('bills', 'V', private.cms_canon(bi.company_code));
  return jsonb_build_object('due_soon', due, 'overdue', over, 'renewals', ren_n, 'follow_ups', fu);
end $$;

-- ------------------------------------------------------------------ grants
do $$
declare f text;
begin
  foreach f in array array['cms_bills_setup()', 'cms_bills_category_save(jsonb)', 'cms_bills_premises_save(jsonb)', 'cms_bills_item_save(jsonb)', 'cms_bills_rate_save(uuid,date,numeric,text,boolean)',
    'cms_bills_settings_save(jsonb)', 'cms_bills_budget_save(int,jsonb)', 'cms_bills_month(date)', 'cms_bills_pay(jsonb)', 'cms_bills_pay_bulk(uuid[],date,date)', 'cms_bills_pay_undo(uuid,text)',
    'cms_bills_file_add(jsonb)', 'cms_bills_file_delete(uuid)', 'cms_bills_note_add(uuid,date,text,date)', 'cms_bills_note_done(uuid,boolean)', 'cms_bills_item_get(uuid)', 'cms_bills_data(date,date)', 'cms_bills_reminders()'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;
