// MyEden Group CMS · resign-data.js — gathers what the resignation calculator needs (leave balances, holidays, salary) for one person,
// then works it out with engines/resign.js. R = the result of the cms_resignation_get RPC.
import { loadLeaveYear, balancesFor, loadHolidaySet } from './leave-data.js';
import { resignCalc, calcSnapshot } from './engines/resign.js';
import { salaryAsOf, todayIso } from './engines/employee.js';
import { ratesOfPay } from './engines/payroll.js';

/** Loads the leave years and holidays once; returns calc(inputs) → the calculation. */
export async function resignContext(sb, R, { letterDate } = {}) {
  const emp = R.employment || {};
  const y0 = Number(String(letterDate || R.record?.letter_date || todayIso()).slice(0, 4));
  const years = [y0, y0 + 1];
  const [Dp, D0, D1, holidays] = await Promise.all([loadLeaveYear(sb, y0 - 1).catch(() => null),
    loadLeaveYear(sb, years[0]).catch(() => null), loadLeaveYear(sb, years[1]).catch(() => null), loadHolidaySet(sb, years).catch(() => new Set())]);
  // probation leave brought forward by a resignation (v2026.01.01) is added by the calculator itself, so it is left out here
  for (const D of [Dp, D0, D1]) if (D) D.adjustments = D.adjustments.filter((a) => a.source !== 'resign_prob_bf');
  const Ds = new Map([[y0 - 1, Dp], [years[0], D0], [years[1], D1]]);
  const today = todayIso();
  const alAt = (end) => {
    const D = Ds.get(Number(end.slice(0, 4))); if (!D) return null;
    const person = D.people.find((p) => p.id === R.eppd_employee_id); if (!person) return null;
    const b = balancesFor({ ...person, employment: { ...(person.employment || {}), ...emp, resigned_date: end } }, D, end);
    const inYear = (b.AL.periods || []).filter((p) => p.end.slice(0, 4) === end.slice(0, 4));
    return { balance: b.AL.balance, entitled: b.AL.entitled, carried: b.AL.carried || 0, taken: b.AL.taken, months: inYear.reduce((s, p) => s + p.months, 0),
      bandDays: inYear.length ? inYear[inYear.length - 1].days : null,
      periods: inYear.map((p) => ({ start: p.start, end: p.end, days: p.days, months: p.months, entitled: p.entitled })), asOf: today < end ? today : end, cls: b.AL.cls, mode: b.AL.mode };
  };
  // leave earned on probation in the year before employment ends, not brought forward (carry-forward is for confirmed staff only):
  // the resignation may include it (CLC 1 Jan 2027). Balance before any forfeit at the year-end close.
  const probPrev = (end) => {
    const prevY = Number(String(end).slice(0, 4)) - 1; const D = Ds.get(prevY); if (!D) return null;
    const person = D.people.find((p) => p.id === R.eppd_employee_id); if (!person) return null;
    const e = { ...(person.employment || {}), ...emp }; const ye = `${prevY}-12-31`;
    if (!e.join_date || e.join_date > ye) return null;
    if (e.confirmation_status === 'C' && (!e.confirmed_date || e.confirmed_date <= ye)) return null;
    const Dn = Ds.get(prevY + 1); const pn = Dn?.people.find((p) => p.id === R.eppd_employee_id);
    if (pn && Dn.adjustments.some((a) => a.employee_id === pn.id && a.leave_type === 'AL' && ['carry_forward', 'opening'].includes(a.kind) && !a.provisional && Number(a.days) > 0)) return null;
    const b = balancesFor({ ...person, employment: { ...e, resigned_date: null } }, D, ye);
    const days = Math.round(((Number(b.AL.balance) || 0) + (Number(b.AL.forfeit) || 0)) * 100) / 100;
    if (!(days > 0)) return null;
    return { year: prevY, days, earned: Math.round(((b.AL.entitled || 0) + (b.AL.carried || 0)) * 100) / 100, taken: b.AL.taken || 0 };
  };
  const pol = R.policies || {};
  const workDays = pol.settlement?.work_days || [1, 2, 3, 4, 5];
  return {
    holidays, years, hasHolidays: holidays.size > 0,
    calc(inp) {
      const end = inp.lastPhysical || inp.letterDate || today;
      const sal = R.salary ? salaryAsOf(R.salary, end) || salaryAsOf(R.salary, today) || R.salary[R.salary.length - 1] || null : null;
      const rates = ratesOfPay(sal, emp, pol.payroll || undefined);
      const c = resignCalc({ joinDate: emp.join_date, confirmationStatus: emp.confirmation_status, confirmedDate: emp.confirmed_date, salary: sal, normalHours: rates.normal,
        holidays, workDays, divisor: pol.payroll?.daily_rate_divisor || 26, alAt, probPrev, ...inp }, pol.notice_period);
      c.salaryKnown = !!(inp.salary || sal); c.snapshot = c.ok ? calcSnapshot(c) : null;
      return c;
    },
  };
}
