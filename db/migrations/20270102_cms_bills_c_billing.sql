-- Company Bills: billing month vs payment month, bills received before they are paid, reminders per category and month,
-- "brought forward" review with split back (CLC 2 Jan 2027).
-- * Billing cycle start day and "paid in" (0 = the same month as the bill, 1 = the month after) per category, changeable per bill.
--   TNB: cycle 23rd to 22nd, due the 21st of the next month. SAJ: bill on the 21st, due the 20th of the next month.
-- * A bill can be recorded when it arrives (status 'billed': bill amount, arrears, bill date, due date, usage) and paid later.
-- * The month board shows either what falls due in a month (view 'due') or the bills of a billing month (view 'bill').
-- * Bell lines such as "December 2026 TNB bills: 4 of 11 not updated in the system / 3 not paid yet".

alter table public.cms_bill_categories add column if not exists cycle_day int check (cycle_day between 1 and 31);
alter table public.cms_bill_categories add column if not exists pay_offset int check (pay_offset in (0, 1));
alter table public.cms_bill_items add column if not exists cycle_day int check (cycle_day between 1 and 31);
alter table public.cms_bill_items add column if not exists pay_offset int check (pay_offset in (0, 1));
alter table public.cms_bill_payments add column if not exists arrears numeric(12,2);
alter table public.cms_bill_payments add column if not exists due_on date;
alter table public.cms_bill_payments add column if not exists bill_no text;
alter table public.cms_bill_payments add column if not exists bill jsonb;
alter table public.cms_bill_payments drop constraint if exists cms_bill_payments_status_check;
alter table public.cms_bill_payments add constraint cms_bill_payments_status_check check (status in ('paid', 'part', 'skipped', 'paid_unknown', 'billed'));

create or replace function private.cms_bill_offset(i public.cms_bill_items) returns int language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(i.pay_offset, c.pay_offset, t.pay_offset, 0) from public.cms_bill_categories c left join public.cms_bill_categories t on t.id = c.parent_id where c.id = i.category_id
$$;
create or replace function private.cms_bill_cycle(i public.cms_bill_items) returns int language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(i.cycle_day, c.cycle_day, t.cycle_day) from public.cms_bill_categories c left join public.cms_bill_categories t on t.id = c.parent_id where c.id = i.category_id
$$;
-- due date of the bill of billing month p: the due day in that month, or in the month after when the bill is paid the month after
create or replace function private.cms_bill_due_date(i public.cms_bill_items, p date) returns date language sql stable security definer set search_path = public, pg_temp as $$
  select case when d is null then null else (m + (least(d, extract(day from (m + interval '1 month' - interval '1 day'))::int) - 1))::date end
  from (select private.cms_bill_due_day(i) d, (p + make_interval(months => private.cms_bill_offset(i)))::date m) x
$$;
-- the day a bill of billing month p is normally issued: the cycle day of that month, else its last day
create or replace function private.cms_bill_issue_date(i public.cms_bill_items, p date) returns date language sql stable security definer set search_path = public, pg_temp as $$
  select case when c is null then (p + interval '1 month' - interval '1 day')::date else (p + (least(c, extract(day from (p + interval '1 month' - interval '1 day'))::int) - 1))::date end
  from (select private.cms_bill_cycle(i) c) x
$$;
revoke all on function private.cms_bill_offset(public.cms_bill_items), private.cms_bill_cycle(public.cms_bill_items), private.cms_bill_due_date(public.cms_bill_items, date), private.cms_bill_issue_date(public.cms_bill_items, date) from public, anon, authenticated;

