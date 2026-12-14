-- Addable rows in Word letter templates (v2026.12.14, CLC 14 Dec 2026), first used by the Show Cause Letter (late arrivals).
-- A placeholder named group__column belongs to rows HR adds in the letter window; the CMS works out group__no, group__day,
-- group__late_by, group_count, group_s, group_total_minutes, group_has_rows and <date>_weekday. Kinds: arrival / expected columns
-- are times (the CMS knows them by name), so they are stored as text here.
insert into public.hr_letter_placeholders (key, label, description, kind, source, source_key, default_value, required, editable) values
  ('late__date', 'Late arrival – date', 'One row per late arrival (Add row in the letter window).', 'date', 'manual', '', '', true, true),
  ('late__arrival', 'Late arrival – arrival time', 'The time the person arrived, e.g. 8:36 a.m.', 'text', 'manual', '', '', true, true),
  ('late__expected', 'Late arrival – expected time', 'The time the person should have arrived. Filled from the person''s working hours (the probation start time of the latest Reminder Letter while on probation); can be changed.', 'text', 'manual', '', '', true, true),
  ('late__day', 'Late arrival – weekday', 'Worked out from the date.', 'text', 'calculation', '', '', false, false),
  ('late__late_by', 'Late arrival – late by', 'Worked out: arrival time minus expected time.', 'text', 'calculation', '', '', false, false),
  ('late_count', 'Number of late arrivals', 'Worked out: the number of rows.', 'number', 'calculation', '', '', false, false),
  ('late_s', 'Plural ending for late arrivals', 'Worked out: "s" unless there is exactly one row.', 'text', 'calculation', '', '', false, false),
  ('late_total_minutes', 'Total minutes late', 'Worked out: the sum of the late-by minutes.', 'text', 'calculation', '', '', false, false),
  ('late_has_rows', 'Any late arrivals added', 'Worked out: yes when at least one row is added (the table is left out when none).', 'text', 'calculation', '', '', false, false),
  ('facts__item', 'Particulars – item', 'One numbered item per row (Add item in the letter window).', 'paragraph', 'manual', '', '', true, true),
  ('facts__no', 'Particulars – item number', 'Worked out: 1, 2, 3 …', 'text', 'calculation', '', '', false, false),
  ('facts_after__item', 'Particulars after the table – item', 'Numbered items printed after the table; numbering carries on. Optional.', 'paragraph', 'manual', '', '', true, true),
  ('facts_after__no', 'Particulars after the table – item number', 'Worked out: carries on from the items before the table.', 'text', 'calculation', '', '', false, false),
  ('explanation_request', 'Explanation requested', 'What the person is asked to explain. Edit it to suit the case.', 'paragraph', 'manual', '',
   'You are required to provide a written explanation stating why disciplinary action should not be considered in relation to the allegation.', true, true),
  ('response_time', 'Response time', 'The time of day the response is due.', 'text', 'manual', '', '5:00 p.m.', true, true),
  ('response_date', 'Response date', 'The date the response is due.', 'date', 'manual', '', '', true, true),
  ('response_date_weekday', 'Response date – weekday', 'Worked out from the response date.', 'text', 'calculation', '', '', false, false)
on conflict (key) do nothing;

insert into public.hr_letter_placeholders (key, label, description, kind, source, source_key, default_value, required, editable) values
  ('facts_after_has_rows', 'Any items after the table', 'Worked out: yes when at least one item after the table is added.', 'text', 'calculation', '', '', false, false)
on conflict (key) do nothing;
