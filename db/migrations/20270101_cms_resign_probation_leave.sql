-- Resignation: annual leave earned on probation in the year before employment ends (not brought forward — carry-forward is for
-- confirmed staff only) can be included in the final settlement; HR chooses, default not included (CLC 1 Jan 2027).
-- (1) letter placeholders + the acceptance letters (RL, RL_TP2, RL_TP3) get a row and a sentence shown only when it is included;
-- (2) cms_resignation_save posts / removes the matching 'carry_forward' adjustment (source resign_prob_bf) in payroll.
insert into public.hr_letter_placeholders (key, label, description, kind, source, source_key, default_value, required, editable, active, protected, revision, updated_at) values
  ('al_probation_bf', 'Probation leave brought forward', 'Set automatically: yes when leave earned on probation in the previous year is included in the resignation.', 'text', 'manual', '', '', false, true, true, false, gen_random_uuid(), now()),
  ('al_bf_year', 'Year of the probation leave', 'e.g. 2026.', 'text', 'manual', '', '', false, true, true, false, gen_random_uuid(), now()),
  ('al_bf_days', 'Probation leave brought forward (days)', 'Days of the previous year''s leave earned on probation included in the final year.', 'text', 'manual', '', '', false, true, true, false, gen_random_uuid(), now()),
  ('al_bf_text', 'Probation leave sentence', 'The sentence explaining the probation leave included.', 'text', 'manual', '', '', false, true, true, false, gen_random_uuid(), now())
on conflict (key) do nothing;
insert into public.hr_letter_options (key, type, options) values
  ('al_probation_bf', 'switch', '[{"value":"yes","label":"Yes"},{"value":"no","label":"No"}]')
on conflict (key) do nothing;

do $t$
declare b text; r text;
  row_o text := E'\nPro-rated Annual Leave | {{al_prorated}}\n';
  row_n text := E'\nPro-rated Annual Leave | {{al_prorated}}\n[[IF al_probation_bf]]{{al_bf_year}} Annual Leave Earned During Probation (brought forward) | {{al_bf_days}} days\n';
begin
  perform set_config('request.jwt.claims', json_build_object('sub', 'bc6c4da5-b8c2-48c6-8e35-1211e273950c', 'role', 'authenticated')::text, true);
  -- RL
  select body into b from public.hr_letter_templates where code = 'RL';
  if position(row_o in b) = 0 or position('Any accrued annual leave not taken by your last working day' in b) = 0 then raise exception 'RL: patch point missing'; end if;
  b := replace(b, row_o, row_n);
  b := replace(b, 'Any accrued annual leave not taken by your last working day', E'[[IF al_probation_bf]]{{al_bf_text}}\nAny accrued annual leave not taken by your last working day');
  r := public.cms_letter_template_save(jsonb_build_object('code', 'RL', 'body', b, 'format', 'text', 'submit', true, 'reason', 'Probation leave brought forward at resignation (CLC 1 Jan 2027)'));
  -- RL_TP2
  select body into b from public.hr_letter_templates where code = 'RL_TP2';
  if position(row_o in b) = 0 or position('Accordingly, your remaining' in b) = 0 then raise exception 'RL_TP2: patch point missing'; end if;
  b := replace(b, row_o, row_n);
  b := replace(b, 'Accordingly, your remaining', E'[[IF al_probation_bf]]{{al_bf_text}}\nAccordingly, your remaining');
  r := public.cms_letter_template_save(jsonb_build_object('code', 'RL_TP2', 'body', b, 'format', 'text', 'submit', true, 'reason', 'Probation leave brought forward at resignation (CLC 1 Jan 2027)'));
  -- RL_TP3
  select body into b from public.hr_letter_templates where code = 'RL_TP3';
  if position(row_o in b) = 0 or position('Unused accrued annual leave is paid' in b) = 0 then raise exception 'RL_TP3: patch point missing'; end if;
  b := replace(b, row_o, row_n);
  b := replace(b, 'Unused accrued annual leave is paid', E'[[IF al_probation_bf]]{{al_bf_text}}\nUnused accrued annual leave is paid');
  r := public.cms_letter_template_save(jsonb_build_object('code', 'RL_TP3', 'body', b, 'format', 'text', 'submit', true, 'reason', 'Probation leave brought forward at resignation (CLC 1 Jan 2027)'));
end $t$;

-- the payroll entry follows the resignation: posted when included, removed when not (or when the resignation is withdrawn)
do $p$
declare d text; o text;
begin
  d := pg_get_functiondef('public.cms_resignation_save(uuid,jsonb)'::regprocedure);
  o := '  update public.cms_handovers set deadline = v_last';
  if position(o in d) = 0 then raise exception 'save patch point missing'; end if;
  d := replace(d, o, $o$  delete from public.eppd_leave_adjustments where employee_id = m.employee_id and source = 'resign_prob_bf';
  if coalesce(nullif(v_calc->>'prob_bf_days', '')::numeric, 0) > 0 and nullif(v_calc->>'prob_bf_year', '') is not null then
    insert into public.eppd_leave_adjustments (employee_id, leave_type, year, kind, days, effective_date, source, note, created_by)
    values (m.employee_id, 'AL', (v_calc->>'prob_bf_year')::int + 1, 'carry_forward', (v_calc->>'prob_bf_days')::numeric, make_date((v_calc->>'prob_bf_year')::int + 1, 1, 1),
            'resign_prob_bf', 'Leave earned on probation in ' || (v_calc->>'prob_bf_year') || ', included at resignation', auth.uid());
  end if;
$o$ || o);
  execute d;
  d := pg_get_functiondef('public.cms_resignation_withdraw(uuid,text)'::regprocedure);
  o := '  if r.id is null then raise exception ''No resignation is recorded for this person.''; end if;';
  if position(o in d) = 0 then raise exception 'withdraw patch point missing'; end if;
  d := replace(d, o, o || E'\n  delete from public.eppd_leave_adjustments where employee_id = m.employee_id and source = ''resign_prob_bf'';');
  execute d;
end $p$;

-- (applied as eppd_leave_adj_source_resign) the new adjustment source
alter table public.eppd_leave_adjustments drop constraint eppd_leave_adjustments_source_check;
alter table public.eppd_leave_adjustments add constraint eppd_leave_adjustments_source_check check (source = any (array['manual', 'import', 'year_close', 'resign_prob_bf']));