-- ------------------------------------------------------------------ month board
drop function if exists public.cms_bills_month(date);
create or replace function public.cms_bills_month(p_period date, p_view text default 'bill')
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare p date := date_trunc('month', coalesce(p_period, (now() at time zone 'Asia/Kuala_Lumpur')::date))::date; today date := (now() at time zone 'Asia/Kuala_Lumpur')::date;
  trk date := coalesce((private.cms_bill_set('tracking_from')#>>'{}')::date, '2027-01-01'); res jsonb := '[]'::jsonb; i public.cms_bill_items; y public.cms_bill_payments;
  bp date; dd date; idt date; st text; ex numeric; rm int; adj numeric;
begin
  perform private.cms_require('bills', 'V');
  if coalesce(p_view, 'bill') not in ('bill', 'due') then raise exception 'Unknown view.'; end if;
  for i in select * from public.cms_bill_items where public.cms_can('bills', 'V', private.cms_canon(company_code)) order by sort_order, name loop
    bp := case when p_view = 'due' then (p - make_interval(months => private.cms_bill_offset(i)))::date else p end;
    y := null; select * into y from public.cms_bill_payments where item_id = i.id and period = bp;
    if y.id is null and (i.status = 'paused' or not private.cms_bill_due_in(i, bp)) then continue; end if;
    dd := coalesce(y.due_on, private.cms_bill_due_date(i, bp)); idt := private.cms_bill_issue_date(i, bp); ex := private.cms_bill_expected(i, bp); rm := private.cms_bill_remind(i);
    adj := case when y.id is not null then (select coalesce(sum(amount), 0) from public.cms_bill_adjustments a where a.payment_id = y.id) end;
    st := case when y.id is not null and y.status <> 'billed' then y.status
               when y.id is null and bp < trk then 'not_recorded'
               when y.id is null and i.amount_varies and today < idt then 'awaiting'
               when dd is not null and dd < today then 'overdue'
               when dd is null and (bp + make_interval(months => private.cms_bill_offset(i) + 1))::date <= today then 'overdue'
               when y.id is null and i.amount_varies then 'no_bill'
               when dd is not null and dd - today <= rm then 'due_soon'
               when y.id is not null then 'to_pay'
               else 'upcoming' end;
    res := res || jsonb_build_object('item_id', i.id, 'period', bp, 'name', i.name, 'category_id', i.category_id, 'premises_id', i.premises_id, 'company_code', i.company_code, 'account_no', i.account_no,
      'provider', i.provider, 'pay_method', i.pay_method, 'frequency', i.frequency, 'due_date', dd, 'due_own', i.due_day is not null, 'remind', rm, 'issue_date', idt, 'pay_offset', private.cms_bill_offset(i),
      'expected', ex, 'varies', i.amount_varies, 'track_usage', i.track_usage, 'usage_unit', i.usage_unit,
      'bill_amount', case when y.id is not null and y.status <> 'skipped' and y.base_amount is not null then y.base_amount + coalesce(adj, 0) when y.id is null and not i.amount_varies then ex end,
      'estimate', case when y.id is null and i.amount_varies then ex end,
      'billed', y.status = 'billed', 'status', st, 'payment', case when y.id is not null then to_jsonb(y) || jsonb_build_object(
          'adjustments', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'amount', a.amount, 'reason', a.reason) order by a.sort_order, a.created_at), '[]'::jsonb) from public.cms_bill_adjustments a where a.payment_id = y.id),
          'files', (select coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'kind', f.kind, 'name', f.name, 'path', f.path) order by f.uploaded_at), '[]'::jsonb) from public.cms_bill_files f where f.payment_id = y.id)) end,
      'unusual', case when y.id is not null and y.status <> 'skipped' then private.cms_bill_unusual(i, bp, y.base_amount) end,
      'unusual_usage', case when y.id is not null and i.track_usage and y.usage is not null then private.cms_bill_unusual(i, bp, y.usage, true) end,
      'notes_open', (select count(*) from public.cms_bill_notes n where n.item_id = i.id and n.done_at is null),
      'differs', case when y.id is not null and y.status in ('paid', 'part') and not i.amount_varies and ex is not null and y.base_amount is not null and y.base_amount <> ex then true else false end);
  end loop;
  return jsonb_build_object('period', p, 'view', coalesce(p_view, 'bill'), 'today', today, 'tracking_from', trk, 'rows', res);
end $$;
revoke all on function public.cms_bills_month(date, text) from public, anon;
grant execute on function public.cms_bills_month(date, text) to authenticated;

