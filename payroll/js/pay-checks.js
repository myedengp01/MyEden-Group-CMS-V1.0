// Payroll month · checks before finalising (v2026.12.03, CLC 3 Dec 2026)
// Payroll is usually prepared at the start of the next month, after HR has keyed in the month's leave by hand. These checks look
// for irregularities and list them for HR to fix or confirm; nothing changes pay by itself.
//   settle   final settlement days differ from the leaver's current annual leave balance (leave recorded after it was saved)
//   changes  leave, overtime, salary, allowance, settlement or claim changes made after the draft was last saved
//   upl      unpaid leave taken while annual leave is still available
//   alover   annual leave taken beyond the balance
//   nonwork  leave on a day that is not a working day (public holiday, rest / off day), or outside the employment dates
//   otleave  overtime on a full day of leave
//   salary   salary or recurring allowances different from last month
//   att_post attendance lines for payroll not posted yet, or attendance changed after posting (PRI-012 A3, v2026.12.27)
//   att_open days without a clock-out, or attendance corrections still waiting for approval
//   att_ot   overtime (OTCF) that does not tally with the clock records, and long stays / off-day work with no claim
// "Confirm" keeps a record (who, when, the figures confirmed); if the figures change, the check shows again.
import { loadLeaveYear, loadHolidaySet, balancesFor, LEAVE_LABELS } from './leave-data.js';
import { countLeaveDays } from './engines/leave.js';
import { salaryForMonth, allowancesForMonth, lastDayOfMonth } from './engines/employee.js';
import { prevPeriod, monthLabel } from './engines/payroll.js';

