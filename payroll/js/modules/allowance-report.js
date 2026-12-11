// Allowance entitlements report (v2026.12.11, CLC 11 Dec 2026): every allowance entitlement on the payroll records, filtered to a
// from–to period, with each entitlement's own from / to dates; a person × allowance summary; and entitled vs paid from the finalised
// months. One-off and incentive payments (Full Attendance, A1–A3, bonus, ang bao …) have no from–to, so they show as paid amounts.
// The payroll pays an entitlement's full monthly amount for every month it touches (engines/employee.js allowancesForMonth), so
// "months in period" counts the months the entitlement overlaps and "entitled in period" = amount × those months.
import { h, toast, money, fmtDate } from '../ui.js';
import { fetchAll } from '../data.js';
import { loadLines } from '../report-data.js';
import { downloadXlsx } from '../xlsx-export.js';
import { monthLabel } from '../engines/payroll.js';
import { lastDayOfMonth, todayIso } from '../engines/employee.js';

const n2 = (x) => Math.round((Number(x) || 0) * 100) / 100;
const ONE_OFF_CATS = ['incentive', 'bonus', 'gift', 'other', 'compensation', 'leave'];
const CAT_LABEL = { allowance: 'Allowances', incentive: 'Incentives', bonus: 'Bonus', gift: 'Gifts', other: 'Other', compensation: 'Compensation', leave: 'Leave pay' };
const addMonths = (ym, k) => { const [y, m] = ym.split('-').map(Number); const d = new Date(Date.UTC(y, m - 1 + k, 1)); return d.toISOString().slice(0, 7); };
const monthsBetween = (a, b) => { const out = []; for (let m = a; m <= b; m = addMonths(m, 1)) out.push(m); return out; };