-- ------------------------------------------------------------------ record a bill when it arrives (paid later)
create or replace function public.cms_bills_bill(p jsonb)
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare i public.cms_bill_items; per date := date_trunc('month', (p->>'period')::date)::date; y public.cms_bill_payments; v uuid; base numeric := nullif(p->>'base_amount', '')::numeric;
begin
  select * into i from public.cms_bill_items where id = (p->>'item_id')::uuid;
  if i.id is null then raise exception 'Bill item not found.'; end if;
  if per is null then raise exception 'Choose the billing month.'; end if;
  perform private.cms_require('bills', 'C', private.cms_canon(i.company_code));
  select * into y from public.cms_bill_payments where item_id = i.id and period = per for update;
  if y.id is null then
    if base is null then raise exception 'Enter the bill amount.'; end if;
    insert into public.cms_bill_payments (item_id, period, status, base_amount, amount, arrears, bill_date, due_on, bill_no, usage, bill, note, source, recorded_by, recorded_by_name, updated_by)
    values (i.id, per, 'billed', base, null, nullif(p->>'arrears', '')::numeric, nullif(p->>'bill_date', '')::date, nullif(p->>'due_on', '')::date, nullif(p->>'bill_no', ''), nullif(p->>'usage', '')::numeric,
            case when jsonb_typeof(p->'bill') = 'object' then p->'bill' end, nullif(btrim(coalesce(p->>'note', '')), ''), coalesce(nullif(p->>'source', ''), 'manual'), auth.uid(), private.cms_bill_name(), auth.uid())
    returning id into v;
  elsif y.status = 'billed' then
    update public.cms_bill_payments set base_amount = coalesce(base, base_amount), arrears = nullif(p->>'arrears', '')::numeric, bill_date = nullif(p->>'bill_date', '')::date, due_on = nullif(p->>'due_on', '')::date,
      bill_no = nullif(p->>'bill_no', ''), usage = nullif(p->>'usage', '')::numeric, bill = coalesce(case when jsonb_typeof(p->'bill') = 'object' then p->'bill' end, bill),
      note = coalesce(nullif(btrim(coalesce(p->>'note', '')), ''), note), updated_by = auth.uid(), updated_at = now() where id = y.id;
    v := y.id;
  else
    -- already paid or recorded: keep the amounts, fill in the bill's details that are missing
    update public.cms_bill_payments set arrears = coalesce(arrears, nullif(p->>'arrears', '')::numeric), bill_date = coalesce(bill_date, nullif(p->>'bill_date', '')::date), due_on = coalesce(due_on, nullif(p->>'due_on', '')::date),
      bill_no = coalesce(bill_no, nullif(p->>'bill_no', '')), usage = coalesce(usage, nullif(p->>'usage', '')::numeric), bill = coalesce(bill, case when jsonb_typeof(p->'bill') = 'object' then p->'bill' end),
      updated_by = auth.uid(), updated_at = now() where id = y.id;
    v := y.id;
  end if;
  perform private.cms_log('bills.bill', 'cms_bill_items', i.id::text, private.cms_canon(i.company_code), i.name || ' · ' || to_char(per, 'Mon YYYY') || ': bill ' || coalesce('RM ' || base, 'details') || ' recorded', p);
  return v;
end $$;
revoke all on function public.cms_bills_bill(jsonb) from public, anon;
grant execute on function public.cms_bills_bill(jsonb) to authenticated;

