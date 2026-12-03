// Monthly payroll: list of months, and the pay run for one month (prepare → finalise)
import { h, clear, pageHead, toast, failed, confirmDialog, openModal, field, money, fmtDateTime, switchToggle } from '../ui.js';
import { fetchAll } from '../data.js';
import { loadPayMonth, loadPayInputs, loadPayPeople } from '../pay-data.js';
import { editPayType } from '../paytype-form.js';
import { editAllowance, deleteRow } from '../employee-forms.js';
import { loadPeople, loadLeaveYear, loadHolidaySet, LEAVE_LABELS } from '../leave-data.js';
import { editTimeEntry, pullOtcf } from '../time-forms.js';
import { savePtTotal } from '../pt-hours.js';
import { openLeaveForm } from './leave.js';
import { payrollChecks, ackCheck, isOpen, CHECK_TITLES } from '../pay-checks.js';
import { OT_CATEGORIES } from '../engines/ot.js';
import { lastDayOfMonth } from '../engines/employee.js';
import { buildRun, recomputeLine, runTotals, lineSummary, groupItems, itemFromType, itemAmount, monthLabel, periodOf, STAT_KEYS, STAT_LABELS, STAT_COLS, STAT_COLS_EE, STAT_LEGEND, statVal, r2, ageForPeriod, statutoryFlags } from '../engines/payroll.js';
import { todayIso, addDays } from '../engines/employee.js';

const ym = (period) => String(period).slice(0, 7);
const nextPeriod = (period) => periodOf(addDays(periodOf(period), 32));
const statusTag = (run) => !run ? h('span', { class: 'tag' }, 'Not started')
  : run.status === 'finalised' ? h('span', { class: 'tag ok' }, run.source === 'import' ? 'Finalised · imported' : 'Finalised')
  : run.approved_at ? h('span', { class: 'tag ok' }, 'Approved · not finalised')
  : run.submitted_at ? h('span', { class: 'tag info' }, 'Waiting for approval')
  : h('span', { class: 'tag warn' }, 'Draft');

// ============================================================ list of months
export async function render(el, ctx, params, query) {
  if (params.period) return renderRun(el, ctx, params.period);
  const runs = await fetchAll(() => ctx.sb.from('eppd_pay_runs').select('id,period,status,source,totals,finalised_at,updated_at,submitted_at,approved_at').order('period', { ascending: false }));
  const thisMonth = periodOf(todayIso());
  const next = runs.length ? nextPeriod(runs[0].period) : thisMonth;
  const pick = h('input', { type: 'month', value: ym(next), 'aria-label': 'Month', style: 'width:auto' });
  const open = h('button', { class: 'btn', type: 'button', onclick: () => { if (pick.value) location.hash = `#/payroll/${pick.value}`; } }, 'Open month');
  el.append(pageHead('Monthly payroll', 'One pay run a month. Each line is one employee paid by one company. Prepare the month, check it, then finalise it to lock it.',
    pick, open, h('a', { class: 'btn primary', href: `#/payroll/${ym(next)}` }, runs.some((r) => r.period === next) ? `Open ${monthLabel(next)}` : `Start ${monthLabel(next)}`)));
  if (!runs.length) {
    el.append(h('div', { class: 'empty-state' }, h('p', {}, 'No payroll months yet.'),
      ctx.can(['admin']) ? h('p', {}, 'Bring in January–September 2026 from the workbook first: ', h('a', { href: '#/payroll/import' }, 'Payroll › Import past months'), '.') : null));
    return;
  }
  const t = (r, k) => money(r.totals?.all?.[k] ?? 0);
  el.append(h('section', { class: 'panel' }, h('div', { class: 'table-wrap' }, h('table', { class: 'data clickable' },
    h('thead', {}, h('tr', {}, ['Month', 'Status', 'Staff', 'Gross', ...STAT_COLS.map((c) => c[1]), 'PCB', 'Net paid', 'Last change'].map((x, i, arr) => h('th', { class: i >= 2 && i < arr.length - 1 ? 'num' : '' }, x)))),
    h('tbody', {}, runs.map((r) => {
      const a = r.totals?.all || {};
      const tr = h('tr', {},
        h('td', {}, h('a', { href: `#/payroll/${ym(r.period)}`, class: 'row-link' }, monthLabel(r.period))), h('td', {}, statusTag(r)),
        h('td', { class: 'num' }, a.lines ?? ''), h('td', { class: 'num' }, t(r, 'gross')),
        ...STAT_COLS.map(([k]) => h('td', { class: 'num' }, money(statVal(a, k)))), h('td', { class: 'num' }, t(r, 'pcb')), h('td', { class: 'num strong' }, t(r, 'net_paid')),
        h('td', { class: 'small muted' }, fmtDateTime(r.finalised_at || r.updated_at)));
      tr.addEventListener('click', (e) => { if (!e.target.closest('a')) location.hash = `#/payroll/${ym(r.period)}`; });
      return tr;
    })))), h('p', { class: 'small muted', style: 'margin-top:.6rem' }, STAT_LEGEND)));
}

