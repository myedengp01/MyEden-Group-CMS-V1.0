-- v2026.12.05-20:40 · Bank list A–Z, and "Add new bank" from Bank & statutory numbers (CLC 5 Dec 2026)
-- New: public.cms_bank_add(p_label) — adds a bank to eppd_lookups (category 'bank'); an existing one with the same name
--      (case/space-insensitive) is returned instead (switched back on if it was off). Needs People Edit + See bank.
-- Changed: cms_person_private_get lists banks A–Z by name. Nothing is deleted or renamed.
create or replace function public.cms_bank_add(p_label text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare v_label text := regexp_replace(btrim(coalesce(p_label, '')), '\s+', ' ', 'g'); v_code text; base text; n int := 1; ex public.eppd_lookups;
begin
  if not (public.cms_can('people', 'E') and public.cms_can('people.bank', 'V')) then raise exception 'Adding a bank needs People edit and "See bank".'; end if;
  if length(v_label) < 2 or length(v_label) > 60 then raise exception 'Type the bank name (2–60 characters).'; end if;
  select * into ex from public.eppd_lookups where category = 'bank'
    and (lower(regexp_replace(label, '\s+', '', 'g')) = lower(regexp_replace(v_label, '\s+', '', 'g')) or upper(code) = upper(regexp_replace(v_label, '[^A-Za-z0-9]', '', 'g'))) limit 1;
  if ex.code is not null then
    if not ex.is_active then update public.eppd_lookups set is_active = true where category = 'bank' and code = ex.code;
      perform private.cms_log('lookup.bank_add', 'eppd_lookups', 'bank:' || ex.code, null, 'Bank switched back on: ' || ex.label, jsonb_build_object('code', ex.code)); end if;
    return jsonb_build_object('code', ex.code, 'label', ex.label, 'existed', true);
  end if;
  base := left(upper(regexp_replace(v_label, '[^A-Za-z0-9]', '', 'g')), 12); if base = '' then base := 'BANK'; end if;
  v_code := base;
  while exists (select 1 from public.eppd_lookups where category = 'bank' and code = v_code) loop n := n + 1; v_code := base || n; end loop;
  insert into public.eppd_lookups (category, code, label, sort_order, is_active) values ('bank', v_code, v_label, 90, true);
  perform private.cms_log('lookup.bank_add', 'eppd_lookups', 'bank:' || v_code, null, 'Bank added to the list: ' || v_label, jsonb_build_object('code', v_code, 'label', v_label));
  return jsonb_build_object('code', v_code, 'label', v_label, 'existed', false);
end $$;
revoke all on function public.cms_bank_add(text) from public, anon;
grant execute on function public.cms_bank_add(text) to authenticated;

do $$ declare d text; begin
  select pg_get_functiondef('public.cms_person_private_get(uuid)'::regprocedure) into d;
  if position('order by sort_order, label) from public.eppd_lookups where category = ''bank''' in d) = 0 then raise exception 'cms_person_private_get has changed; not patched'; end if;
  execute replace(d, 'order by sort_order, label) from public.eppd_lookups where category = ''bank''', 'order by lower(label)) from public.eppd_lookups where category = ''bank''');
end $$;
