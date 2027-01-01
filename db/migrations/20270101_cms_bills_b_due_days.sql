-- Company Bills: default due day and reminder days per category (CLC 1 Jan 2027).
-- A bill follows its sub-category's, then its main category's default unless it has its own day (cms_bill_items.due_day).
-- Rental: due on the 7th (the last day), reminder 4 days before. Utilities, Telco, Loans: end of the month (31 = last day) until set.
-- Reminder days: the bill's own, else the category's, else the setting (7).

alter table public.cms_bill_categories add column if not exists due_day int check (due_day between 1 and 31);
alter table public.cms_bill_categories add column if not exists remind_days int check (remind_days between 0 and 60);
alter table public.cms_bill_items alter column remind_days drop not null;
alter table public.cms_bill_items alter column remind_days drop default;

-- effective due day and reminder days
create or replace function private.cms_bill_due_day(i public.cms_bill_items) returns int language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(i.due_day, c.due_day, t.due_day) from public.cms_bill_categories c left join public.cms_bill_categories t on t.id = c.parent_id where c.id = i.category_id
$$;
create or replace function private.cms_bill_remind(i public.cms_bill_items) returns int language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(i.remind_days, (select coalesce(c.remind_days, t.remind_days) from public.cms_bill_categories c left join public.cms_bill_categories t on t.id = c.parent_id where c.id = i.category_id),
                  (private.cms_bill_set('remind_days'))::int, 7)
$$;
create or replace function private.cms_bill_due_date(i public.cms_bill_items, p date) returns date language sql stable security definer set search_path = public, pg_temp as $$
  select case when d is null then null else (p + (least(d, extract(day from (p + interval '1 month' - interval '1 day'))::int) - 1))::date end
  from (select private.cms_bill_due_day(i) d) x
$$;
revoke all on function private.cms_bill_due_day(public.cms_bill_items), private.cms_bill_remind(public.cms_bill_items), private.cms_bill_due_date(public.cms_bill_items, date) from public, anon, authenticated;

-- month board, bell and bill save use the effective values (edits of the functions from 20270101_cms_bills_a.sql)
do $$
declare d text;
begin
  d := pg_get_functiondef('public.cms_bills_month(date)'::regprocedure);
  d := replace(d, 'dd - today <= i.remind_days', 'dd - today <= private.cms_bill_remind(i)');
  d := replace(d, $x$'due_date', dd,$x$, $x$'due_date', dd, 'due_own', i.due_day is not null, 'remind', private.cms_bill_remind(i),$x$);
  if position('cms_bill_remind' in d) = 0 or position('due_own' in d) = 0 then raise exception 'month: anchor missing'; end if;
  execute d;
  d := pg_get_functiondef('public.cms_bills_reminders()'::regprocedure);
  d := replace(d, 'dd - today <= i.remind_days', 'dd - today <= private.cms_bill_remind(i)');
  if position('cms_bill_remind' in d) = 0 then raise exception 'reminders: anchor missing'; end if;
  execute d;
  d := pg_get_functiondef('public.cms_bills_item_save(jsonb)'::regprocedure);
  d := replace(d, $x$coalesce(nullif(p->>'remind_days', '')::int, (private.cms_bill_set('remind_days'))::int, 7)$x$, $x$nullif(p->>'remind_days', '')::int$x$);
  d := replace(d, $x$remind_days = coalesce(nullif(p->>'remind_days', '')::int, remind_days)$x$, $x$remind_days = nullif(p->>'remind_days', '')::int$x$);
  if position('cms_bill_set(''remind_days'')' in d) > 0 or position('coalesce(nullif(p->>''remind_days''' in d) > 0 then raise exception 'item_save: anchor missing'; end if;
  execute d;
end $$;