-- paying a bill that was recorded as received needs "record" (not "change"); bulk pay pays received bills at their bill amount
do $$
declare d text;
begin
  d := pg_get_functiondef('public.cms_bills_pay(jsonb)'::regprocedure);
  d := replace(d, $x$case when y.id is null then 'C' else 'E' end$x$, $x$case when y.id is null or y.status = 'billed' then 'C' else 'E' end$x$);
  if position('y.status = ''billed''' in d) = 0 then raise exception 'pay: anchor missing'; end if;
  execute d;
  d := pg_get_functiondef('private.cms_bill_unusual(public.cms_bill_items,date,numeric,boolean)'::regprocedure);
  d := replace(d, $x$y0.status in ('paid', 'part')$x$, $x$y0.status in ('paid', 'part', 'billed')$x$);
  if position('''billed''' in d) = 0 then raise exception 'unusual: anchor missing'; end if;
  execute d;
  d := pg_get_functiondef('public.cms_bills_data(date,date)'::regprocedure);
  d := replace(d, $x$'a', y.amount,$x$, $x$'a', case when y.status = 'billed' then y.base_amount + coalesce((select sum(a2.amount) from public.cms_bill_adjustments a2 where a2.payment_id = y.id), 0) else y.amount end, 'ar', y.arrears,$x$);
  if position('''ar''' in d) = 0 then raise exception 'data: anchor missing'; end if;
  execute d;
  d := pg_get_functiondef('public.cms_bills_item_save(jsonb)'::regprocedure);
  d := replace(d, $x$details, note, sort_order, created_by, updated_by)$x$, $x$details, note, sort_order, created_by, updated_by, cycle_day, pay_offset)$x$);
  d := replace(d, $x$coalesce(nullif(p->>'sort_order', '')::int, 100), auth.uid(), auth.uid())$x$, $x$coalesce(nullif(p->>'sort_order', '')::int, 100), auth.uid(), auth.uid(), nullif(p->>'cycle_day', '')::int, nullif(p->>'pay_offset', '')::int)$x$);
  d := replace(d, $x$sort_order = coalesce(nullif(p->>'sort_order', '')::int, sort_order), updated_at = now()$x$, $x$sort_order = coalesce(nullif(p->>'sort_order', '')::int, sort_order), cycle_day = nullif(p->>'cycle_day', '')::int, pay_offset = nullif(p->>'pay_offset', '')::int, updated_at = now()$x$);
  if (length(d) - length(replace(d, 'pay_offset', ''))) / 10 < 4 then raise exception 'item_save: anchor missing'; end if;
  execute d;
  d := pg_get_functiondef('public.cms_bills_category_save(jsonb)'::regprocedure);
  d := replace(d, $x$due_day, remind_days, updated_by)$x$, $x$due_day, remind_days, cycle_day, pay_offset, updated_by)$x$);
  d := replace(d, $x$dd, rd, auth.uid())$x$, $x$dd, rd, nullif(p->>'cycle_day', '')::int, nullif(p->>'pay_offset', '')::int, auth.uid())$x$);
  d := replace(d, $x$due_day = dd, remind_days = rd,$x$, $x$due_day = dd, remind_days = rd, cycle_day = nullif(p->>'cycle_day', '')::int, pay_offset = nullif(p->>'pay_offset', '')::int,$x$);
  if (length(d) - length(replace(d, 'pay_offset', ''))) / 10 < 4 then raise exception 'category_save: anchor missing'; end if;
  execute d;
  d := pg_get_functiondef('public.cms_bills_category_apply(uuid,boolean,boolean)'::regprocedure);
  d := replace(d, $x$set due_day = case when p_due then null else i.due_day end,$x$, $x$set due_day = case when p_due then null else i.due_day end, cycle_day = case when p_due then null else i.cycle_day end, pay_offset = case when p_due then null else i.pay_offset end,$x$);
  d := replace(d, $x$(p_due and i.due_day is not null)$x$, $x$(p_due and (i.due_day is not null or i.cycle_day is not null or i.pay_offset is not null))$x$);
  if position('i.pay_offset is not null' in d) = 0 then raise exception 'apply: anchor missing'; end if;
  execute d;
end $$;

create or replace function public.cms_bills_pay_bulk(p_items uuid[], p_period date, p_paid_on date)
returns int language plpgsql security definer set search_path = public, pg_temp as $$
declare i public.cms_bill_items; per date := date_trunc('month', p_period)::date; n int := 0; ex numeric; y public.cms_bill_payments;
begin
  if p_paid_on is null then raise exception 'Enter the date paid.'; end if;
  for i in select * from public.cms_bill_items where id = any (p_items) loop
    perform private.cms_require('bills', 'C', private.cms_canon(i.company_code));
    y := null; select * into y from public.cms_bill_payments where item_id = i.id and period = per;
    if y.id is not null then
      if y.status <> 'billed' then continue; end if;
      update public.cms_bill_payments set status = 'paid', amount = base_amount + coalesce((select sum(amount) from public.cms_bill_adjustments a where a.payment_id = y.id), 0), paid_on = p_paid_on,
        method = coalesce(method, i.pay_method), updated_by = auth.uid(), updated_at = now() where id = y.id;
      n := n + 1; continue;
    end if;
    if i.amount_varies then continue; end if;
    ex := private.cms_bill_expected(i, per);
    if ex is null then continue; end if;
    insert into public.cms_bill_payments (item_id, period, status, base_amount, amount, paid_on, method, source, recorded_by, recorded_by_name, updated_by)
    values (i.id, per, 'paid', ex, ex, p_paid_on, i.pay_method, 'bulk', auth.uid(), private.cms_bill_name(), auth.uid());
    n := n + 1;
  end loop;
  perform private.cms_log('bills.pay_bulk', 'cms_bill_payments', null, null, n || ' bill(s) marked paid for ' || to_char(per, 'Mon YYYY'), jsonb_build_object('items', p_items, 'paid_on', p_paid_on));
  return n;