const r2 = (x) => Math.round((Number(x) + Number.EPSILON) * 100) / 100;
const n2 = (x) => { const v = r2(x); return Number.isInteger(v) ? String(v) : v.toFixed(2).replace(/0$/, ''); };
const rm = (x) => `RM${Number(x || 0).toLocaleString('en-MY', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
const dd = (d) => (d ? new Date(`${String(d).slice(0, 10)}T00:00:00Z`).toLocaleDateString('en-MY', { day: 'numeric', month: 'short', timeZone: 'UTC' }) : '');
const when = (t) => (t ? new Date(t).toLocaleString('en-MY', { day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit', timeZone: 'Asia/Kuala_Lumpur' }) : '');
const days = (r) => `${n2(r.days)} day${Number(r.days) === 1 ? '' : 's'}`;
const lt = (t) => LEAVE_LABELS[t] || t;
const range = (r) => (r.date_to && r.date_to !== r.date_from ? `${dd(r.date_from)}–${dd(r.date_to)}` : dd(r.date_from)) + (r.half_day && r.half_day !== 'none' ? ` (${r.half_day.toUpperCase()})` : '');
const FULL_DAY_TYPES = ['AL', 'SL', 'HPL', 'MTL', 'PTL', 'RL', 'CPL', 'UPL', 'CCL'];
const COUNTED = ['AL', 'SL', 'HPL', 'RL', 'CPL', 'UPL'];
export const CHECK_TITLES = {
  settle: 'Final settlement differs from the leave balance', changes: 'Changed since the draft was saved', upl: 'Unpaid leave while annual leave is available',
  alover: 'Annual leave over the balance', nonwork: 'Leave on a non-working day', otleave: 'Overtime on a leave day', salary: 'Salary or allowance changed',
  att_post: 'Attendance not posted to payroll', att_open: 'Attendance days still open', att_ot: 'Overtime vs clock records',
};

/**
 * Work out the checks for an open payroll month.
 * D: loadPayMonth() data (D.leaveYear is reused when present); lines: the month's lines.
 * Returns { items: [{ key, kind, employee_id, name, text, detail[], fingerprint, fix? }], acks: Map(key → ack), errors: [] }.
 */
export async function payrollChecks(sb, D, lines) {
  const period = D.period; const end = lastDayOfMonth(period); const year = Number(period.slice(0, 4));
  const errors = []; const items = [];
  const safe = async (label, fn, dflt = null) => { try { return await fn(); } catch (e) { errors.push(`${label}: ${e.message || e}`); return dflt; } };
  const active = lines.filter((l) => !l.excluded);
  const ids = new Set(active.map((l) => l.employee_id));
  const nameOf = (id) => active.find((l) => l.employee_id === id)?.emp_name || (D.people || []).find((p) => p.id === id)?.full_name || `#${id}`;
  const [L, holidays, ackRes, changes] = await Promise.all([
    D.leaveYear && D.leaveYear.year === year ? D.leaveYear : safe('Leave records', () => loadLeaveYear(sb, year)),
    safe('Public holidays', () => loadHolidaySet(sb, [year]), new Set()),
    safe('Confirmed checks', async () => { const r = await sb.from('eppd_payroll_check_acks').select('*').eq('period', period); if (r.error) throw r.error; return r.data || []; }, []),
    D.run && D.run.status !== 'finalised' && D.run.updated_at
      ? safe('Changes since the draft', async () => { const r = await sb.rpc('eppd_payroll_changes', { p_period: period, p_since: D.run.updated_at }); if (r.error) throw r.error; return r.data || []; }, [])
      : [],
  ]);
  const acks = new Map((ackRes || []).map((a) => [a.check_key, a]));
  const lp = new Map((L?.people || []).map((p) => [p.id, p]));
  const ww = L?.ref?.policies?.working_week || D.policies?.working_week || { rest_days: [0], off_days: [6] };
  const recs = (L?.records || []).filter((r) => ids.has(r.employee_id) && r.status !== 'cancelled' && String(r.date_from) <= end && String(r.date_to || r.date_from) >= period);
  const bal = (id, asOf) => { const p = lp.get(id); if (!p || !L) return null; try { return balancesFor(p, L, asOf, asOf); } catch { return null; } };
  const employmentOf = (id) => { const p = (D.people || []).find((x) => x.id === id); const ems = p?.employments || [];
    return ems.find((e) => (!e.join_date || e.join_date <= end) && (!e.resigned_date || e.resigned_date >= period)) || ems[0] || null; };

  // 1 · final settlement vs the current balance on the last day
  for (const l of active) {
    const st = l.inputs?.settlement; if (!st?.employment_id) continue;
    const s = D.settlements?.get(st.employment_id); if (!s || s.al_mode !== 'custom' || s.al_days === null || s.al_days === undefined || s.al_days === '') continue;
    const now = D.leaverAL?.get(l.employee_id); if (now === null || now === undefined) continue;
    const saved = Number(s.al_days); if (Math.abs(saved - now) < 0.005) continue;
    const rate = saved > 0 ? Number(s.al_amount) / saved : null;
    const em = employmentOf(l.employee_id);
    const since = recs.filter((r) => r.employee_id === l.employee_id && r.leave_type === 'AL' && s.updated_at && r.created_at > s.updated_at);
    items.push({ key: `settle:${st.employment_id}`, kind: 'settle', employee_id: l.employee_id, name: l.emp_name,
      text: `Final settlement pays ${n2(saved)} day(s)${rate !== null ? ` (${rm(s.al_amount)})` : ''}, but the annual leave balance on the last day (${dd(em?.resigned_date)}) is now ${n2(now)} day(s).`,
      detail: [since.length ? `Annual leave recorded after the settlement was saved (${dd(s.updated_at)}): ${since.map((r) => `${range(r)} ${days(r)}, recorded ${dd(r.created_at)}`).join('; ')}.`
        : `The settlement was saved on ${dd(s.updated_at)}; the leave records have changed since.`],
      fingerprint: `${saved}|${now}`,
      fix: rate !== null && now >= 0 ? { label: `Use current balance (${n2(now)} × ${rm(rate)} = ${rm(r2(now * rate))})`, kind: 'settle', employment_id: st.employment_id,
        row: { ...s, al_days: now, al_amount: r2(now * rate),
          note: `${s.note ? `${s.note} · ` : ''}updated to the leave balance on the last day: ${n2(now)} day(s), was ${n2(saved)} (${dd(new Date().toISOString())})` } } : null });
  }

  // 2 · changes since the draft was saved
  const byEmp = new Map();
  for (const c of changes || []) { if (!c.employee_id || !ids.has(Number(c.employee_id))) continue; const k = Number(c.employee_id); if (!byEmp.has(k)) byEmp.set(k, []); byEmp.get(k).push(c); }
  for (const [id, cs] of byEmp) {
    items.push({ key: `changes:${id}`, kind: 'changes', employee_id: id, name: nameOf(id),
      text: `${cs.length} change${cs.length === 1 ? '' : 's'} since the draft was saved (${when(D.run.updated_at)}). Recalculate to include ${cs.length === 1 ? 'it' : 'them'}.`,
      detail: cs.map((c) => `${describeChange(c, D)} · ${c.who} · ${when(c.at)}`), fingerprint: String(cs[cs.length - 1].at) });
  }

  // 3 · unpaid leave while annual leave is available · 4 · annual leave over the balance
  const monthRecs = recs.filter((r) => String(r.date_from) >= period);
  for (const id of ids) {
    const mine = monthRecs.filter((r) => r.employee_id === id); if (!mine.length) continue;
    const b = bal(id, end); if (!b?.AL) continue;
    const upl = mine.filter((r) => r.leave_type === 'UPL');
    const avail = r2(b.AL.balance);
    if (upl.length && avail > 0) {
      const tot = r2(upl.reduce((s, r) => s + Number(r.days), 0));
      items.push({ key: `upl:${id}`, kind: 'upl', employee_id: id, name: nameOf(id),
        text: `Unpaid leave ${n2(tot)} day(s) this month, while ${n2(avail)} day(s) of annual leave are still available.`,
        detail: [...upl.map((r) => `Unpaid ${range(r)} ${days(r)}`), 'If the staff should have taken annual leave, change the record to annual leave; otherwise confirm.'],
        fingerprint: `${upl.map((r) => `${r.id}:${r.days}`).join(',')}|${avail}`,
        fix: avail >= Number(upl[0].days) ? { label: `Change ${range(upl[0])} to annual leave`, kind: 'leave_type', leave_id: upl[0].id, to: 'AL' } : null });
    }
    const al = mine.filter((r) => r.leave_type === 'AL');
    if (al.length && avail < -0.005) {
      items.push({ key: `alover:${id}`, kind: 'alover', employee_id: id, name: nameOf(id),
        text: `Annual leave is ${n2(-avail)} day(s) over the balance at the end of the month.`,
        detail: [...al.map((r) => `Annual ${range(r)} ${days(r)}`), 'Change the excess to unpaid leave, or confirm (e.g. advance leave agreed).'],
        fingerprint: `${al.map((r) => `${r.id}:${r.days}`).join(',')}|${avail}` });
    }
  }

  // 5 · leave on a non-working day, or outside the employment dates
  for (const r of recs) {
    if (!COUNTED.includes(r.leave_type) || r.details?.closure_id || r.source === 'import') continue;
    const em = employmentOf(r.employee_id); const why = [];
    if (em?.resigned_date && String(r.date_to || r.date_from) > em.resigned_date) why.push(`after the last working day (${dd(em.resigned_date)})`);
    if (em?.join_date && String(r.date_from) < em.join_date) why.push(`before the join date (${dd(em.join_date)})`);
    let n = null; try { n = countLeaveDays(r.date_from, r.date_to || r.date_from, { holidays, restDays: ww.rest_days, offDays: ww.off_days, halfDay: r.half_day }); } catch { n = null; }
    if (n === 0 && Number(r.days) > 0) why.push('only on public holidays / rest or off days');
    if (!why.length) continue;
    items.push({ key: `nonwork:${r.id}`, kind: 'nonwork', employee_id: r.employee_id, name: nameOf(r.employee_id),
      text: `${lt(r.leave_type)} leave ${range(r)} (${days(r)}) is ${why.join(' and ')}.`, detail: ['Correct or delete the leave record, or confirm it.'],
      fingerprint: `${r.date_from}|${r.date_to}|${r.days}|${r.leave_type}` });
  }

  // 6 · overtime on a full day of leave
  const time = (D.time || []).filter((e) => ids.has(e.employee_id) && e.category !== 'PT_HOURS' && Number(e.hours) > 0 && String(e.work_date) >= period && String(e.work_date) <= end);
  const seen = new Set();
  for (const e of time) {
    const r = recs.find((x) => x.employee_id === e.employee_id && FULL_DAY_TYPES.includes(x.leave_type) && (!x.half_day || x.half_day === 'none')
      && String(x.date_from) <= e.work_date && String(x.date_to || x.date_from) >= e.work_date);
    if (!r) continue;
    const key = `otleave:${e.employee_id}:${e.work_date}`; if (seen.has(key)) continue; seen.add(key);
    const hrs = r2(time.filter((t) => t.employee_id === e.employee_id && t.work_date === e.work_date).reduce((s, t) => s + Number(t.hours), 0));
    items.push({ key, kind: 'otleave', employee_id: e.employee_id, name: nameOf(e.employee_id),
      text: `Overtime ${n2(hrs)} h on ${dd(e.work_date)}, a day of ${lt(r.leave_type).toLowerCase()} leave (${range(r)}).`,
      detail: ['Check the overtime claim and the leave record; remove one, or confirm (e.g. called in while on leave).'], fingerprint: `${hrs}|${r.id}` });
  }

  // 7 · salary or recurring allowances different from last month
  const prev = prevPeriod(period); const typeName = (id) => D.typesById?.get?.(id)?.name || D.typesById?.get?.(Number(id))?.name || 'Allowance';
  for (const l of active) {
    const p = (D.people || []).find((x) => x.id === l.employee_id);
    const a = (p?.employments || []).flatMap((em) => em.assignments || []).find((x) => x.id === l.assignment_id); if (!a) continue;
    const cur = salaryForMonth(a.salary_history || [], period); const was = salaryForMonth(a.salary_history || [], prev);
    const out = [];
    if (cur && was && (Number(cur.amount) !== Number(was.amount) || (cur.pay_basis || 'monthly') !== (was.pay_basis || 'monthly'))) {
      out.push(`Salary ${rm(was.amount)}${was.pay_basis && was.pay_basis !== 'monthly' ? ` ${was.pay_basis}` : ''} → ${rm(cur.amount)}${cur.pay_basis && cur.pay_basis !== 'monthly' ? ` ${cur.pay_basis}` : ''} from ${dd(cur.effective_from)}${cur.reason ? ` (${cur.reason})` : ''}`);
    }
    if (was) {
      const A = allowancesForMonth(a.allowances || [], period); const B = allowancesForMonth(a.allowances || [], prev);
      const key = (x) => String(x.payment_type_id);
      const sum = (xs) => { const m = new Map(); for (const x of xs) m.set(key(x), r2((m.get(key(x)) || 0) + Number(x.amount || 0))); return m; };
      const ma = sum(A); const mb = sum(B);
      for (const [k, v] of ma) { if (!mb.has(k)) out.push(`${typeName(k)} ${rm(v)} added`); else if (mb.get(k) !== v) out.push(`${typeName(k)} ${rm(mb.get(k))} → ${rm(v)}`); }
      for (const [k, v] of mb) if (!ma.has(k)) out.push(`${typeName(k)} ${rm(v)} ended`);
    }
    if (!out.length) continue;
    items.push({ key: `salary:${l.assignment_id}`, kind: 'salary', employee_id: l.employee_id, name: l.emp_name,
      text: `Pay set-up differs from ${monthLabel(prev)}.`, detail: [...out, 'Confirm the change is intended.'], fingerprint: out.join('|') });
  }

  // 8 · attendance (PRI-012 A3): worked out in the database from the clock records; only for people in this month's payroll
  const att = await safe('Attendance', async () => { const r = await sb.rpc('cms_att_payroll_checks', { p_period: period }); if (r.error) throw r.error; return r.data; }, null);
  for (const it of att?.items || []) {
    const id = Number(it.employee_id); if (!ids.has(id)) continue;
    items.push({ key: it.key, kind: it.kind, employee_id: id, name: nameOf(id), text: it.text, detail: it.detail || [], fingerprint: String(it.fingerprint ?? '') });
  }

  return { items, acks, errors };
}