create or replace function public.cms_bills_category_save(p jsonb)
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare v uuid := nullif(p->>'id', '')::uuid; par uuid := nullif(p->>'parent_id', '')::uuid; nm text := nullif(btrim(coalesce(p->>'name', '')), ''); k text := coalesce(nullif(p->>'kind', ''), 'other');
  dd int := nullif(p->>'due_day', '')::int; rd int := nullif(p->>'remind_days', '')::int;
begin
  perform private.cms_require('bills.manage', 'E');
  if nm is null then raise exception 'Give the category a name.'; end if;
  if k not in ('rental', 'utility', 'telco', 'loan', 'other') then raise exception 'Unknown category type.'; end if;
  if par is not null and (par = v or exists (select 1 from public.cms_bill_categories where id = par and parent_id is not null)) then raise exception 'A sub-category sits under a main category.'; end if;
  if dd is not null and (dd < 1 or dd > 31) then raise exception 'The due day is 1 to 31 (31 = end of the month).'; end if;
  if rd is not null and (rd < 0 or rd > 60) then raise exception 'Reminder days are 0 to 60.'; end if;
  if v is null then
    insert into public.cms_bill_categories (parent_id, name, kind, color, icon, usage_unit, sort_order, active, due_day, remind_days, updated_by)
    values (par, nm, k, nullif(p->>'color', ''), nullif(p->>'icon', ''), nullif(p->>'usage_unit', ''), coalesce(nullif(p->>'sort_order', '')::int, 100), coalesce((p->>'active')::boolean, true), dd, rd, auth.uid())
    returning id into v;
  else
    update public.cms_bill_categories set parent_id = par, name = nm, kind = k, color = nullif(p->>'color', ''), icon = nullif(p->>'icon', ''), usage_unit = nullif(p->>'usage_unit', ''),
      sort_order = coalesce(nullif(p->>'sort_order', '')::int, sort_order), active = coalesce((p->>'active')::boolean, active), due_day = dd, remind_days = rd, updated_at = now(), updated_by = auth.uid() where id = v;
    if not found then raise exception 'Category not found.'; end if;
  end if;
  perform private.cms_log('bills.category', 'cms_bill_categories', v::text, null, 'Bill category saved: ' || nm, p);
  return v;
end $$;

-- every bill in a category (and its sub-categories) follows the category default again: own due day / reminder days cleared
create or replace function public.cms_bills_category_apply(p_id uuid, p_due boolean default true, p_remind boolean default true)
returns int language plpgsql security definer set search_path = public, pg_temp as $$
declare c public.cms_bill_categories; n int;
begin
  perform private.cms_require('bills.manage', 'E');
  select * into c from public.cms_bill_categories where id = p_id; if c.id is null then raise exception 'Category not found.'; end if;
  perform private.cms_log('bills.category_apply', 'cms_bill_categories', c.id::text, null, 'Bills in ' || c.name || ' follow the category due day / reminder again',
    jsonb_build_object('due', p_due, 'remind', p_remind, 'before', (select jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'due_day', i.due_day, 'remind_days', i.remind_days))
      from public.cms_bill_items i where i.category_id = c.id or i.category_id in (select id from public.cms_bill_categories where parent_id = c.id))));
  update public.cms_bill_items i set due_day = case when p_due then null else i.due_day end, remind_days = case when p_remind then null else i.remind_days end, updated_at = now(), updated_by = auth.uid()
   where (i.category_id = c.id or i.category_id in (select id from public.cms_bill_categories where parent_id = c.id))
     and ((p_due and i.due_day is not null) or (p_remind and i.remind_days is not null));
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.cms_bills_category_apply(uuid, boolean, boolean) from public, anon;
grant execute on function public.cms_bills_category_apply(uuid, boolean, boolean) to authenticated;

-- defaults (a new install; on the live project they were set together with the data correction below)
update public.cms_bill_categories set due_day = 7, remind_days = 4 where parent_id is null and kind = 'rental' and due_day is null;
update public.cms_bill_categories set due_day = 31 where parent_id is null and kind in ('utility', 'telco', 'loan') and due_day is null;