// ============================================================ one month
async function renderRun(el, ctx, param) {
  if (!/^\d{4}-\d{2}$/.test(param)) { el.append(h('div', { class: 'empty-state' }, 'Month not recognised.')); return; }
  const D = await loadPayMonth(ctx.sb, `${param}-01`);
  // the person's current Employee ID (a line keeps the ID it was made with)
  const idOf = (l) => (D.people || []).find((p) => p.id === l.employee_id)?.emp_id || l.emp_code || '';
  const run = D.run;
  const locked = run?.status === 'finalised';
  // Director approval (v2026.11.04): saved → submitted → approved by a Director → finalised
  let AP = null;
  if (run?.id) { try { const r = await ctx.sb.rpc('cms_pay_run_approval', { p_run: run.id }); if (!r.error) AP = r.data; } catch { AP = null; } }
  if (AP && run) Object.assign(run, { submitted_at: AP.submitted_at, approved_at: AP.approved_at });
  const isAdmin = ctx.can(['admin']);
  // CMS: prepare / finalise / reopen follow the CMS special permissions (MyPayroll itself passes 'admin' / 'hr' roles)
  const canPrep = ctx.can(['payroll.prepare']); const canFin = ctx.can(['payroll.finalise']); const canReopen = ctx.can(['payroll.reopen']);
  let lines; let dirty = false; let refreshed = false; let notices = []; let edited = false;   // edited = HR changed something on this page
  if (locked) lines = run.lines;
  else {
    const res = buildRun(D);
    lines = res.lines; notices = [...(D.phase6Errors || []).map((e) => `Could not load ${e}. Check that sql/008_phase6.sql has been run.`), ...(res.notices || [])];
    if (!run) dirty = true;
    else {
      const before = JSON.stringify(runTotals(run.lines).all), after = JSON.stringify(runTotals(lines).all);
      if (before !== after || run.lines.length !== lines.length) { dirty = true; refreshed = true; }
    }
  }
  // December: negative annual leave balances become unpaid leave at the year-end close (PRI-004), so close the year first
  let yearOpen = false;
  if (!locked && D.period.slice(5, 7) === '12') {
    const { data: yc } = await ctx.sb.from('eppd_leave_year_closes').select('year').eq('year', Number(D.period.slice(0, 4))).maybeSingle();
    yearOpen = !yc;
  }
  const companyName = (id) => D.companies.get(Number(id))?.short_name || D.companies.get(Number(id))?.name || (id ? `Company ${id}` : 'No company');

  const head = h('div', {}); const notice = h('div', {}); const facts = h('div', { class: 'facts' }); const compBox = h('section', { class: 'panel' });
  const search = h('input', { type: 'search', placeholder: 'Search name or ID', 'aria-label': 'Search' });
  let onlyWarn = false;
  const warnToggle = h('label', { class: 'check-row small' }, switchToggle(false, (v) => { onlyWarn = v; drawLines(); }, { label: 'Only lines with warnings' }), 'Only lines with warnings');
  // filters and sort for the staff list (remembered in this browser); the cards and the company table above always show the whole month
  const FKEY = 'myp.payroll.filters';
  const F = (() => { try { return { co: '', sort: 'basic_desc', optOut: false, age60: false, ot: false, ...JSON.parse(localStorage.getItem(FKEY) || '{}') }; } catch { return { co: '', sort: 'basic_desc', optOut: false, age60: false, ot: false }; } })();
  const keepF = () => { try { localStorage.setItem(FKEY, JSON.stringify(F)); } catch { /* not kept */ } };
  const personOf = (l) => (D.people || []).find((p) => p.id === l.employee_id);
  const ageOf = (l) => l.inputs?.age ?? (personOf(l)?.dob ? ageForPeriod(personOf(l).dob, D.period) : null);
  const optOutOf = (l) => { if (l.inputs?.flags && 'socso_nei_opt_out' in l.inputs.flags) return !!l.inputs.flags.socso_nei_opt_out;
    const a = (personOf(l)?.employments || []).flatMap((e) => e.assignments || []).find((x) => x.id === l.assignment_id); return a ? statutoryFlags(a, D.period).socso_nei_opt_out : false; };
  const belowMin = (l) => (l.warnings || []).some((w) => w.minwage === 'below');   // minimum wage (v2026.11.05)
  const coSel = h('select', { 'aria-label': 'Company' });
  const sortSel = h('select', { 'aria-label': 'Sort by' }, [['basic_desc', 'Basic salary (high → low)'], ['basic_asc', 'Basic salary (low → high)'], ['name', 'Name (A–Z)'], ['gross', 'Gross (high → low)'], ['net', 'Net paid (high → low)']]
    .map(([v, t]) => h('option', { value: v, selected: F.sort === v }, t)));
  const sw = (key, label) => h('label', { class: 'check-row small' }, switchToggle(F[key], (v) => { F[key] = v; keepF(); drawLines(); }, { label }), label);
  const fillCo = () => { const ids = [...new Set(lines.map((l) => Number(l.company_id)))].sort((a, b) => companyName(a).localeCompare(companyName(b)));
    clear(coSel).append(h('option', { value: '' }, `All companies (${lines.length})`), ...ids.map((id) => h('option', { value: String(id), selected: String(F.co) === String(id) }, `${companyName(id)} (${lines.filter((l) => Number(l.company_id) === id).length})`)));
    if (F.co && !ids.includes(Number(F.co))) { F.co = ''; coSel.value = ''; } };
  coSel.addEventListener('change', () => { F.co = coSel.value; keepF(); drawLines(); });
  sortSel.addEventListener('change', () => { F.sort = sortSel.value; keepF(); drawLines(); });
  const linesBody = h('div', { class: 'table-wrap' });
  const bar = h('div', { class: 'import-bar' });
  el.append(head, notice, facts, compBox,
    h('section', { class: 'panel' }, h('div', { class: 'panel-head filters' }, h('div', { class: 'filter-row', style: 'justify-content:flex-start;gap:1rem;flex-wrap:wrap' }, search, coSel, sortSel, warnToggle),
      h('div', { class: 'filter-row', style: 'justify-content:flex-start;gap:1.2rem;flex-wrap:wrap;margin-top:.5rem' }, sw('optOut', 'NEI opted out'), sw('age60', 'Aged 60 and over'), sw('ot', 'With overtime'), sw('minw', 'Below minimum wage'))), linesBody), bar);
  search.addEventListener('input', drawLines);

  const leaveGuard = (e) => { if (dirty && !locked) { e.preventDefault(); e.returnValue = ''; } };
  window.addEventListener('beforeunload', leaveGuard);
  // v2026.11.04: moving to another CMS page with unsaved changes asks first (the CMS router calls check() before it leaves)
  window.CMS_LEAVE_GUARD = {
    cleanup: () => window.removeEventListener('beforeunload', leaveGuard),
    check: () => (!edited || !dirty || locked ? Promise.resolve(true) : new Promise((resolve) => {
      let answered = false; const answer = (v) => { if (!answered) { answered = true; resolve(v); } };
      openModal({ title: 'Unsaved payroll changes', onClose: () => answer(false),
        body: h('p', {}, `You have changes in ${monthLabel(D.period)} that are not saved yet (items added, inputs changed or a recalculation). Save the draft before leaving?`),
        actions: [{ label: 'Leave without saving', danger: true, onClick: (cl) => { dropBackup(); answer(true); cl(); return true; } },
          { label: 'Save draft and continue', primary: true, onClick: async (cl) => { const ok = await saveRun(true); if (!ok) return false; answer(true); cl(); return true; } }] });
    })),
  };
  // unsaved changes are also kept in this browser, so they can be restored if the page closes before saving
  const BKEY = `myp.unsaved.${D.period}`;
  const dropBackup = () => { try { localStorage.removeItem(BKEY); } catch { /* no storage */ } };
  const keepBackup = () => { if (locked || !edited || !dirty) return; try { localStorage.setItem(BKEY, JSON.stringify({ at: new Date().toISOString(), base: run?.updated_at || null, lines })); } catch { /* full or no storage */ } };
  let backup = null; try { backup = JSON.parse(localStorage.getItem(BKEY) || 'null'); } catch { backup = null; }
  if (backup && (locked || backup.base !== (run?.updated_at || null))) { dropBackup(); backup = null; }   // saved or finalised since: the backup is out of date

  function drawHead() {
    const actions = [];
    actions.push(h('button', { class: 'btn', type: 'button', onclick: exportCsv }, 'Export CSV'));
    if (run) actions.push(h('button', { class: 'btn', type: 'button', onclick: openReport }, locked ? 'Payroll report' : 'Payroll report (draft)'));
    if (!locked) {
      if (canPrep) actions.push(h('button', { class: 'btn', type: 'button', onclick: recalc }, 'Recalculate'));
      if (run && canPrep) actions.push(h('button', { class: 'btn danger', type: 'button', onclick: deleteDraft }, 'Delete draft'));
    } else if (canReopen) actions.push(h('button', { class: 'btn', type: 'button', onclick: reopen }, 'Reopen'));
    clear(head).append(h('p', { class: 'crumbs' }, h('a', { href: '#/payroll' }, 'Monthly payroll'), ` / ${monthLabel(D.period)}`),
      pageHead(`Payroll · ${monthLabel(D.period)}`, locked
        ? `Finalised${run.finalised_at ? ` on ${fmtDateTime(run.finalised_at)}` : ''}. This month is locked${canReopen ? '; you can reopen it with a reason' : ''}.`
        : 'Figures come from salary history, recurring items, unpaid leave and overtime & hours. Click a line to add items (this month only or recurring), type PCB or adjust an amount.',
      statusTag(run), ...actions));
    const n = [];
    if (yearOpen) n.push(h('p', { class: 'setup-warning', style: 'margin-bottom:1rem' }, `The ${D.period.slice(0, 4)} leave year is not closed yet. Close it at `, h('a', { href: `#/leave/year-end?year=${D.period.slice(0, 4)}` }, 'Year-end close'), ' before finalising December: negative annual leave balances become unpaid leave in this payroll, then click Recalculate.'));
    if (backup && !locked) n.push(h('div', { class: 'setup-warning', style: 'margin-bottom:1rem;display:flex;flex-wrap:wrap;gap:.6rem;align-items:center' },
      h('span', {}, h('b', {}, 'Unsaved changes found. '), `Changes made on ${fmtDateTime(backup.at)} in this browser were not saved. Restore them?`),
      h('button', { class: 'btn sm primary', type: 'button', onclick: () => { lines = backup.lines; backup = null; dirty = true; edited = true; toast('Unsaved changes restored. Check them, then Save draft.'); drawAll(); } }, 'Restore'),
      h('button', { class: 'btn sm', type: 'button', onclick: () => { backup = null; dropBackup(); drawHead(); } }, 'Discard')));
    if (refreshed) n.push(h('p', { class: 'setup-warning', style: 'margin-bottom:1rem' }, 'Figures were refreshed from the latest salary, leave and overtime records since this draft was saved. Save to keep them.'));
    if (AP && !locked) {
      const st = AP.approved_at ? `Approved by ${AP.approved_by} on ${fmtDateTime(AP.approved_at)}${AP.approval_note ? ` – “${AP.approval_note}”` : ''}. Ready to finalise.`
        : AP.submitted_at ? `Submitted for approval by ${AP.submitted_by} on ${fmtDateTime(AP.submitted_at)}. Waiting for a Director.`
        : AP.approval_note ? `Returned by a Director: “${AP.approval_note}”. Correct, save and submit again.`
        : 'Not submitted for approval yet. Save the draft, check it (Payroll report), then submit it for a Director to approve before finalising.';
      n.push(h('p', { class: AP.approved_at ? 'small' : 'setup-warning', style: 'margin-bottom:1rem' }, h('b', {}, 'Approval: '), st,
        dirty && (AP.submitted_at || AP.approved_at) ? ' The figures have changed since then; saving clears the approval and the month must be submitted again.' : ''));
    }
    if (run?.reopen_reason && !locked) n.push(h('p', { class: 'setup-warning', style: 'margin-bottom:1rem' }, `Reopened by an admin: ${run.reopen_reason}`));
    // v2026.12.03: checks before finalising
    if (!locked) n.push(drawChecks());
    // v2026.12.01: leavers whose final settlement HR has not confirmed yet (the default, automatic payout, is used until then)
    const unconf = locked ? [] : unconfirmedSettlements();
    if (unconf.length) n.push(h('div', { class: 'setup-warning settle-confirm', style: 'margin-bottom:1rem' },
      h('p', { style: 'margin:0 0 .5rem' }, h('b', {}, `Final settlement not confirmed (${unconf.length}). `), 'Unused annual leave is paid out automatically until HR confirms it. Change it if the payout is different (e.g. the staff worked to the end of the notice, or only part is paid).'),
      ...unconf.map((l) => h('div', { class: 'settle-row', style: 'display:flex;flex-wrap:wrap;gap:.6rem;align-items:center;margin:.3rem 0' },
        h('span', { style: 'flex:1 1 20rem' }, h('b', {}, l.emp_name), ' · ', (l.warnings.find((w) => w.kind === 'settlement')?.text || '').replace(/^Final settlement not confirmed: /, '').replace(/ Confirm it, or change it.*$/, '')),
        canPrep ? h('button', { class: 'btn sm primary', type: 'button', 'data-settle-confirm': l.inputs.settlement.employment_id, onclick: () => confirmSettlement(l) }, 'Confirm') : null,
        canPrep ? h('a', { class: 'btn sm', href: `#/payroll/settlement?edit=${l.inputs.settlement.employment_id}&back=${ym(D.period)}` }, 'Change') : null))));
    for (const t of locked ? [] : notices) n.push(h('p', { class: 'setup-warning', style: 'margin-bottom:1rem' }, t));
    if (locked && run.source === 'import') n.push(h('p', { class: 'small muted', style: 'margin-bottom:1rem' }, 'Imported from the MEG-EPPD workbook: the figures are exactly as the workbook calculated them.'));
    clear(notice).append(...n);
  }

  function drawTotals() {
    const T = runTotals(lines); const a = T.all;
    const warnLines = lines.filter((l) => !l.excluded && (l.warnings || []).some((w) => w.level === 'warn')).length;
    clear(facts).append(...[[a.lines, 'staff paid'], [money(a.gross), 'gross pay'],
      [money(a.epf_ee), 'EPF employee'], [money(a.epf_er), 'EPF employer'],
      [money(statVal(a, 'socso_ee_inv')), 'SOCSO employee – invalidity'], [money(a.socso_ee_nei), 'SOCSO employee – NEI'], [money(a.socso_er), 'SOCSO employer'],
      [money(a.eis_ee), 'EIS employee'], [money(a.eis_er), 'EIS employer'], [money(a.pcb), 'PCB'],
      [money(a.net_paid), 'net paid to staff'], [money(a.employer_cost), 'total employer cost'], [warnLines, 'lines with warnings']]
      .map(([v, l]) => h('div', { class: `fact ${l.includes('warnings') && v ? 'bad' : ''}` }, h('b', {}, v), h('span', {}, l))));
    const ids = Object.keys(T.companies);
    clear(compBox).append(h('div', { class: 'panel-head' }, h('h2', {}, 'By paying company')),
      h('div', { class: 'table-wrap' }, h('table', { class: 'data' },
        h('thead', {}, h('tr', {}, ['Company', 'Staff', 'Gross', ...STAT_COLS.map((c) => c[1]), 'PCB', 'Net paid'].map((x, i) => h('th', { class: i ? 'num' : '' }, x)))),
        h('tbody', {}, ids.map((id) => { const c = T.companies[id];
          return h('tr', {}, h('td', {}, companyName(id)), h('td', { class: 'num' }, c.lines), ...['gross', ...STAT_COLS.map((x) => x[0]), 'pcb'].map((k) => h('td', { class: 'num' }, money(statVal(c, k)))), h('td', { class: 'num strong' }, money(c.net_paid))); })),
        h('tfoot', {}, h('tr', {}, h('th', {}, 'Total'), h('th', { class: 'num' }, a.lines), ...['gross', ...STAT_COLS.map((x) => x[0]), 'pcb', 'net_paid'].map((k) => h('th', { class: 'num' }, money(statVal(a, k)))))))),
      h('p', { class: 'small muted', style: 'margin-top:.6rem' }, STAT_LEGEND));
  }

  function drawLines() {
    const q = search.value.trim().toLowerCase();
    fillCo();
    const S = new Map(lines.map((l) => [l, lineSummary(l)]));
    const shown = lines.filter((l) => (!q || `${l.emp_name} ${idOf(l)} ${l.emp_code || ''}`.toLowerCase().includes(q)) && (!onlyWarn || (l.warnings || []).some((w) => w.level === 'warn'))
      && (!F.co || String(l.company_id) === String(F.co)) && (!F.optOut || optOutOf(l)) && (!F.age60 || (ageOf(l) ?? 0) >= 60) && (!F.ot || S.get(l).overtime > 0) && (!F.minw || belowMin(l)));
    const by = { name: (a, b) => String(a.emp_name).localeCompare(String(b.emp_name)), basic_desc: (a, b) => S.get(b).basic - S.get(a).basic || by.name(a, b),
      basic_asc: (a, b) => S.get(a).basic - S.get(b).basic || by.name(a, b), gross: (a, b) => (b.gross || 0) - (a.gross || 0) || by.name(a, b), net: (a, b) => (b.net_paid || 0) - (a.net_paid || 0) || by.name(a, b) };
    shown.sort(by[F.sort] || by.basic_desc);
    const sum = (f) => r2(shown.filter((l) => !l.excluded).reduce((a, l) => a + (Number(f(l)) || 0), 0));
    const filtered = shown.length !== lines.length;
    clear(linesBody).append(h('table', { class: 'data clickable' },
      h('thead', {}, h('tr', {}, ['Employee', 'Company', 'Basic', 'Overtime', 'Other pay', 'Unpaid leave', 'Gross', ...STAT_COLS_EE.map((c) => c[1]), 'PCB', 'Net paid'].map((x, i) => h('th', { class: i >= 2 ? 'num' : '' }, x)))),
      h('tbody', {}, shown.length ? shown.map((l) => {
        const s = lineSummary(l); const warn = (l.warnings || []).filter((w) => w.level === 'warn').length;
        const tr = h('tr', { class: l.excluded ? 'inactive' : '' },
          h('td', {}, h('span', { class: 'strong' }, l.emp_name), warn ? h('span', { class: 'tag warn', style: 'margin-left:.4rem', title: l.warnings.map((w) => w.text).join('\n') }, `${warn} warning${warn > 1 ? 's' : ''}`) : null,
            l.excluded ? h('span', { class: 'tag', style: 'margin-left:.4rem' }, 'Left out') : null, h('div', { class: 'small muted' }, idOf(l))),
          h('td', { class: 'small' }, companyName(l.company_id)),
          h('td', { class: 'num' }, money(s.basic)), h('td', { class: 'num' }, s.overtime ? money(s.overtime) : ''), h('td', { class: 'num' }, s.other ? money(s.other) : ''),
          h('td', { class: 'num' }, s.unpaid ? `−${money(s.unpaid)}` : ''), h('td', { class: 'num' }, money(l.gross)),
          ...STAT_COLS_EE.map(([k]) => h('td', { class: 'num' }, money(statVal(l, k)))),
          h('td', { class: 'num' }, l.pcb ? money(l.pcb) : '', l.inputs?.pcb?.auto && !(l.overrides?.pcb !== undefined && l.overrides?.pcb !== null && l.overrides?.pcb !== '') ? h('div', { class: 'small muted' }, 'auto') : null),
          h('td', { class: 'num strong' }, money(l.net_paid), s.claims ? h('div', { class: 'small muted' }, `incl. claims ${money(s.claims)}`) : null));
        tr.addEventListener('click', () => openLine(l));
        return tr;
      }) : h('tr', {}, h('td', { colspan: 13, class: 'muted' }, lines.length ? 'No lines match.' : 'Nobody is employed in this month.'))),
      shown.length ? h('tfoot', {}, h('tr', {}, h('th', { colspan: 2 }, filtered ? `Showing ${shown.length} of ${lines.length}` : `All ${lines.length}`),
        h('th', { class: 'num' }, money(sum((l) => S.get(l).basic))), h('th', { class: 'num' }, money(sum((l) => S.get(l).overtime))), h('th', { class: 'num' }, money(sum((l) => S.get(l).other))),
        h('th', { class: 'num' }, money(sum((l) => S.get(l).unpaid))), h('th', { class: 'num' }, money(sum((l) => l.gross))), ...STAT_COLS_EE.map(([k]) => h('th', { class: 'num' }, money(sum((l) => statVal(l, k))))),
        h('th', { class: 'num' }, money(sum((l) => l.pcb))), h('th', { class: 'num' }, money(sum((l) => l.net_paid))))) : null));
  }

  function drawBar() {
    keepBackup();
    if (locked) { clear(bar).append(h('p', { class: 'small muted' }, 'Finalised months cannot be changed. Corrections go into the next month.')); return; }
    if (!canPrep && !canFin) { clear(bar).append(h('p', { class: 'small muted' }, 'View only: you can see this month but not prepare or finalise it.')); return; }
    const save = canPrep ? h('button', { class: 'btn', type: 'button', onclick: () => saveRun() }, run ? 'Save draft' : 'Save as draft') : null;
    const submitted = !!run?.submitted_at; const approved = !!run?.approved_at;
    const sub = canPrep && run && !submitted && !dirty ? h('button', { class: 'btn', type: 'button', onclick: submitRun }, 'Submit for approval') : null;
    const dec = AP?.can_approve && submitted && !approved && !dirty ? [h('button', { class: 'btn', type: 'button', onclick: () => decide('return') }, 'Return'),
      h('button', { class: 'btn primary', type: 'button', onclick: () => decide('approve') }, `Approve ${monthLabel(D.period)}`)] : [];
    const fin = canFin ? h('button', { class: 'btn primary', type: 'button', onclick: finalise, disabled: !approved || dirty,
      title: approved && !dirty ? '' : 'A Director must approve the saved figures first' }, `Finalise ${monthLabel(D.period)}`) : null;
    clear(bar).append(h('p', { class: `small ${dirty ? 'strong' : 'muted'}` }, dirty ? 'Unsaved changes.' : approved ? 'Saved and approved.' : submitted ? 'Saved; waiting for approval.' : 'All changes saved.'),
      h('div', { class: 'side-actions' }, save, sub, ...dec, fin));
  }
  const drawAll = () => { drawHead(); drawTotals(); drawLines(); drawBar(); };

  // ---------------------------------------------------------- checks before finalising (v2026.12.03)
  let CK = null; let ckBusy = false; let ckShowDone = false;
  const openChecks = () => (CK ? CK.items.filter((i) => isOpen(i, CK.acks)) : []);
  async function refreshChecks() {
    if (locked) return;
    try { CK = await payrollChecks(ctx.sb, D, lines); } catch (e) { CK = { items: [], acks: new Map(), errors: [e.message || String(e)] }; }
    drawHead();
  }
  function drawChecks() {
    const box = h('div', { class: 'pay-checks setup-warning', style: 'margin-bottom:1rem' });
    if (!CK) { box.append(h('p', { class: 'small', style: 'margin:0' }, 'Checking the month for irregularities…')); return box; }
    const open = openChecks(); const done = CK.items.filter((i) => !isOpen(i, CK.acks));
    if (!open.length && !CK.errors.length) {
      box.className = 'pay-checks small'; box.append(h('p', { style: 'margin:0' }, h('b', {}, 'Checks before finalising: '), 'nothing to look at.',
        done.length ? [` ${done.length} confirmed earlier. `, h('a', { href: '#', onclick: (e) => { e.preventDefault(); ckShowDone = !ckShowDone; drawHead(); } }, ckShowDone ? 'Hide' : 'Show')] : ''));
      if (ckShowDone) box.append(...done.map((i) => checkRow(i, true)));
      return box;
    }
    box.append(h('p', { style: 'margin:0 0 .5rem' }, h('b', {}, `Checks before finalising (${open.length}). `),
      'Things that changed or look irregular this month. Fix them, or confirm they are right; nothing changes pay by itself.',
      done.length ? [` ${done.length} confirmed. `, h('a', { href: '#', onclick: (e) => { e.preventDefault(); ckShowDone = !ckShowDone; drawHead(); } }, ckShowDone ? 'Hide' : 'Show')] : ''));
    box.append(...open.map((i) => checkRow(i, false)));
    if (ckShowDone) box.append(...done.map((i) => checkRow(i, true)));
    if (CK.errors.length) box.append(h('p', { class: 'small muted', style: 'margin:.4rem 0 0' }, `Some checks could not run: ${CK.errors.join(' · ')}`));
    return box;
  }
  function checkRow(i, isDone) {
    const a = CK.acks.get(i.key);
    return h('div', { class: 'check-item', 'data-check': i.key, style: 'display:flex;flex-wrap:wrap;gap:.6rem;align-items:flex-start;margin:.45rem 0;padding-top:.45rem;border-top:1px solid var(--line, #e5e7eb)' },
      h('div', { style: 'flex:1 1 26rem' },
        h('div', {}, h('b', {}, i.name), ' ', h('span', { class: `tag ${isDone ? 'ok' : 'warn'}` }, CHECK_TITLES[i.kind] || i.kind)),
        h('div', {}, i.text),
        i.detail?.length ? h('ul', { class: 'small', style: 'margin:.2rem 0 0 1rem;padding:0' }, i.detail.map((d) => h('li', {}, d))) : null,
        isDone && a ? h('div', { class: 'small muted' }, `Confirmed${a.acked_by_name ? ` by ${a.acked_by_name}` : ''} on ${fmtDateTime(a.acked_at)}`) : null),
      !isDone && canPrep ? h('div', { style: 'display:flex;gap:.4rem;flex-wrap:wrap' },
        i.fix ? h('button', { class: 'btn sm primary', type: 'button', 'data-fix': i.key, onclick: () => fixCheck(i) }, i.fix.label) : null,
        i.kind === 'changes' ? h('button', { class: 'btn sm', type: 'button', onclick: recalc }, 'Recalculate') : null,
        h('button', { class: 'btn sm', type: 'button', 'data-ack': i.key, onclick: () => confirmCheck(i) }, 'Confirm')) : null);
  }
  async function confirmCheck(i) {
    if (ckBusy) return; ckBusy = true;
    const { error } = await ackCheck(ctx.sb, D.period, i, ctx.me?.display_name || ctx.me?.email || null);
    ckBusy = false; if (failed(error, 'Confirm')) return;
    CK.acks.set(i.key, { check_key: i.key, fingerprint: i.fingerprint, acked_by_name: ctx.me?.display_name || ctx.me?.email || null, acked_at: new Date().toISOString() });
    toast('Confirmed.'); drawHead();
  }
  async function fixCheck(i) {
    if (ckBusy) return; ckBusy = true;
    try {
      if (i.fix.kind === 'settle') {
        const { id, created_at, updated_at, ...row } = i.fix.row;
        const { data, error } = await ctx.sb.from('eppd_settlements').upsert(row, { onConflict: 'employment_id' }).select().single();
        if (failed(error, 'Update the final settlement')) return;
        D.settlements.set(i.fix.employment_id, data || row);
      } else if (i.fix.kind === 'leave_type') {
        const { error } = await ctx.sb.from('eppd_leave_records').update({ leave_type: i.fix.to }).eq('id', i.fix.leave_id);
        if (failed(error, 'Change the leave')) return;
        const fresh = await loadPayMonth(ctx.sb, D.period);
        for (const k of ['time', 'leave', 'buybacks', 'settlements', 'leaverAL', 'leaveYear', 'claims', 'loans']) if (k in fresh) D[k] = fresh[k];
      }
      const res = buildRun({ ...D, existing: lines });
      lines = res.lines; notices = res.notices || []; dirty = true; edited = true; drawAll();
      toast(`${i.name}: done. The month is recalculated; save the draft.`);
      await refreshChecks();
    } finally { ckBusy = false; }
  }

  // ---------------------------------------------------------- actions
  function unconfirmedSettlements() { return lines.filter((l) => !l.excluded && l.inputs?.settlement?.confirmed === false); }
  async function confirmSettlement(l) {
    const emId = l.inputs.settlement.employment_id;
    const { data, error } = await ctx.sb.from('eppd_settlements').upsert({ employment_id: emId, al_mode: 'auto', notice_mode: 'none', recover_loans: true,
      note: `Confirmed in payroll ${monthLabel(D.period)}: unused annual leave paid out as worked out` }, { onConflict: 'employment_id' }).select().single();
    if (failed(error, 'Confirm')) return;
    if (!(D.settlements instanceof Map)) D.settlements = new Map();
    D.settlements.set(emId, data || { employment_id: emId, al_mode: 'auto', notice_mode: 'none', recover_loans: true });
    const res = buildRun({ ...D, existing: lines });
    lines = res.lines; notices = res.notices || []; dirty = true; edited = true; drawAll();
    toast(`Final settlement confirmed for ${l.emp_name}. Save the draft to keep the month up to date.`);
  }
  function recalc() {
    const res = buildRun({ ...D, existing: lines });
    lines = res.lines; notices = res.notices || []; dirty = true; edited = true; drawAll(); refreshChecks();
    toast(res.skipped.length ? `Recalculated. ${res.skipped.length} line(s) removed: ${res.skipped.map((s) => s.name).join(', ')}.` : 'Recalculated from the latest records.');
  }
  const dbLine = (l) => ({ employee_id: l.employee_id, assignment_id: l.assignment_id, company_id: l.company_id, emp_name: l.emp_name, emp_code: l.emp_code,
    mode: l.mode || 'auto', excluded: !!l.excluded, items: l.items, overrides: l.overrides || {}, inputs: l.inputs || {}, warnings: l.warnings || [], note: l.note || null,
    gross: l.gross, epf_wage: l.epf_wage, socso_wage: l.socso_wage, eis_wage: l.eis_wage, ...Object.fromEntries(STAT_KEYS.map((k) => [k, l[k]])), socso_ee_nei: l.socso_ee_nei || 0,
    pcb: l.pcb, net: l.net, personal_deductions: l.personal_deductions, reimbursements: l.reimbursements || 0, net_paid: l.net_paid });
  async function saveRun(quiet = false) {
    const { data, error } = await ctx.sb.rpc('eppd_save_pay_run', { p: { period: D.period, notes: run?.notes || null, totals: runTotals(lines), lines: lines.map(dbLine),
      expected_updated_at: run?.updated_at || null } });
    if (failed(error, 'Save')) return null;
    dirty = false; edited = false; dropBackup();
    if (!quiet) { toast(`${monthLabel(D.period)} saved as a draft.`); reload(); }
    return data;
  }
  async function finalise() {
    const a = runTotals(lines).all;
    const warn = lines.filter((l) => !l.excluded && (l.warnings || []).some((w) => w.level === 'warn')).length;
    const noPcb = lines.filter((l) => !l.excluded && !Number(l.pcb)).length;
    const msg = `${warn ? `${warn} line(s) still have warnings. ` : ''}Lock ${monthLabel(D.period)}: ${a.lines} staff, gross RM${money(a.gross)}, net paid RM${money(a.net_paid)}. ` +
      `${noPcb} line(s) have no PCB. After finalising nobody can change this month; corrections go into the next month.`;
    if (dirty) { toast('The figures changed since they were approved. Save, submit and have them approved again.', 'error', 7000); return; }
    if (!run?.approved_at) { toast('A Director must approve this month first.', 'error'); return; }
    if (!(await confirmDialog(`Finalise ${monthLabel(D.period)}`, msg, 'Finalise'))) return;
    const { error } = await ctx.sb.rpc('eppd_finalise_pay_run', { p_run: run.id });
    if (failed(error, 'Finalise')) { reload(); return; }
    toast(`${monthLabel(D.period)} finalised.`); reload();
  }
  async function submitRun() {
    if (dirty) { toast('Save the draft first.', 'error'); return; }
    const a = runTotals(lines).all;
    const unconf = unconfirmedSettlements(); const oc = openChecks();
    if (!(await confirmDialog(`Submit ${monthLabel(D.period)} for approval`, `${oc.length ? `${oc.length} check(s) before finalising are still open (${[...new Set(oc.map((i) => i.name))].slice(0, 5).join(', ')}). ` : ''}${unconf.length ? `${unconf.length} leaver(s)' final settlement not confirmed (automatic payout used): ${unconf.map((l) => l.emp_name).join(', ')}. Submit anyway? ` : ''}${a.lines} staff, gross RM${money(a.gross)}, net paid RM${money(a.net_paid)}. A Director approves it before it can be finalised. Saving again later clears the submission.`, 'Submit'))) return;
    const { error } = await ctx.sb.rpc('cms_pay_run_submit', { p_run: run.id });
    if (failed(error, 'Submit')) return;
    toast(`${monthLabel(D.period)} submitted for approval.`); reload();
  }
  function decide(kind) {
    const f = field(kind === 'approve' ? 'Note (optional)' : 'Reason (shown to HR)', { type: 'textarea', required: kind === 'return' });
    const a = runTotals(lines).all;
    openModal({ title: `${kind === 'approve' ? 'Approve' : 'Return'} ${monthLabel(D.period)}`, body: h('div', {},
      h('p', { style: 'margin-bottom:.8rem' }, kind === 'approve' ? `Approve the saved figures: ${a.lines} staff, gross RM${money(a.gross)}, net paid RM${money(a.net_paid)}. Check the payroll report first. HR can then finalise the month.` : 'Send it back to HR to correct. They save and submit it again.'), f),
      actions: [{ label: kind === 'approve' ? 'Approve' : 'Return to HR', primary: kind === 'approve', danger: kind === 'return', onClick: async (close) => {
        const note = f.getValue(); if (kind === 'return' && !note) { toast('Give a reason.', 'error'); return false; }
        const { error } = await ctx.sb.rpc('cms_pay_run_decide', { p_run: run.id, p_decision: kind, p_note: note || null });
        if (failed(error, kind === 'approve' ? 'Approve' : 'Return')) return false;
        close(); toast(kind === 'approve' ? `${monthLabel(D.period)} approved.` : `${monthLabel(D.period)} returned to HR.`); reload(); return true;
      } }] });
  }
  function openReport() {
    if (dirty && !locked) { toast('Save the draft first, so the report shows the saved figures.', 'error'); return; }
    location.hash = `#/payroll/reports?view=report&month=${ym(D.period)}${locked ? '' : '&draft=1'}`;
  }
  async function deleteDraft() {
    if (!(await confirmDialog('Delete draft', `Delete the ${monthLabel(D.period)} draft and every change typed into it? Salary, leave and overtime records are not affected.`, 'Delete draft', true))) return;
    const { error } = await ctx.sb.from('eppd_pay_runs').delete().eq('id', run.id);
    if (failed(error, 'Delete')) return;
    dirty = false; edited = false; dropBackup(); toast('Draft deleted.'); location.hash = '#/payroll';
  }
  function reopen() {
    const f = field('Reason (kept in the audit log)', { type: 'textarea', required: true });
    openModal({ title: `Reopen ${monthLabel(D.period)}`, body: h('div', {}, h('p', { style: 'margin-bottom:.8rem' }, 'Reopening unlocks the month so it can be changed and finalised again. Payslips already given out will no longer match until it is finalised again.'), f),
      actions: [{ label: 'Reopen month', danger: true, onClick: async (close) => {
        const reason = f.getValue(); if (!reason) { toast('Give a reason.', 'error'); return false; }
        const { error } = await ctx.sb.rpc('eppd_reopen_pay_run', { p_run: run.id, p_reason: reason });
        if (failed(error, 'Reopen')) return false;
        close(); toast(`${monthLabel(D.period)} reopened.`); reload(); return true;
      } }] });
  }
  function reload() { window.removeEventListener('beforeunload', leaveGuard); window.dispatchEvent(new HashChangeEvent('hashchange')); }
  function exportCsv() {
    const cols = ['Employee ID', 'Name', 'Company', 'Basic', 'Overtime', 'Other pay', 'Unpaid leave', 'Gross', 'EPF wage', 'EPF ee', 'EPF er', 'SOCSO wage', 'SOCSO ee Inv.', 'SOCSO ee NEI', 'SOCSO ee total', 'SOCSO er', 'EIS wage', 'EIS ee', 'EIS er', 'PCB', 'Net', 'Personal deductions', 'Claims', 'Net paid', 'Left out', 'Warnings'];
    const rows = lines.map((l) => { const s = lineSummary(l); return [idOf(l), l.emp_name, companyName(l.company_id), s.basic, s.overtime, s.other, s.unpaid, l.gross, l.epf_wage, l.epf_ee, l.epf_er, l.socso_wage, statVal(l, 'socso_ee_inv'), statVal(l, 'socso_ee_nei'), l.socso_ee, l.socso_er, l.eis_wage, l.eis_ee, l.eis_er, l.pcb, l.net, l.personal_deductions, s.claims, l.net_paid, l.excluded ? 'Yes' : '', (l.warnings || []).map((w) => w.text).join(' | ')]; });
    const csv = [cols, ...rows].map((r) => r.map((v) => { const s = String(v ?? ''); return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s; }).join(',')).join('\r\n');
    const a = h('a', { href: URL.createObjectURL(new Blob(['﻿' + csv], { type: 'text/csv' })), download: `payroll_${ym(D.period)}.csv` }); document.body.append(a); a.click(); a.remove();
  }

  // ---------------------------------------------------------- one line
  // ---------------------------------------------------------- inputs of one line (overtime, hours, leave) — edited from the line window
  let peopleCache = null;
  const ymOf = () => ym(D.period);
  async function inputsPanel(L, onChanged) {
    const box = h('div', { class: 'inputs-panel' }, h('div', { class: 'loading' }, 'Loading this month’s overtime, hours and leave…'));
    const month = ymOf(); const start = D.period, end = lastDayOfMonth(D.period);
    const load = async () => {
      const [time, leave, monthOtcf] = await Promise.all([
        fetchAll(() => ctx.sb.from('eppd_time_entries').select('*').eq('employee_id', L.employee_id).or(`and(work_date.gte.${start},work_date.lte.${end}),pay_period.eq.${start}`).order('work_date')),
        fetchAll(() => ctx.sb.from('eppd_leave_records').select('*').eq('employee_id', L.employee_id).lte('date_from', end).gte('date_to', start).order('date_from')),
        fetchAll(() => ctx.sb.from('eppd_time_entries').select('employee_id,otcf_submission_id').or(`and(work_date.gte.${start},work_date.lte.${end}),pay_period.eq.${start}`).not('otcf_submission_id', 'is', null)),
      ]);
      if (!peopleCache) peopleCache = await loadPeople(ctx.sb, D.ref);
      const hourly = L.inputs?.basis === 'hourly';
      // entries worked here but paid in a later month (late claims) are shown there, not here
      const here = time.filter((e) => !e.pay_period || e.pay_period === start);
      const pt = here.filter((e) => e.category === 'PT_HOURS' && e.work_date >= start); const ot = here.filter((e) => e.category !== 'PT_HOURS');
      const ptTotal = Math.round(pt.reduce((s, e) => s + Number(e.hours), 0) * 100) / 100;
      const done = async () => { await onChanged(); };
      const ptIn = h('input', { type: 'number', step: '0.25', min: 0, value: ptTotal || '', placeholder: '0', 'aria-label': 'Total part-time hours', style: 'width:7rem;text-align:right' });
      const ptSave = h('button', { class: 'btn sm primary', type: 'button', onclick: async () => {
        const { error } = await savePtTotal(ctx.sb, { employeeId: L.employee_id, month, total: Number(ptIn.value) || 0, entries: pt });
        if (!failed(error, 'Save hours')) { toast('Hours saved.'); done(); }
      } }, 'Save total');
      const timeRow = (e) => h('li', {}, `${e.work_date.slice(8, 10)}/${e.work_date.slice(5, 7)} · ${OT_CATEGORIES[e.category]?.label || e.category} · ${Number(e.hours)} h`,
        e.source === 'otcf' ? h('span', { class: 'tag info', style: 'margin-left:.3rem' }, 'OTCF') : null,
        e.work_date < start ? h('span', { class: 'tag warn', style: 'margin-left:.3rem', title: 'Worked in an earlier month; paid this month at that month’s rate' }, 'late claim') : null,
        h('button', { class: 'linkish small', type: 'button', style: 'margin-left:.4rem', onclick: () => editTimeEntry(ctx, { people: peopleCache, month, entry: e, employeeId: L.employee_id, onSaved: done }) }, 'edit'),
        h('button', { class: 'linkish small', type: 'button', style: 'margin-left:.4rem', onclick: async () => {
          if (!(await confirmDialog('Remove overtime', `Remove ${OT_CATEGORIES[e.category]?.label || e.category}, ${Number(e.hours)} h on ${e.work_date}?${e.source === 'otcf' ? ' It came from an OTCF claim; you can pull the claim again later.' : ''}`, 'Remove', true))) return;
          const { error } = await ctx.sb.from('eppd_time_entries').delete().eq('id', e.id);
          if (!failed(error, 'Remove')) { toast('Overtime removed.'); done(); }
        } }, 'remove'));
      clear(box).append(h('h3', {}, `Inputs for ${monthLabel(D.period)}`),
        h('div', { class: 'inputs-grid' },
          h('div', { class: 'block' }, h('h4', {}, 'Overtime'),
            ot.length ? h('ul', {}, ot.map(timeRow)) : h('p', { class: 'small muted' }, 'No overtime recorded.'),
            h('div', { class: 'btn-row' },
              h('button', { class: 'btn sm', type: 'button', onclick: () => pullOtcf(ctx, { month, people: peopleCache, entries: monthOtcf, onlyEmployeeId: L.employee_id, onSaved: done }) }, 'Pull approved OTCF'),
              h('button', { class: 'btn sm ghost', type: 'button', onclick: () => editTimeEntry(ctx, { people: peopleCache, month, employeeId: L.employee_id, onSaved: done }) }, 'Add overtime'))),
          hourly || pt.length ? h('div', { class: 'block' }, h('h4', {}, 'Part-time hours'),
            h('p', { class: 'small muted', style: 'margin:0 0 .4rem' }, pt.length ? `${ptTotal} h recorded (${pt.length} entr${pt.length === 1 ? 'y' : 'ies'})` : 'No hours recorded yet.'),
            h('div', { class: 'btn-row', style: 'align-items:center' }, h('span', { class: 'small' }, 'Total this month'), ptIn, ptSave)) : null,
          h('div', { class: 'block' }, h('h4', {}, 'Leave this month'),
            leave.length ? h('ul', {}, leave.map((r) => h('li', {}, `${LEAVE_LABELS[r.leave_type] || r.leave_type} · ${r.leave_type === 'UPH' ? `${Number(r.hours || 0)} h` : `${Number(r.days)} day${Number(r.days) === 1 ? '' : 's'}`} · ${r.date_from === r.date_to ? r.date_from : `${r.date_from} – ${r.date_to}`}${r.status === 'cancelled' ? ' (cancelled)' : ''}`,
              h('button', { class: 'linkish small', type: 'button', style: 'margin-left:.4rem', onclick: async () => {
                const year = Number(D.period.slice(0, 4));
                const [LY, holidays] = await Promise.all([loadLeaveYear(ctx.sb, year), loadHolidaySet(ctx.sb, [year - 1, year, year + 1])]);
                openLeaveForm(ctx, LY, holidays, LY.ref.policies.working_week || { rest_days: [0], off_days: [6] }, r, { employeeId: L.employee_id, onSaved: done });
              } }, 'edit'),
              h('button', { class: 'linkish small', type: 'button', style: 'margin-left:.4rem', onclick: async () => {
                if (!(await confirmDialog('Delete leave record', `Delete this ${LEAVE_LABELS[r.leave_type] || r.leave_type} (${Number(r.days)} day${Number(r.days) === 1 ? '' : 's'}, ${r.date_from}${r.date_to !== r.date_from ? ` – ${r.date_to}` : ''})? Leave balances and this payroll line update straight away. To keep a trace, use edit and mark it cancelled instead.`, 'Delete', true))) return;
                const { error } = await ctx.sb.from('eppd_leave_records').delete().eq('id', r.id);
                if (!failed(error, 'Delete')) { toast('Leave record deleted.'); done(); }
              } }, 'delete')))) : h('p', { class: 'small muted' }, 'No leave recorded.'),
            h('div', { class: 'btn-row' }, h('button', { class: 'btn sm', type: 'button', onclick: async () => {
              const year = Number(D.period.slice(0, 4));
              const [LY, holidays] = await Promise.all([loadLeaveYear(ctx.sb, year), loadHolidaySet(ctx.sb, [year - 1, year, year + 1])]);
              openLeaveForm(ctx, LY, holidays, LY.ref.policies.working_week || { rest_days: [0], off_days: [6] }, null, { employeeId: L.employee_id, onSaved: done });
            } }, 'Record leave (unpaid, annual, sick…)'),
            h('a', { class: 'btn sm ghost', href: `#/leave/audit?month=${month}`, target: '_blank', rel: 'noopener' }, 'Leave by month'))),
          h('div', { class: 'block' }, h('h4', {}, 'Salary & allowances'),
            h('p', { class: 'small muted', style: 'margin:0 0 .4rem' }, 'Salary changes are made on the employee page. Recurring items (allowances, loans…) can be added, ended or edited below.'),
            h('div', { class: 'btn-row' }, h('a', { class: 'btn sm', href: `#/employees/${L.employee_id}?tab=pay`, target: '_blank', rel: 'noopener' }, 'Open employee (new tab)')))),
        h('p', { class: 'small muted', style: 'margin:.5rem 0 0' }, 'Saving any of these recalculates this line straight away. Then click Apply, and Save draft when you are done.'));
    };
    try { await load(); } catch (e) { clear(box).append(h('p', { class: 'setup-warning' }, `Could not load this month’s inputs: ${e.message || e}`)); }
    box.reload = load;
    return box;
  }

  function openLine(orig) {
    let L = JSON.parse(JSON.stringify(orig));
    const ro = locked;
    // a SOCSO employee total typed before the invalidity / NEI split: turn it into the two boxes
    const hasOv = (v) => v !== null && v !== undefined && v !== '';
    if (!ro && L.mode !== 'fixed' && hasOv(L.overrides?.socso_ee)) {
      const c = recomputeLine(L, D);
      L.overrides = { ...L.overrides, socso_ee_inv: statVal(c, 'socso_ee_inv'), socso_ee_nei: statVal(c, 'socso_ee_nei') };
      delete L.overrides.socso_ee;
    }
    const box = h('div', {});
    const holder = h('div', {});
    let lastType = null;
    const key = (x) => `${x.employee_id}|${x.company_id || 0}`;
    const k0 = key(L);
    /** Inputs or recurring items changed: reload them, rebuild the month and show this line again. */
    async function refreshLine({ people = false } = {}) {
      const i = lines.findIndex((x) => key(x) === k0);
      if (i >= 0) lines[i] = recomputeLine(L, D);
      Object.assign(D, await loadPayInputs(ctx.sb, D.period, D.period));
      if (people) D.people = await loadPayPeople(ctx.sb, D.ref);
      const res = buildRun({ ...D, existing: lines });
      lines = res.lines; notices = res.notices || []; dirty = true; edited = true;
      const fresh = lines.find((x) => key(x) === k0);
      if (fresh) { orig = fresh; L = JSON.parse(JSON.stringify(fresh)); }
      draw(); drawAll(); holder.firstChild?.reload?.();
      toast(`${L.emp_name}: line recalculated.`);
    }
    // edits arrive on 'change' (fired on blur); redraw on the next tick so the field being left is not removed mid-event
    let pending = false;
    const redraw = () => { if (pending) return; pending = true; setTimeout(() => { pending = false; draw(); }, 0); };
    const draw = () => {
      L = recomputeLine(L, D);
      const g = groupItems(L.items); const inp = L.inputs || {};
      const itemRow = (i) => {
        const idx = L.items.indexOf(i);
        let amountCell;
        if (ro || L.mode === 'fixed') amountCell = h('td', { class: 'num' }, money(itemAmount(i)));
        else if (i.auto) {
          const x = h('input', { type: 'number', step: '0.01', value: i.override ?? '', placeholder: money(i.amount), 'aria-label': `Amount for ${i.label}`, style: 'width:8rem;text-align:right' });
          x.addEventListener('change', () => { i.override = x.value === '' ? null : Number(x.value); redraw(); });
          amountCell = h('td', { class: 'num' }, x, i.override !== null && i.override !== undefined ? h('div', { class: 'small muted' }, `calculated ${money(i.amount)}`) : null);
        } else {
          const x = h('input', { type: 'number', step: '0.01', value: i.amount, 'aria-label': `Amount for ${i.label}`, style: 'width:8rem;text-align:right' });
          x.addEventListener('change', () => { i.amount = Number(x.value) || 0; redraw(); });
          amountCell = h('td', { class: 'num' }, x);
        }
        // where a calculated row comes from, so it is fixed at the source (v2026.11.04)
        const k = String(i.key || '');
        const src = !i.auto ? null : k === 'BASIC' ? 'from salary history' : k.startsWith('OT:') ? 'from overtime entries (above)' : k === 'UPL' ? 'from leave records (above)' : k === 'UPH' ? 'from unpaid hours in the leave records (above)' : k.startsWith('MATERNITY') || k.startsWith('MTL_UNPAID') ? 'from the maternity leave record'
          : k.startsWith('ALLOW:') ? 'from a recurring item (below)' : k.startsWith('LOAN:') ? 'from company loans' : k.startsWith('CLAIM:') ? 'from approved claims' : k.startsWith('BUYBACK:') ? 'from the year-end close'
          : k.startsWith('SETTLE:') ? 'from the final settlement' : null;
        const leaveOut = !ro && L.mode !== 'fixed' && i.auto && k.startsWith('ALLOW:');
        return h('tr', { class: i.left_out ? 'left-out' : '' }, h('td', {}, i.label,
            i.auto ? null : h('span', { class: 'tag', style: 'margin-left:.4rem', title: L.mode === 'fixed' || ro ? '' : 'Kept in this draft only: click Apply, then Save draft' }, L.mode === 'fixed' ? 'recorded' : ro ? 'added' : 'added – not saved until Save draft'),
            src ? h('div', { class: 'small muted' }, src) : null, i.left_out ? h('div', { class: 'small strong' }, `Left out this month: ${i.left_out}`) : null),
          h('td', { class: 'small muted' }, i.note || ''), amountCell,
          h('td', {}, !ro && L.mode !== 'fixed' && !i.auto ? h('button', { class: 'btn ghost sm', type: 'button', onclick: () => { L.items.splice(idx, 1); draw(); } }, 'Remove')
            : leaveOut && !i.left_out ? h('button', { class: 'btn ghost sm', type: 'button', onclick: () => {
              const f = field('Reason (kept with the line)', { type: 'text', required: true });
              openModal({ title: `Leave out ${i.label} for ${monthLabel(D.period)}`, body: h('div', {}, h('p', { class: 'small', style: 'margin-bottom:.6rem' }, 'Pays 0 for this month only. The recurring item stays for other months; to stop it for good, end it below.'), f),
                actions: [{ label: 'Leave out', primary: true, onClick: (cl) => { const why = f.getValue(); if (!why) { toast('Give a reason.', 'error'); return false; } i.override = 0; i.left_out = why; cl(); draw(); return true; } }] });
            } }, 'Leave out this month')
            : leaveOut && i.left_out ? h('button', { class: 'btn ghost sm', type: 'button', onclick: () => { i.override = null; delete i.left_out; draw(); } }, 'Pay it again') : null));
      };
      const section = (title, list, sign) => list.length ? [h('tr', { class: 'sub-row' }, h('th', { colspan: 4 }, title)), ...list.map(itemRow),
        h('tr', {}, h('td', { colspan: 2, class: 'muted' }, `Total ${title.toLowerCase()}`), h('td', { class: 'num strong' }, `${sign}${money(list.reduce((s, i) => s + itemAmount(i), 0))}`), h('td', {}))] : [];

      // add item: this month only, or recurring (saved on the employee, optional end date) — PRI-003
      let addRow = null, recurBox = null;
      if (!ro && L.mode !== 'fixed') {
        const canRecur = (t) => t && t.code !== 'UNPAID_LEAVE' && (t.kind === 'earning' ? t.category !== 'basic' && t.category !== 'overtime' : t.category === 'personal');
        const typeSel = h('select', { 'aria-label': 'Payment type' }, D.typeList.filter((t) => t.is_active && t.code !== 'BASIC').map((t) => h('option', { value: t.code, selected: t.code === lastType }, `${t.name}${t.kind === 'deduction' ? ' (deduction)' : ''}`)));
        const amt = h('input', { type: 'number', step: '0.01', placeholder: 'Amount', 'aria-label': 'Amount', style: 'width:8rem' });
        const note = h('input', { type: 'text', placeholder: 'Note (optional)', 'aria-label': 'Note' });
        const mode = h('select', { 'aria-label': 'How often' }, h('option', { value: 'once' }, 'This month only'), h('option', { value: 'recur' }, 'Recurring (every month)'));
        const endsChk = h('input', { type: 'checkbox', 'aria-label': 'Ends on a date' });
        const endsOn = h('input', { type: 'date', 'aria-label': 'Ends on', value: lastDayOfMonth(D.period), min: D.period, disabled: true });
        const endsWrap = h('label', { class: 'check-row small', hidden: true }, endsChk, 'Ends on', endsOn);
        endsChk.addEventListener('change', () => { endsOn.disabled = !endsChk.checked; });
        const syncMode = () => { const t = D.types.get(typeSel.value); if (!canRecur(t) && mode.value === 'recur') mode.value = 'once'; mode.options[1].disabled = !canRecur(t) || !L.assignment_id; endsWrap.hidden = mode.value !== 'recur'; };
        mode.addEventListener('change', syncMode); typeSel.addEventListener('change', () => { lastType = typeSel.value; syncMode(); }); syncMode();
        const add = h('button', { class: 'btn sm', type: 'button' }, 'Add');
        add.addEventListener('click', async () => {
          const v = Number(amt.value); if (!(v > 0)) { toast('Enter an amount above 0.', 'error'); return; }
          const t = D.types.get(typeSel.value);
          if (mode.value === 'once') { L.items.push(itemFromType(t, { auto: false, amount: v, note: note.value.trim() || null })); draw(); return; }
          const end = endsChk.checked ? endsOn.value : null;
          if (endsChk.checked && (!end || end < D.period)) { toast('“Ends on” must be in or after this month.', 'error'); return; }
          add.disabled = true;
          const { error } = await ctx.sb.from('eppd_allowances').insert({ assignment_id: L.assignment_id, payment_type_id: t.id, amount: v, start_date: D.period, end_date: end, note: note.value.trim() || null });
          add.disabled = false;
          if (failed(error)) return;
          toast(`${t.name}: RM${money(v)} a month from ${monthLabel(D.period)}${end ? ` until ${end}` : ''}.`);
          await refreshLine({ people: true });
        });
        const newType = ctx.can(['admin']) ? h('button', { class: 'btn sm ghost', type: 'button', onclick: () => editPayType(ctx, null, D.typeList, (t) => {
          D.typeList.push(t); D.types.set(t.code, t); D.typesById?.set?.(t.id, t); D.ref.paymentTypes.push(t); lastType = t.code; draw();
        }) }, 'New item type') : null;
        addRow = h('div', { class: 'add-item' }, h('b', { class: 'small' }, 'Add item:'), typeSel, amt, mode, endsWrap, note, add, newType);
        // the person's recurring items (allowances, loans…) on this paying company
        const asg = (D.people.find((p) => p.id === L.employee_id)?.employments || []).flatMap((e) => e.assignments).find((a) => a.id === L.assignment_id);
        const rec = (asg?.allowances || []).slice().sort((a, b) => String(b.start_date || '').localeCompare(String(a.start_date || '')));
        const typeById = (id) => D.typeList.find((t) => t.id === id);
        const status = (a) => (a.end_date && a.end_date < D.period ? ['', 'ended'] : a.start_date && a.start_date > lastDayOfMonth(D.period) ? ['info', 'starts later'] : ['ok', 'this month']);
        const endFrom = (a) => {
          const m = field('Last month paid', { type: 'month', value: D.period.slice(0, 7), hint: 'Paid up to and including this month, then it stops.' });
          openModal({ title: `End ${typeById(a.payment_type_id)?.name || 'item'}`, body: h('div', {}, m), actions: [{ label: 'End it', primary: true, onClick: async (close) => {
            const ym2 = m.getValue(); if (!ym2) { toast('Choose the month.', 'error'); return false; }
            const endD = lastDayOfMonth(`${ym2}-01`);
            if (a.start_date && endD < a.start_date) { toast('That is before it starts. Delete it instead.', 'error'); return false; }
            const { error } = await ctx.sb.from('eppd_allowances').update({ end_date: endD }).eq('id', a.id);
            if (failed(error)) return false; toast('Recurring item ended.'); close(); await refreshLine({ people: true }); return true;
          } }] });
        };
        recurBox = asg ? h('details', { class: 'recur-box', open: rec.length > 0 && rec.length <= 6 },
          h('summary', {}, `Recurring items on this company (${rec.length})`),
          rec.length ? h('table', { class: 'data compact' }, h('thead', {}, h('tr', {}, ['Item', 'Per month', 'From', 'Until', '', ''].map((x) => h('th', {}, x)))),
            h('tbody', {}, rec.map((a) => { const [cls, txt] = status(a); return h('tr', {},
              h('td', {}, typeById(a.payment_type_id)?.name || '—', a.note ? h('div', { class: 'small muted' }, a.note) : null),
              h('td', { class: 'num' }, money(a.amount)), h('td', { class: 'nowrap' }, a.start_date || '—'), h('td', { class: 'nowrap' }, a.end_date || 'ongoing'),
              h('td', {}, h('span', { class: `tag ${cls}` }, txt)),
              h('td', { class: 'actions nowrap' },
                h('button', { class: 'btn sm', type: 'button', onclick: () => editAllowance(ctx, D.ref, L.assignment_id, a, () => refreshLine({ people: true })) }, 'Edit'),
                !a.end_date || a.end_date >= D.period ? h('button', { class: 'btn sm', type: 'button', onclick: () => endFrom(a) }, 'End from…') : null,
                h('button', { class: 'btn sm ghost', type: 'button', onclick: () => deleteRow(ctx, 'eppd_allowances', a.id, typeById(a.payment_type_id)?.name || 'item', () => refreshLine({ people: true })) }, 'Delete'))); })))
            : h('p', { class: 'small muted' }, 'None. Choose “Recurring” above to add one (e.g. an allowance for a fixed period).'),
          h('p', { class: 'small muted' }, 'Ending or deleting a recurring item never changes finalised months; their payslips keep what was paid.')) : null;
      }

      // statutory
      const cellFor = (key, label) => {
        if (!key) return h('td', { class: 'num muted' }, '—');
        const ov = L.overrides?.[key]; const val = statVal(L, key);
        if (ro || L.mode === 'fixed') return h('td', { class: 'num' }, money(val));
        const x = h('input', { type: 'number', step: '0.01', value: ov ?? '', placeholder: money(val), 'aria-label': label, style: 'width:6.2rem;text-align:right' });
        x.addEventListener('change', () => { L.overrides = { ...(L.overrides || {}) }; if (x.value === '') delete L.overrides[key]; else L.overrides[key] = Number(x.value); redraw(); });
        return h('td', { class: 'num' }, x, ov !== undefined && ov !== null ? h('div', { class: 'small muted' }, 'typed') : null);
      };
      const offNote = (k) => (inp.flags && (inp.flags[`${k}_ee`] === false || inp.flags[`${k}_er`] === false)
        ? h('div', { class: 'small muted' }, `switched off: ${[inp.flags[`${k}_ee`] === false ? 'employee' : null, inp.flags[`${k}_er`] === false ? 'employer' : null].filter(Boolean).join(' & ')}`) : null);
      const statRows = [
        h('tr', {}, h('td', {}, 'EPF', offNote('epf')), h('td', { class: 'num' }, money(L.epf_wage)), cellFor('epf_ee', 'EPF employee'), cellFor('epf_er', 'EPF employer')),
        h('tr', {}, h('td', {}, 'SOCSO invalidity', offNote('socso'), inp.flags?.socso_nei_opt_out ? h('div', { class: 'small muted' }, 'NEI opt-out') : null),
          h('td', { class: 'num' }, money(L.socso_wage)), cellFor('socso_ee_inv', 'SOCSO invalidity, employee'), cellFor('socso_er', 'SOCSO employer')),
        h('tr', {}, h('td', { title: 'Non-employment injury' }, 'SOCSO NEI', h('div', { class: 'small muted' }, 'non-employment injury')), h('td', {}), cellFor('socso_ee_nei', 'SOCSO NEI, employee'), cellFor(null)),
        h('tr', {}, h('td', {}, 'EIS', offNote('eis')), h('td', { class: 'num' }, money(L.eis_wage)), cellFor('eis_ee', 'EIS employee'), cellFor('eis_er', 'EIS employer')),
      ];
      const autoPcb = !!L.inputs?.pcb?.auto && L.mode !== 'fixed';
      const typedPcb = L.overrides?.pcb !== undefined && L.overrides?.pcb !== null && L.overrides?.pcb !== '';
      const pcbIn = h('input', { type: 'number', step: '0.01', value: autoPcb ? (typedPcb ? L.overrides.pcb : '') : (L.pcb || ''), placeholder: autoPcb ? money(L.pcb) : '0.00',
        'aria-label': 'PCB', style: 'width:8rem;text-align:right', disabled: ro || L.mode === 'fixed' });
      pcbIn.addEventListener('change', () => {
        if (autoPcb) { L.overrides = { ...(L.overrides || {}) }; if (pcbIn.value === '') delete L.overrides.pcb; else L.overrides.pcb = Number(pcbIn.value) || 0; }
        else L.pcb = Number(pcbIn.value) || 0;
        redraw();
      });
      const pcbRes = L.inputs?.pcb?.result;
      const pcbLabel = autoPcb ? h('div', {}, h('label', {}, typedPcb ? 'PCB (typed for this month)' : 'PCB (automatic)'),
        typedPcb && !ro ? h('div', {}, h('button', { class: 'linkish small', type: 'button', onclick: () => { delete L.overrides.pcb; redraw(); } }, 'Use automatic PCB')) : null)
        : h('label', {}, 'PCB (from the LHDN calculator)');
      const pcbWorking = autoPcb && pcbRes && !typedPcb ? h('details', { class: 'pcb-calc' }, h('summary', { class: 'linkish' }, 'How PCB was worked out'),
        h('ul', { style: 'margin:.4rem 0 0 1rem' }, pcbRes.detail.map((t) => h('li', {}, t)))) : null;
      const excl = switchToggle(L.excluded, (v) => { L.excluded = v; }, { label: 'Leave out of this month', disabled: ro });
      const noteIn = h('textarea', { 'aria-label': 'Note', rows: 2, disabled: ro, placeholder: 'Note for this month (optional)' }); noteIn.value = L.note || '';
      noteIn.addEventListener('change', () => { L.note = noteIn.value.trim() || null; });

      const kv = [['Pay basis', inp.basis === 'hourly' ? `Hourly · RM${money(inp.salary)} an hour` : inp.basis === 'monthly' ? `Monthly · RM${money(inp.salary)}` : '—'],
        ['Days employed', inp.window ? `${inp.window.days} of ${inp.window.cal_days}` : (inp.workbook_row ? `Workbook row ${inp.workbook_row}` : '—')],
        ['Daily / hourly rate', inp.orp ? `RM${money(inp.orp)} / RM${money(inp.hrp)} (${inp.hours_capped ? `÷ ${inp.normal_hours} h, EA cap; works ${inp.normal_own} h` : `${inp.normal_hours} h day`})` : '—'],
        ['Age for statutory rates', inp.age ?? '—'], ['Statutory class', inp.stat_class || '—'], ['Company', companyName(L.company_id)]];
      clear(box).append(
        h('div', { class: 'kv', style: 'display:grid;grid-template-columns:repeat(auto-fit,minmax(11rem,1fr));gap:.6rem 1.2rem;margin-bottom:1rem' },
          kv.map(([k, v]) => h('div', {}, h('div', { class: 'small muted' }, k), h('div', { class: 'strong' }, String(v))))),
        (L.warnings || []).length ? h('ul', { class: 'setup-warning', style: 'margin-bottom:1rem;padding-left:1.8rem' }, L.warnings.map((w) => h('li', {}, w.text))) : null,
        h('div', { class: 'table-wrap' }, h('table', { class: 'data' },
          h('thead', {}, h('tr', {}, h('th', {}, 'Item'), h('th', {}, 'Details'), h('th', { class: 'num' }, 'Amount (RM)'), h('th', {}))),
          h('tbody', {}, ...section('Earnings', g.earnings, ''), ...section('Deductions before statutory', g.deductions, '−'), ...section('Personal deductions', g.personal, '−'), ...section('Claims paid with the salary', g.claims || [], '+')))),
        addRow, recurBox,
        h('div', { class: 'grid-2 line-split', style: 'margin-top:1rem;gap:1.2rem;align-items:start' },
          h('div', { style: 'min-width:0' }, h('h3', { style: 'margin-bottom:.4rem' }, 'Statutory'),
            h('div', { class: 'table-wrap' }, h('table', { class: 'data' }, h('thead', {}, h('tr', {}, h('th', {}, ''), h('th', { class: 'num' }, 'Wage'), h('th', { class: 'num' }, 'Employee'), h('th', { class: 'num' }, 'Employer'))), h('tbody', {}, statRows))),
            !ro && L.mode !== 'fixed' ? h('p', { class: 'small muted', style: 'margin-top:.4rem' }, 'Leave a box empty to use the table amount. Type an amount only for a special case (e.g. a voluntary higher EPF rate). The employee pays SOCSO invalidity + NEI; typing one part leaves the other at the table amount.') : null),
          h('div', { style: 'min-width:0' }, h('h3', { style: 'margin-bottom:.4rem' }, 'Pay'),
            h('table', { class: 'data' }, h('tbody', {},
              h('tr', {}, h('td', {}, 'Gross pay'), h('td', { class: 'num' }, money(L.gross))),
              ...[['EPF (employee)', 'epf_ee'], ['SOCSO – Invalidity (employee)', 'socso_ee_inv'], ['SOCSO – NEI (employee)', 'socso_ee_nei'], ['EIS (employee)', 'eis_ee']]
                .map(([t, k]) => h('tr', {}, h('td', {}, t), h('td', { class: 'num' }, statVal(L, k) ? `−${money(statVal(L, k))}` : money(0)))),
              h('tr', {}, h('td', {}, pcbLabel), h('td', { class: 'num' }, pcbIn)),
              h('tr', {}, h('td', { class: 'strong' }, 'Net pay'), h('td', { class: 'num strong' }, money(L.net))),
              L.personal_deductions ? h('tr', {}, h('td', {}, 'Personal deductions'), h('td', { class: 'num' }, `−${money(L.personal_deductions)}`)) : null,
              L.reimbursements ? h('tr', {}, h('td', {}, 'Claims reimbursed'), h('td', { class: 'num' }, `+${money(L.reimbursements)}`)) : null,
              h('tr', {}, h('td', { class: 'strong' }, 'Paid to employee'), h('td', { class: 'num strong' }, money(L.net_paid))))), pcbWorking)),
        h('div', { style: 'margin-top:1rem;display:grid;gap:.6rem' }, h('label', { class: 'check-row' }, excl, 'Leave this line out of the month (not paid, not counted)'), noteIn),
        h('p', { class: 'small', style: 'margin-top:.6rem' }, h('a', { href: `#/employees/${L.employee_id}?tab=pay` }, 'Open employee profile ›')));
    };
    draw();
    // inputs: change overtime, part-time hours or leave without leaving the payroll page; the line recalculates on save
    if (!ro && L.mode !== 'fixed') inputsPanel(L, () => refreshLine()).then((panel) => holder.append(panel));
    openModal({ title: `${L.emp_name} · ${monthLabel(D.period)}`, body: h('div', {}, holder, box), wide: true,
      actions: ro ? [] : [{ label: 'Apply', primary: true, onClick: async (close) => {
        await new Promise((r) => setTimeout(r, 0));
        const i = lines.findIndex((x) => x === orig || (x.employee_id === L.employee_id && (x.company_id || 0) === (L.company_id || 0))); lines[i] = recomputeLine(L, D); dirty = true; edited = true; close(); drawTotals(); drawLines(); drawBar(); return true;
      } }] });
  }

  drawAll();
  if (!locked) refreshChecks();
}