/** One audit row in words. */
function describeChange(c, D) {
  const o = c.old_data || {}; const n = c.new_data || {}; const d = c.action === 'DELETE' ? o : n;
  const verb = c.action === 'INSERT' ? 'Added' : c.action === 'DELETE' ? 'Deleted' : 'Changed';
  switch (c.tbl) {
    case 'eppd_leave_records': {
      const was = c.action === 'UPDATE' && (o.leave_type !== n.leave_type || Number(o.days) !== Number(n.days) || o.date_from !== n.date_from)
        ? ` (was ${lt(o.leave_type)} ${range(o)} ${days(o)})` : '';
      return `${verb} leave: ${lt(d.leave_type)} ${range(d)} ${days(d)}${was}`;
    }
    case 'eppd_time_entries': return `${verb} overtime / hours: ${dd(d.work_date)} ${n2(d.hours)} h (${String(d.category || '').replace(/_/g, ' ').toLowerCase()})${c.action === 'UPDATE' && Number(o.hours) !== Number(n.hours) ? `, was ${n2(o.hours)} h` : ''}`;
    case 'eppd_salary_history': return `${verb} salary: ${rm(d.amount)} from ${dd(d.effective_from)}${c.action === 'UPDATE' && Number(o.amount) !== Number(n.amount) ? `, was ${rm(o.amount)}` : ''}`;
    case 'eppd_allowances': return `${verb} allowance: ${D.typesById?.get?.(Number(d.payment_type_id))?.name || 'allowance'} ${rm(d.amount)}${d.end_date ? ` until ${dd(d.end_date)}` : ''}`;
    case 'eppd_settlements': return `${verb} final settlement: ${d.al_mode === 'custom' ? `${n2(d.al_days)} day(s) ${rm(d.al_amount)}` : d.al_mode}`;
    case 'eppd_claims': return `${verb} claim: ${d.form_code || ''} ${d.serial_no || ''} ${rm(d.amount)}`.replace(/\s+/g, ' ');
    default: return `${verb} ${c.tbl}`;
  }
}

/** Confirm (acknowledge) a check. */
export async function ackCheck(sb, period, item, byName) {
  return sb.from('eppd_payroll_check_acks').upsert({ period, check_key: item.key, fingerprint: item.fingerprint, acked_by_name: byName || null, acked_at: new Date().toISOString() },
    { onConflict: 'period,check_key' });
}

/** Open = not confirmed, or confirmed for different figures. */
export const isOpen = (item, acks) => { const a = acks.get(item.key); return !a || a.fingerprint !== item.fingerprint; };

