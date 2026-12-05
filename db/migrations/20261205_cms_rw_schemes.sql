-- MyEden Group CMS V1.0 · v2026.12.05 · Reward schemes open / closed, with an announcement (CLC 5 Dec 2026)
-- Each scheme on My Rewards (Full Attendance 'att', Referral 'ref', Awards nominations 'awards') can be closed by management:
--   close_after: the last day staff may still apply (normally the end of the chosen month); closed from the next day
--   reopen_on:   optional; open again from that day
--   announcement: shown on the scheme's card for everyone, open or closed
-- While closed, new applications / referrals / nominations are refused (also HR's late attendance application and recorded
-- referrals). Applications already sent carry on through checking and approval as normal.
-- New special permission "Manage reward schemes" (rewards.schemes), Admin by default. Safe to run again.

insert into public.cms_modules (code, label, grp, phase, sort_order, kind, parent, acts, description, from_phase, locked)
select 'rewards.schemes', 'Manage reward schemes', m.grp, 0, 1031, 'special', 'rewards', 'V',
       'Open or close reward schemes (Full Attendance, Referral, Awards) and edit their announcements', null, false
from public.cms_modules m where m.code = 'rewards'
on conflict (code) do nothing;
insert into public.cms_role_permissions (role_code, module_code, actions) values ('admin', 'rewards.schemes', 'V') on conflict (role_code, module_code) do nothing;
insert into public.cms_role_permission_defaults (role_code, module_code, actions) values ('admin', 'rewards.schemes', 'V') on conflict (role_code, module_code) do nothing;

insert into public.cms_rw_settings (key, value) values ('schemes', jsonb_build_object(
  'att', jsonb_build_object('close_after', null, 'reopen_on', null, 'announcement', ''),
  'ref', jsonb_build_object('close_after', null, 'reopen_on', null, 'announcement', ''),
  'awards', jsonb_build_object('close_after', null, 'reopen_on', null, 'announcement', '')))
on conflict (key) do nothing;

-- one scheme's state today: {code, open, closing (date, when a closure is coming), close_after, reopen_on, announcement, updated_*}
create or replace function private.cms_rw_scheme(p_code text) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  with s as (select coalesce((select value->p_code from public.cms_rw_settings where key = 'schemes'), '{}'::jsonb) j), t as (select private.cms_rw_today() d)
  select s.j || jsonb_build_object('code', p_code,
    'open', (s.j->>'close_after') is null or t.d <= (s.j->>'close_after')::date or ((s.j->>'reopen_on') is not null and t.d >= (s.j->>'reopen_on')::date),
    'closing', case when (s.j->>'close_after') is not null and t.d <= (s.j->>'close_after')::date then s.j->>'close_after' end)
  from s, t $$;

create or replace function private.cms_rw_schemes() returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object('att', private.cms_rw_scheme('att'), 'ref', private.cms_rw_scheme('ref'), 'awards', private.cms_rw_scheme('awards')) $$;

create or replace function private.cms_rw_need_open(p_code text) returns void language plpgsql stable security definer set search_path = public, pg_temp as $$
declare s jsonb := private.cms_rw_scheme(p_code);
begin
  if not (s->>'open')::boolean then
    raise exception '% is closed for now%.', case p_code when 'att' then 'The Full Attendance reward' when 'ref' then 'The referral incentive' else 'Award nominations' end,
      case when (s->>'reopen_on') is not null then ' (opens again on ' || to_char((s->>'reopen_on')::date, 'DD Mon YYYY') || ')' else '' end;
  end if;
end $$;

create or replace function public.cms_rw_schemes_get() returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  return private.cms_rw_schemes() || jsonb_build_object('can_edit', public.cms_can('rewards.schemes', 'V'),
    'updated_at', (select updated_at from public.cms_rw_settings where key = 'schemes'), 'updated_by_name', (select private.cms_user_name(updated_by) from public.cms_rw_settings where key = 'schemes'));
end $$;

-- p: {att: {close_after, reopen_on, announcement}, ref: {...}, awards: {...}}  (only the schemes given are changed)
create or replace function public.cms_rw_schemes_set(p jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare o jsonb := coalesce((select value from public.cms_rw_settings where key = 'schemes'), '{}'::jsonb); n jsonb := o; k text; x jsonb; ca date; ro date;
begin
  if not public.cms_can('rewards.schemes', 'V') then raise exception 'Only people allowed to manage reward schemes can do this (Roles: Manage reward schemes).' using errcode = '42501'; end if;
  foreach k in array array['att', 'ref', 'awards'] loop
    continue when not p ? k;
    x := p->k; ca := nullif(x->>'close_after', '')::date; ro := nullif(x->>'reopen_on', '')::date;
    if ro is not null and ca is null then raise exception 'Reopen on needs a closing date.'; end if;
    if ro is not null and ro <= ca then raise exception 'Reopen on must be after the last day to apply.'; end if;
    if length(coalesce(x->>'announcement', '')) > 1000 then raise exception 'Announcement: up to 1000 characters.'; end if;
    n := jsonb_set(n, array[k], jsonb_build_object('close_after', ca, 'reopen_on', ro, 'announcement', btrim(coalesce(x->>'announcement', ''))));
  end loop;
  insert into public.cms_rw_settings (key, value, updated_by, updated_at) values ('schemes', n, auth.uid(), now())
  on conflict (key) do update set value = excluded.value, updated_by = excluded.updated_by, updated_at = excluded.updated_at;
  perform private.cms_log('rewards.schemes', 'cms_rw_settings', 'schemes', null, 'Reward schemes: open / closed and announcements saved', jsonb_build_object('before', o, 'after', n));
  return public.cms_rw_schemes_get();
end $$;
revoke all on function public.cms_rw_schemes_get() from public, anon;
revoke all on function public.cms_rw_schemes_set(jsonb) from public, anon;
grant execute on function public.cms_rw_schemes_get(), public.cms_rw_schemes_set(jsonb) to authenticated;

-- refuse new claims while a scheme is closed (inserted at the start of each function)
do $m$ declare r record; d text; begin
  for r in select * from (values
      ('public.cms_rw_att_apply(date,text,boolean)', 'att'), ('public.cms_rw_att_late(uuid,date,text,text,boolean)', 'att'),
      ('public.cms_rw_ref_submit(jsonb)', 'ref'), ('public.cms_rw_ref_record(jsonb)', 'ref'),
      ('public.cms_rw_nominate(uuid,uuid,text)', 'awards')) x(sig, code) loop
    d := pg_get_functiondef(r.sig::regprocedure);
    continue when position('cms_rw_need_open' in d) > 0;
    if (select count(*) from regexp_matches(d, E'\nbegin\n', 'g')) <> 1 then raise exception '% has changed; not patched', r.sig; end if;
    execute replace(d, E'\nbegin\n', E'\nbegin\n  perform private.cms_rw_need_open(''' || r.code || E''');   -- v2026.12.05: scheme closed\n');
  end loop;
end $m$;