end $$;

-- ------------------------------------------------------------------ bell
create or replace function public.cms_bills_reminders()
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare today date := (now() at time zone 'Asia/Kuala_Lumpur')::date; cur date := date_trunc('month', today)::date; trk date := coalesce((private.cms_bill_set('tracking_from')#>>'{}')::date, '2027-01-01');
  ren int := coalesce((private.cms_bill_set('renewal_days'))::int, 60); due int := 0; over int := 0; ren_n int := 0; fu int := 0; i public.cms_bill_items; y public.cms_bill_payments; m date; dd date; k int;
  grp jsonb := '{}'::jsonb; key text; g jsonb;
begin
  if not public.cms_can('bills', 'C') then return null; end if;
  for i in select * from public.cms_bill_items where status = 'active' and public.cms_can('bills', 'V', private.cms_canon(company_code)) loop
    for k in 0..3 loop
      m := (cur - make_interval(months => k))::date;
      if m < trk or not private.cms_bill_due_in(i, m) then continue; end if;
      y := null; select * into y from public.cms_bill_payments where item_id = i.id and period = m;
      if y.id is not null and y.status <> 'billed' then continue; end if;
      if i.amount_varies then
        -- one line per sub-category and billing month: bills not in the system (from 3 days after the usual bill date) and bills received but not paid
        if y.id is null and today < private.cms_bill_issue_date(i, m) + 3 then continue; end if;
        key := i.category_id::text || '|' || m::text; g := coalesce(grp->key, jsonb_build_object('cat', (select name from public.cms_bill_categories where id = i.category_id), 'period', m, 'missing', 0, 'unpaid', 0, 'of', 0));
        g := jsonb_set(g, array[case when y.id is null then 'missing' else 'unpaid' end], to_jsonb(((g->>case when y.id is null then 'missing' else 'unpaid' end)::int + 1)));
        grp := jsonb_set(grp, array[key], g);
      end if;
      dd := coalesce(y.due_on, private.cms_bill_due_date(i, m), (m + make_interval(months => private.cms_bill_offset(i) + 1) - interval '1 day')::date);
      if dd < today then over := over + 1; elsif dd - today <= private.cms_bill_remind(i) and (y.id is not null or not i.amount_varies) then due := due + 1; end if;
    end loop;
    if (cur + interval '1 month')::date >= trk and private.cms_bill_due_in(i, (cur + interval '1 month')::date) and not i.amount_varies
       and not exists (select 1 from public.cms_bill_payments y2 where y2.item_id = i.id and y2.period = (cur + interval '1 month')::date) then
      dd := private.cms_bill_due_date(i, (cur + interval '1 month')::date);
      if dd is not null and dd - today <= private.cms_bill_remind(i) then due := due + 1; end if;
    end if;
    if coalesce(nullif(i.details->>'tenancy_end', '')::date, nullif(i.details->>'contract_end', '')::date, nullif(i.details->>'last_due', '')::date, i.end_date) between today and today + ren then ren_n := ren_n + 1; end if;
  end loop;
  -- totals per group (how many bills of that sub-category fall in that month)
  for key in select jsonb_object_keys(grp) loop
    g := grp->key;
    g := jsonb_set(g, '{of}', to_jsonb((select count(*) from public.cms_bill_items x where x.category_id = split_part(key, '|', 1)::uuid and x.status = 'active' and private.cms_bill_due_in(x, split_part(key, '|', 2)::date))));
    grp := jsonb_set(grp, array[key], g);
  end loop;
  select count(*) into fu from public.cms_bill_notes n join public.cms_bill_items bi on bi.id = n.item_id where n.done_at is null and n.follow_up is not null and n.follow_up <= today and public.cms_can('bills', 'V', private.cms_canon(bi.company_code));
  return jsonb_build_object('due_soon', due, 'overdue', over, 'renewals', ren_n, 'follow_ups', fu,
    'lines', (select coalesce(jsonb_agg(v order by v->>'period', v->>'cat'), '[]'::jsonb) from jsonb_each(grp) e(k, v)));
end $$;

-- ------------------------------------------------------------------ "brought forward?" review: split back or dismiss
create or replace function public.cms_bills_split_back(p_item uuid, p_missed date, p_next date, p_share numeric)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare i public.cms_bill_items; nx public.cms_bill_payments; ms public.cms_bill_payments; pm date := date_trunc('month', p_missed)::date; pn date := date_trunc('month', p_next)::date;
begin
  select * into i from public.cms_bill_items where id = p_item; if i.id is null then raise exception 'Bill item not found.'; end if;
  perform private.cms_require('bills', 'E', private.cms_canon(i.company_code));
  if pm >= pn then raise exception 'The missed month must be before the month it was paid with.'; end if;
  select * into nx from public.cms_bill_payments where item_id = i.id and period = pn for update;
  if nx.id is null or nx.status not in ('paid', 'part') or nx.amount is null then raise exception 'The later month has no paid amount.'; end if;
  if p_share is null or p_share <= 0 or p_share >= nx.amount then raise exception 'The amount to move back must be more than 0 and less than RM %.', nx.amount; end if;
  select * into ms from public.cms_bill_payments where item_id = i.id and period = pm for update;
  if ms.id is not null and ms.status not in ('skipped') then raise exception 'The missed month already has a payment.'; end if;
  if ms.id is null then
    insert into public.cms_bill_payments (item_id, period, status, base_amount, amount, paid_on, method, note, source, recorded_by, recorded_by_name, updated_by)
    values (i.id, pm, 'paid', p_share, p_share, nx.paid_on, nx.method, 'Brought forward: paid together with ' || to_char(pn, 'Mon YYYY') || ' (split back)', 'manual', auth.uid(), private.cms_bill_name(), auth.uid());
  else
    update public.cms_bill_payments set status = 'paid', base_amount = p_share, amount = p_share, paid_on = nx.paid_on, method = nx.method,
      note = 'Brought forward: paid together with ' || to_char(pn, 'Mon YYYY') || ' (split back)' || coalesce(' · was: ' || note, ''), updated_by = auth.uid(), updated_at = now() where id = ms.id;
  end if;
  update public.cms_bill_payments set base_amount = coalesce(base_amount, amount) - p_share, amount = amount - p_share,
    note = concat_ws(' · ', note, 'RM ' || p_share || ' moved back to ' || to_char(pm, 'Mon YYYY') || ' (brought forward)'), updated_by = auth.uid(), updated_at = now() where id = nx.id;
  perform private.cms_log('bills.split_back', 'cms_bill_items', i.id::text, private.cms_canon(i.company_code),
    i.name || ': RM ' || p_share || ' of ' || to_char(pn, 'Mon YYYY') || ' moved back to ' || to_char(pm, 'Mon YYYY'), jsonb_build_object('next_before', to_jsonb(nx), 'missed_before', to_jsonb(ms)));
end $$;
create or replace function public.cms_bills_bf_dismiss(p_item uuid, p_period date)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare k text := p_item::text || '|' || date_trunc('month', p_period)::date::text;
begin
  perform private.cms_require('bills', 'E');
  insert into public.cms_bill_settings (key, value, updated_at, updated_by) values ('bf_dismissed', jsonb_build_array(k), now(), auth.uid())
  on conflict (key) do update set value = case when public.cms_bill_settings.value ? k then public.cms_bill_settings.value else public.cms_bill_settings.value || jsonb_build_array(k) end, updated_at = now(), updated_by = auth.uid();
  perform private.cms_log('bills.bf_dismiss', 'cms_bill_items', p_item::text, null, 'Not brought forward: ' || to_char(p_period, 'Mon YYYY'), null);
end $$;
revoke all on function public.cms_bills_split_back(uuid, date, date, numeric), public.cms_bills_bf_dismiss(uuid, date) from public, anon;
grant execute on function public.cms_bills_split_back(uuid, date, date, numeric), public.cms_bills_bf_dismiss(uuid, date) to authenticated;

-- defaults: utilities and telco are paid the month after the bill
update public.cms_bill_categories set pay_offset = 1, due_day = 7 where parent_id is null and kind in ('utility', 'telco') and pay_offset is null;
update public.cms_bill_categories set cycle_day = 23, due_day = 21 where name = 'Electricity (TNB)' and cycle_day is null;
update public.cms_bill_categories set cycle_day = 21, due_day = 20 where name = 'Water (SAJ)' and cycle_day is null;