export async function allowanceView(el, ctx, ref, query, tabsEl, printDoc) {
  const now = todayIso().slice(0, 7);
  const from = /^\d{4}-\d{2}$/.test(query.from || '') ? query.from : `${now.slice(0, 4)}-01`;
  const to = /^\d{4}-\d{2}$/.test(query.to || '') && query.to >= from ? query.to : (now >= from ? now : from);
  const company = query.company || '';
  const tab = ['person', 'summary', 'paid'].includes(query.tab) ? query.tab : 'person';
  const status = ['current', 'ended', 'later'].includes(query.status) ? query.status : '';
  const leavers = query.leavers !== '0';
  const types = ref.paymentTypes.filter((t) => t.kind === 'earning' && (t.category === 'allowance' || ONE_OFF_CATS.includes(t.category)));
  const chosen = new Set((query.types ? query.types.split(',') : types.filter((t) => t.category === 'allowance').map((t) => t.code)).filter((c) => types.some((t) => t.code === c)));
  const go = (patch) => {
    const q = new URLSearchParams({ view: 'allow', from, to, company, tab, status, leavers: leavers ? '' : '0', types: [...chosen].join(','), ...patch });
    for (const [k, v] of [...q]) if (v === '' || v === undefined) q.delete(k);
    location.hash = `#/payroll/reports?${q}`;
  };

  // ---- data: entitlements with their person and paying company; finalised pay lines in the period
  const [alw, asg, empl, emps, comps, lines] = await Promise.all([
    fetchAll(() => ctx.sb.from('eppd_allowances').select('*').order('id')),
    fetchAll(() => ctx.sb.from('eppd_assignments').select('id,employment_id,company_id')),
    fetchAll(() => ctx.sb.from('eppd_employments').select('id,employee_id,join_date,resigned_date')),
    fetchAll(() => ctx.sb.from('eppd_employees').select('id,emp_id,full_name')),
    ctx.sb.from('eppd_companies').select('id,name,short_name').order('sort_order'),
    loadLines(ctx.sb, `${from}-01`, `${to}-01`),
  ]);
  const asgBy = new Map(asg.map((a) => [a.id, a])); const emplBy = new Map(empl.map((e) => [e.id, e])); const empBy = new Map(emps.map((e) => [e.id, e]));
  const coBy = new Map((comps.data || []).map((c) => [c.id, c])); const coShort = (id) => coBy.get(Number(id))?.short_name || coBy.get(Number(id))?.name || '—';
  const typeById = new Map(ref.paymentTypes.map((t) => [t.id, t])); const typeByCode = new Map(ref.paymentTypes.map((t) => [t.code, t]));
  // the date a person left: their latest resigned date, or none while any employment period is still open
  const leftBy = new Map(); for (const e of empl) { const cur = leftBy.get(e.employee_id);
    if (cur === null) continue; leftBy.set(e.employee_id, !e.resigned_date ? null : (cur === undefined || e.resigned_date > cur ? e.resigned_date : cur)); }
  const today = todayIso(); const pStart = `${from}-01`; const pEnd = lastDayOfMonth(`${to}-01`);
  const range = monthsBetween(from, to);
  const finalMonths = new Set(lines.map((l) => l.period.slice(0, 7)));

  const ents = alw.map((a) => {
    const s = asgBy.get(a.assignment_id) || {}; const em = emplBy.get(s.employment_id) || {}; const p = empBy.get(em.employee_id) || {}; const t = typeById.get(a.payment_type_id) || {};
    const months = range.filter((m) => (!a.start_date || a.start_date <= lastDayOfMonth(`${m}-01`)) && (!a.end_date || a.end_date >= `${m}-01`));
    const st = a.start_date && a.start_date > today ? 'later' : a.end_date && a.end_date < today ? 'ended' : 'current';
    return { id: a.id, emp: em.employee_id, empId: p.emp_id || '', name: p.full_name || '?', company: s.company_id, code: t.code, type: t.name || '?', cat: t.category,
      amount: n2(a.amount), from: a.start_date, to: a.end_date, note: a.note || '', status: st, months, left: leftBy.get(em.employee_id) || null };
  }).filter((e) => e.code && chosen.has(e.code) && (!company || String(e.company) === company)
    && (!e.from || e.from <= pEnd) && (!e.to || e.to >= pStart) && (!status || e.status === status) && (leavers || !e.left || e.left >= today))
    .sort((a, b) => a.name.localeCompare(b.name) || a.type.localeCompare(b.type) || String(a.from).localeCompare(String(b.from)));

  // paid: per person, code and month (all paying companies of the person together)
  const paid = new Map(); const paidNames = new Map(); const paidCo = new Map();
  for (const l of lines) {
    if (l.excluded || (company && String(l.company_id || '') !== company)) continue;
    if (!leavers && leftBy.get(l.employee_id) && leftBy.get(l.employee_id) < today) continue;
    for (const it of Array.isArray(l.items) ? l.items : []) {
      if (!chosen.has(it.code)) continue;
      const k = `${l.employee_id}|${it.code}|${l.period.slice(0, 7)}`; paid.set(k, n2((paid.get(k) || 0) + Number(it.amount || 0)));
      paidNames.set(l.employee_id, { name: empBy.get(l.employee_id)?.full_name || l.emp_name, empId: empBy.get(l.employee_id)?.emp_id || l.emp_code || '' }); paidCo.set(l.employee_id, l.company_id);
    }
  }
  const paidFor = (emp, code, months) => n2(months.filter((m) => finalMonths.has(m)).reduce((s, m) => s + (paid.get(`${emp}|${code}|${m}`) || 0), 0));
  const entitledFor = (e) => n2(e.amount * e.months.length);

  // ---- filters
  const monthOpts = (sel) => { const list = monthsBetween(addMonths(now, -60), addMonths(now, 24)); return list.map((m) => h('option', { value: m, selected: m === sel }, monthLabel(`${m}-01`))); };
  const fromSel = h('select', { 'aria-label': 'From month', style: 'width:auto' }, monthOpts(from)); fromSel.addEventListener('change', () => go({ from: fromSel.value, to: fromSel.value > to ? fromSel.value : to }));
  const toSel = h('select', { 'aria-label': 'To month', style: 'width:auto' }, monthOpts(to)); toSel.addEventListener('change', () => go({ to: toSel.value < from ? from : toSel.value }));
  const compSel = h('select', { 'aria-label': 'Company', style: 'width:auto' }, h('option', { value: '' }, 'All companies'), [...coBy.values()].map((c) => h('option', { value: c.id, selected: String(c.id) === company }, c.short_name || c.name)));
  compSel.addEventListener('change', () => go({ company: compSel.value }));
  const stSel = h('select', { 'aria-label': 'Status', style: 'width:auto' }, [['', 'Any status'], ['current', 'Current'], ['ended', 'Ended'], ['later', 'Starts later']].map(([v, l]) => h('option', { value: v, selected: v === status }, l)));
  stSel.addEventListener('change', () => go({ status: stSel.value }));
  const leaveCb = h('input', { type: 'checkbox', checked: leavers }); leaveCb.addEventListener('change', () => go({ leavers: leaveCb.checked ? '' : '0' }));
  const preset = (codes) => go({ types: codes.join(',') });
  const typeBox = h('details', { class: 'al-types' }, h('summary', {}, `Payment types: ${chosen.size === types.length ? 'all' : `${chosen.size} chosen`}`),
    h('div', { class: 'al-presets' },
      h('button', { type: 'button', class: 'btn sm', onclick: () => preset(types.filter((t) => t.category === 'allowance').map((t) => t.code)) }, 'Allowances'),
      h('button', { type: 'button', class: 'btn sm', onclick: () => preset(types.filter((t) => t.category !== 'allowance').map((t) => t.code)) }, 'One-off & incentives'),
      h('button', { type: 'button', class: 'btn sm', onclick: () => preset(types.map((t) => t.code)) }, 'All')),
    h('div', { class: 'al-type-list' }, ['allowance', ...ONE_OFF_CATS].filter((c) => types.some((t) => t.category === c)).map((c) => h('div', {}, h('b', { class: 'small' }, CAT_LABEL[c] || c),
      types.filter((t) => t.category === c).map((t) => { const cb = h('input', { type: 'checkbox', checked: chosen.has(t.code) });
        cb.addEventListener('change', () => { if (cb.checked) chosen.add(t.code); else chosen.delete(t.code); go({}); });
        return h('label', { class: 'al-type' }, cb, ` ${t.name}${t.is_active === false ? ' (off)' : ''}`); })))));
  const subTabs = h('div', { class: 'seg', role: 'tablist', 'aria-label': 'Allowance report' }, [['person', 'By person'], ['summary', 'Summary'], ['paid', 'Entitled vs paid']].map(([k, l]) =>
    h('button', { type: 'button', role: 'tab', 'aria-selected': String(tab === k), onclick: () => go({ tab: k }) }, l)));
  const actions = h('div', { class: 'side-actions' });
  el.append(h('section', { class: 'panel no-print' }, h('div', { class: 'panel-head filters' }, tabsEl,
    h('div', { class: 'filter-row', style: 'justify-content:flex-start;gap:.6rem;flex-wrap:wrap' }, h('span', { class: 'small muted' }, 'From'), fromSel, h('span', { class: 'small muted' }, 'to'), toSel,
      compSel, stSel, h('label', { class: 'small', style: 'display:inline-flex;gap:.3rem;align-items:center' }, leaveCb, 'Include leavers'), actions),
    typeBox)));
  const body = h('div', {}); el.append(body);
  const periodTxt = from === to ? monthLabel(`${from}-01`) : `${monthLabel(`${from}-01`)} – ${monthLabel(`${to}-01`)}`;
  const finalTxt = `${[...finalMonths].length} of ${range.length} month(s) in the period are finalised in payroll`;

  // ======================== By person (entitlements)
  const personHead = ['No.', 'Employee ID', 'Name', 'Company', 'Allowance', 'RM / month', 'From', 'To', 'Status', 'Months in period', 'Entitled in period', 'Paid in period', 'Difference', 'Note'];
  const ST = { current: 'Current', ended: 'Ended', later: 'Starts later' };
  const personRows = ents.map((e, i) => { const ent = entitledFor(e); const pd = paidFor(e.emp, e.code, e.months);
    return [i + 1, e.empId, e.name, coShort(e.company), e.type, e.amount, e.from ? fmtDate(e.from) : '—', e.to ? fmtDate(e.to) : 'No end', ST[e.status] + (e.left ? ` · left ${fmtDate(e.left)}` : ''), e.months.length, ent, pd, n2(pd - ent), e.note]; });
  const personTotal = ['', '', `Total (${ents.length})`, '', '', n2(ents.filter((e) => e.status === 'current').reduce((s, e) => s + e.amount, 0)), '', '', '', '',
    n2(personRows.reduce((s, r) => s + r[10], 0)), n2(personRows.reduce((s, r) => s + r[11], 0)), n2(personRows.reduce((s, r) => s + r[12], 0)), ''];
  const NUM_P = new Set([5, 10, 11, 12]);

  // ======================== Summary: person × type (entitled for allowances with entitlements; paid for one-off types)
  const recurringCodes = types.filter((t) => chosen.has(t.code) && t.category === 'allowance').map((t) => t.code);
  const oneOffCodes = types.filter((t) => chosen.has(t.code) && t.category !== 'allowance').map((t) => t.code);
  const sumCols = [...recurringCodes.map((c) => ({ code: c, label: `${typeByCode.get(c)?.name || c} (entitled)`, kind: 'ent' })), ...oneOffCodes.map((c) => ({ code: c, label: `${typeByCode.get(c)?.name || c} (paid)`, kind: 'paid' }))];
  const people = new Map();
  for (const e of ents) people.set(e.emp, { name: e.name, empId: e.empId, company: e.company });
  for (const [emp, v] of paidNames) if (!people.has(emp) && oneOffCodes.some((c) => range.some((m) => paid.has(`${emp}|${c}|${m}`)))) people.set(emp, { ...v, company: paidCo.get(emp) });
  const cellFor = (emp, col) => (col.kind === 'ent' ? n2(ents.filter((e) => e.emp === emp && e.code === col.code).reduce((s, e) => s + entitledFor(e), 0)) : paidFor(emp, col.code, range));
  const sumPeople = [...people.entries()].sort((a, b) => a[1].name.localeCompare(b[1].name));
  const sumHead = ['No.', 'Employee ID', 'Name', 'Company', ...sumCols.map((c) => c.label), 'Total'];
  const sumRows = sumPeople.map(([emp, p], i) => { const v = sumCols.map((c) => cellFor(emp, c)); return [i + 1, p.empId, p.name, coShort(p.company), ...v, n2(v.reduce((s, x) => s + x, 0))]; })
    .filter((r) => r[r.length - 1] !== 0 || sumCols.length === 0);
  const sumTotal = ['', '', `Total (${sumRows.length})`, '', ...sumCols.map((_, j) => n2(sumRows.reduce((s, r) => s + r[4 + j], 0))), n2(sumRows.reduce((s, r) => s + r[r.length - 1], 0))];
  const byType = types.filter((t) => chosen.has(t.code)).map((t) => { const es = ents.filter((e) => e.code === t.code); const ent = n2(es.reduce((s, e) => s + entitledFor(e), 0));
    const pd = n2([...paid.entries()].filter(([k]) => k.split('|')[1] === t.code && range.includes(k.split('|')[2])).reduce((s, [, v]) => s + v, 0));
    return [t.name, CAT_LABEL[t.category] || t.category, new Set(es.filter((e) => e.status === 'current').map((e) => e.emp)).size, n2(es.filter((e) => e.status === 'current').reduce((s, e) => s + e.amount, 0)), t.category === 'allowance' ? ent : '', pd, t.category === 'allowance' ? n2(pd - ent) : '']; })
    .filter((r) => r[2] || r[4] || r[5]);
  const typeHead = ['Payment type', 'Group', 'People now', 'RM / month now', 'Entitled in period', 'Paid in period', 'Difference'];

  // ======================== Entitled vs paid: per person, type and finalised month, only where they differ
  const mism = [];
  const entKeys = new Set();
  const lineMonths = new Set(lines.filter((l) => !l.excluded).map((l) => `${l.employee_id}|${l.period.slice(0, 7)}`));
  for (const e of ents) for (const m of e.months) {
    if (!finalMonths.has(m)) continue; entKeys.add(`${e.emp}|${e.code}|${m}`);
  }
  const entAmt = (emp, code, m) => n2(ents.filter((e) => e.emp === emp && e.code === code && e.months.includes(m)).reduce((s, e) => s + e.amount, 0));
  const lastEnd = (emp, code) => alw.map((a) => ({ a, s: asgBy.get(a.assignment_id) })).filter(({ a, s }) => typeById.get(a.payment_type_id)?.code === code && emplBy.get(s?.employment_id)?.employee_id === emp && a.end_date).map(({ a }) => a.end_date).sort().pop();
  for (const k of new Set([...entKeys, ...[...paid.keys()].filter((k2) => recurringCodes.includes(k2.split('|')[1]) || oneOffCodes.includes(k2.split('|')[1]))])) {
    const [emp, code, m] = k.split('|'); const empN = Number(emp);
    if (!range.includes(m) || !finalMonths.has(m)) continue;
    const t = typeByCode.get(code); const e = entAmt(empN, code, m); const p = paid.get(k) || 0;
    if (t?.category !== 'allowance') continue;   // one-off payments have no entitlement to compare with
    if (n2(e) === n2(p)) continue;
    if (e && !lineMonths.has(`${empN}|${m}`)) continue;   // not on that month's payroll at all
    const who = people.get(empN) || paidNames.get(empN) || { name: empBy.get(empN)?.full_name || '?', empId: empBy.get(empN)?.emp_id || '' };
    const le = !e ? lastEnd(empN, code) : null;
    const why = e && !p ? 'Entitled, not paid' : !e && le && le < `${m}-01` ? `Paid after the entitlement ended (${fmtDate(le)})` : !e ? 'Paid without an entitlement' : 'Different amount';
    mism.push({ emp: empN, m, name: who.name, empId: who.empId, type: t?.name || code, e, p, why });
  }
  mism.sort((a, b) => a.name.localeCompare(b.name) || a.type.localeCompare(b.type) || a.m.localeCompare(b.m));
  const paidHead = ['No.', 'Employee ID', 'Name', 'Allowance', 'Month', 'Entitled', 'Paid', 'Difference', 'Finding'];
  const paidRows = mism.map((x, i) => [i + 1, x.empId, x.name, x.type, monthLabel(`${x.m}-01`), x.e, x.p, n2(x.p - x.e), x.why]);
  const paidTotal = ['', '', `Total (${paidRows.length})`, '', '', n2(mism.reduce((s, x) => s + x.e, 0)), n2(mism.reduce((s, x) => s + x.p, 0)), n2(mism.reduce((s, x) => s + x.p - x.e, 0)), ''];

  // ---- screen tables
  const table = (head, rows, total, numCols, money2 = true) => h('div', { class: 'table-wrap' }, h('table', { class: 'data' },
    h('thead', {}, h('tr', {}, head.map((t, i) => h('th', { class: numCols.has(i) ? 'num' : '' }, t)))),
    h('tbody', {}, rows.length ? rows.map((r) => h('tr', {}, r.map((v, i) => h('td', { class: numCols.has(i) ? 'num' : '' }, numCols.has(i) && money2 && v !== '' ? money(v) : v)))) : h('tr', {}, h('td', { colspan: head.length }, h('span', { class: 'muted small' }, 'Nothing for these filters.')))),
    total ? h('tfoot', {}, h('tr', {}, total.map((v, i) => h('th', { class: numCols.has(i) ? 'num' : '' }, numCols.has(i) && v !== '' ? money(v) : v)))) : null));
  const numSum = new Set([...sumCols.map((_, j) => 4 + j), 4 + sumCols.length]);
  const numType = new Set([3, 4, 5, 6]); const numPaid = new Set([5, 6, 7]);

  const intro = h('p', { class: 'small muted', style: 'margin-bottom:1rem' },
    `${periodTxt} · ${finalTxt}. Entitlements come from each person's Allowances on their payroll record; the payroll pays the full monthly amount for every month an entitlement touches, so “Entitled in period” = RM / month × months in the period. “Paid” comes from finalised months only. One-off and incentive payments have no from–to and show as paid amounts.`);

  // ---- Excel and print
  const xl = async () => {
    try {
      const title = (t) => ['MyEden Group · allowance entitlements', `${t} · ${periodTxt}${company ? ` · ${coShort(company)}` : ''}`];
      await downloadXlsx(`allowances_${from}_to_${to}.xlsx`, [
        { name: 'By person', title: title('Entitlements by person'), header: personHead, rows: personRows, total: personTotal, bands: true, widths: [5, 12, 30, 14, 24, 11, 12, 12, 22, 9, 13, 13, 12, 30] },
        { name: 'Summary', title: title('Summary by person'), header: sumHead, rows: sumRows, total: sumTotal, bands: true, widths: [5, 12, 30, 14, ...sumCols.map(() => 16), 13] },
        { name: 'By type', title: title('Summary by payment type'), header: typeHead, rows: byType, bands: true, widths: [28, 14, 11, 14, 16, 14, 12] },
        { name: 'Entitled vs paid', title: title('Entitled vs paid (finalised months, differences only)'), header: paidHead, rows: paidRows, total: paidTotal, bands: true, widths: [5, 12, 30, 24, 14, 11, 11, 11, 42] },
      ]);
    } catch (e) { toast(e.message || String(e), 'error'); }
  };
  const doc = (head, rows, total, nums, title) => h('section', { class: 'sheet list-sheet' },
    h('div', { class: 'doc-head' }, h('div', { class: 'doc-co' }, h('div', { class: 'doc-co-name' }, 'MyEden Group'), h('div', {}, company ? coShort(company) : 'All companies')),
      h('div', { class: 'doc-title' }, h('div', {}, title), h('div', { class: 'doc-sub' }, periodTxt))),
    h('table', { class: 'doc-table' }, h('thead', {}, h('tr', {}, head.map((t, i) => h('th', { class: nums.has(i) ? 'num' : '' }, t)))),
      h('tbody', {}, rows.map((r) => h('tr', {}, r.map((v, i) => h('td', { class: nums.has(i) ? 'num' : '' }, nums.has(i) && v !== '' ? money(v) : v))))),
      total ? h('tfoot', {}, h('tr', {}, total.map((v, i) => h('th', { class: nums.has(i) ? 'num' : '' }, nums.has(i) && v !== '' ? money(v) : v)))) : null));
  if (query.print === 'allow') {
    const sheets = tab === 'summary' ? [doc(sumHead, sumRows, sumTotal, numSum, 'Allowances · summary by person'), doc(typeHead, byType, null, numType, 'Allowances · by payment type')]
      : tab === 'paid' ? [doc(paidHead, paidRows, paidTotal, numPaid, 'Allowances · entitled vs paid')]
        : [doc(personHead, personRows, personTotal, NUM_P, 'Allowance entitlements by person')];
    printDoc(sheets, `Allowances ${from} to ${to}`);
    return;
  }
  actions.append(h('button', { class: 'btn', type: 'button', onclick: () => go({ print: 'allow' }) }, 'Print / PDF'), h('button', { class: 'btn primary', type: 'button', onclick: xl }, 'Download Excel'));
  body.append(h('div', { class: 'no-print', style: 'margin-bottom:.8rem' }, subTabs), intro);
  if (tab === 'person') body.append(h('section', { class: 'panel' }, table(personHead, personRows, personTotal, NUM_P)));
  else if (tab === 'summary') body.append(h('section', { class: 'panel' }, h('div', { class: 'panel-head' }, h('h2', {}, 'By person')), table(sumHead, sumRows, sumTotal, numSum)),
    h('section', { class: 'panel' }, h('div', { class: 'panel-head' }, h('h2', {}, 'By payment type')), table(typeHead, byType, null, numType)));
  else body.append(h('p', { class: 'small' }, mism.length ? `${mism.length} difference(s) in the finalised months of the period. Months where entitlement and payment match are not listed.` : 'Every entitled allowance was paid as entitled in the finalised months of this period.'),
    h('section', { class: 'panel' }, table(paidHead, paidRows, paidTotal, numPaid)));
}
