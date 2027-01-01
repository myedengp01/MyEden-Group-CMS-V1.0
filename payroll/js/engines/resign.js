// MyEden Group CMS · engines/resign.js — resignation: notice period, last days, annual leave on leaving and notice in lieu.
// Pure functions (no DOM, no network), Node-testable. Rules agreed with HR (Oct 2026):
//  · notice = letter date (or another start date HR sets) + N weeks, N from the notice-period policy (4 / 6 / 12 weeks, 4 on probation)
//  · annual leave on leaving is paid at the ordinary rate of pay (Employment Act s.60I: monthly basic ÷ 26), or used up ("offset")
//    on the last working days of the notice — Monday to Saturday, public holidays skipped
//  · notice not served is worth the basic salary of those calendar days: basic ÷ the actual days of each month
import { isoToMs, msToIso, addDays } from './employee.js';
import { computeNotice } from './notice.js';

const DAY = 86400000;
const r2 = (x) => Math.round((Number(x) + Number.EPSILON) * 100) / 100;
const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
export const DAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
export const dayName = (iso) => (iso ? DAYS[new Date(isoToMs(iso)).getUTCDay()] : '');
export const longDate = (iso) => { if (!iso) return ''; const [y, m, d] = String(iso).slice(0, 10).split('-').map(Number); return `${d} ${MONTHS[m - 1]} ${y}`; };
export const daysInMonth = (iso) => { const [y, m] = String(iso).slice(0, 10).split('-').map(Number); return new Date(Date.UTC(y, m, 0)).getUTCDate(); };
export const calDays = (from, to) => (from && to && to >= from ? Math.round((isoToMs(to) - isoToMs(from)) / DAY) + 1 : 0);
const rm = (x) => `RM ${Number(r2(x)).toLocaleString('en-MY', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
const num = (x) => String(r2(x));

/** Working day for the offset and the notice count: Monday–Friday by default (5-day week, CLC 3 Nov 2026), not a public holiday. */
export function isWorkDay(iso, holidays = new Set(), workDays = [1, 2, 3, 4, 5]) {
  return workDays.includes(new Date(isoToMs(iso)).getUTCDay()) && !holidays.has(iso);
}
export function workDaysBetween(from, to, holidays, workDays) {
  let n = 0; if (!from || !to || to < from) return 0;
  for (let t = isoToMs(from); t <= isoToMs(to); t += DAY) if (isWorkDay(msToIso(t), holidays, workDays)) n += 1;
  return n;
}

/** Notice from the policy, counted from noticeStart (default: the letter date). */
export const DEFAULT_NOTICE = { probation_weeks: 4, bands: [{ from_years: 0, to_years: 2, weeks: 4 }, { from_years: 2, to_years: 5, weeks: 6 }, { from_years: 5, to_years: null, weeks: 12 }] };
export function noticeOf({ joinDate, letterDate, noticeStart, confirmationStatus, confirmedDate }, policy = DEFAULT_NOTICE) {
  policy = policy || DEFAULT_NOTICE;
  if (!joinDate || !letterDate) return null;
  const onProbation = confirmationStatus === 'UP' || (!!confirmedDate && confirmedDate > letterDate);
  const n = computeNotice({ joinDate, letterDate, onProbation }, policy);
  if (!n) return null;
  const start = noticeStart || letterDate;
  return { ...n, onProbation, start, end: addDays(start, n.days) };
}

/**
 * Leave used up after the last physical day: the next `days` working days, never past the notice end.
 * Returns { days (used), available, from, to } — a half day counts on the last working day.
 */
export function offsetWindow(lastPhysical, noticeEnd, days, holidays, workDays) {
  const available = workDaysBetween(addDays(lastPhysical, 1), noticeEnd, holidays, workDays);
  const want = Math.max(0, Math.min(Number(days) || 0, available));
  if (!(want > 0)) return { days: 0, available, from: null, to: null };
  let left = want; let from = null; let to = null;
  for (let t = isoToMs(addDays(lastPhysical, 1)); t <= isoToMs(noticeEnd) && left > 0; t += DAY) {
    const iso = msToIso(t); if (!isWorkDay(iso, holidays, workDays)) continue;
    if (!from) from = iso; to = iso; left = r2(left - 1);
  }
  return { days: want, available, from, to };
}

/** Basic salary of the calendar days from–to: basic ÷ the actual days of each month, month by month. */
export function calendarPay(from, to, monthlyBasic) {
  const parts = []; if (!from || !to || to < from) return { days: 0, amount: 0, parts };
  let cur = from;
  while (cur <= to) {
    const ym = cur.slice(0, 7); const dim = daysInMonth(cur);
    const monthEnd = `${ym}-${String(dim).padStart(2, '0')}`; const end = monthEnd < to ? monthEnd : to;
    const d = calDays(cur, end); const rate = Number(monthlyBasic) / dim;
    parts.push({ month: ym, days: d, of: dim, rate: r2(rate), amount: r2(d * rate) });
    cur = addDays(end, 1);
  }
  return { days: parts.reduce((s, p) => s + p.days, 0), amount: r2(parts.reduce((s, p) => s + p.amount, 0)), parts };
}

/**
 * The whole calculation.
 * input: { joinDate, letterDate, noticeStart?, noticeEnd? (agreed), confirmationStatus, confirmedDate, lastPhysical?, alUse: 'offset'|'payout'|'none',
 *          payer: 'employee'|'company'|'waived', salary: { amount, pay_basis }, normalHours, holidays:Set, workDays?, divisor?,
 *          alAt(endIso) → { balance, entitled, carried, taken, months, bandDays, asOf } | null }
 */
export function resignCalc(input, policy) {
  const out = { ok: false, errors: [], notes: [] };
  const N = noticeOf(input, policy);
  if (!N) { out.errors.push(!input.joinDate ? 'No date joined on record.' : 'Enter the resignation letter date.'); return out; }
  if (input.letterDate < input.joinDate) out.errors.push('The letter date is before the date joined.');
  const H = input.holidays || new Set(); const WD = input.workDays || [1, 2, 3, 4, 5];
  // v2026.11.17: a longer notice stated in the employee's letter — the Company's decision (accepted → that date is the notice end)
  // v2026.11.18: the Company's decision on the last day (CLC 18 Nov 2026) — 'contract' (serve the notice in the contract / Employee Handbook),
  // 'requested' (the employee's requested last day) or 'other' (another date agreed with her). An agreed date LATER than the policy end
  // becomes the notice end (longer notice); an EARLIER one is an early release: the notice stays the contractual one, employment ends on
  // the agreed date and the days in between are "notice not served" (waived by default, or paid in lieu). Without a decision (older
  // records, the AL calculator), an agreed notice end earlier than the policy end is read the same way.
  const reqLast = input.requestedLast || null; const decision = input.extensionDecision || null; const choice = input.decision || null;
  let noticeEnd = N.end; let release = null;
  if (choice) {
    const agreed = choice === 'requested' ? (input.agreedLast || reqLast) : choice === 'other' ? input.agreedLast : null;
    if (choice === 'requested' && !reqLast) out.errors.push('Enter the last day the employee asked for, or choose another decision.');
    else if (choice === 'other' && !agreed) out.errors.push('Enter the last day agreed with the employee.');
    if (agreed && agreed < input.letterDate) out.errors.push('The agreed last day is before the letter date.');
    else if (agreed && agreed > N.end) noticeEnd = agreed;
    else if (agreed && agreed < N.end) release = agreed;
  } else {
    noticeEnd = input.noticeEnd || (decision === 'accepted' && reqLast && reqLast > N.end ? reqLast : N.end);
    if (input.noticeEnd && input.noticeEnd < N.end) { release = input.noticeEnd; noticeEnd = N.end; }
    if (reqLast && reqLast > N.end && !decision && !input.noticeEnd) out.errors.push('The employee asked for a later last day than the notice allows. Choose whether the Company accepts the longer notice she stated.');
  }
  // the last day employment can run to: the agreed early date, else the notice end
  const cap = release || noticeEnd;
  const alUse0 = input.alUse || 'payout';
  // v2026.11.17: notice running into the next leave year (e.g. a longer notice accepted, 11 Nov 2026 → 3 Feb 2027). The current year's
  // balance is not carried forward: it is cleared by 31 Dec or paid in the January payroll (CLC 17 Nov 2026). The final-salary leave
  // figures then cover the next year only (pro-rated to the end, without any carry-forward).
  const yS = String(N.start).slice(0, 4);
  const split = !!input.alAt && String(cap).slice(0, 4) > yS;
  const alRaw = input.alAt;
  const alAtX = !split ? alRaw : (d) => { const a = alRaw(d); if (!a || String(d).slice(0, 4) === yS) return a; return { ...a, balance: r2(a.balance - (a.carried || 0)), carried: 0 }; };
  if (split) input = { ...input, alAt: alAtX };
  const alPrev = split ? alRaw(`${yS}-12-31`) : null;
  // v2027.01.01: annual leave earned on probation in the year before employment ends (not brought forward by the policy) can be included
  // in the final settlement: HR chooses, default not included (CLC 1 Jan 2027). It then follows the annual leave choice (pay / offset / deduct).
  const probAvail = input.probPrev ? input.probPrev(cap) : null;
  const probBf = probAvail ? r2(Math.max(0, Math.min(Number(input.probInclude) || 0, probAvail.days))) : 0;
  if (probBf > 0) {
    const inner = input.alAt; const yB = String(probAvail.year + 1);
    input = { ...input, alAt: (d) => { const a = inner(d); if (!a || String(d).slice(0, 4) !== yB) return a; return { ...a, balance: r2(a.balance + probBf), carried: r2((a.carried || 0) + probBf), probBf }; } };
  }
  // offset with no earlier last day chosen: the leave fills the last working days of the notice, counted back from its end
  let back = null;
  if (alUse0 === 'offset' && !input.lastPhysical && input.alAt) {
    const A0 = input.alAt(cap); const want = Math.max(0, Math.floor((A0?.balance || 0) * 2) / 2);
    const avail = workDaysBetween(addDays(input.letterDate, 1), cap, input.holidays || new Set(), input.workDays || [1, 2, 3, 4, 5]);
    const take = Math.min(want, Math.max(0, avail - 1));
    if (take > 0) {
      let left = Math.ceil(take); let from = null; const to = (() => { for (let t = isoToMs(cap); ; t -= DAY) { const iso = msToIso(t); if (isWorkDay(iso, input.holidays, input.workDays)) return iso; } })();
      for (let t = isoToMs(cap); left > 0; t -= DAY) { const iso = msToIso(t); if (isWorkDay(iso, input.holidays, input.workDays)) { from = iso; left -= 1; } }
      let lp = addDays(from, -1); while (!isWorkDay(lp, input.holidays, input.workDays)) lp = addDays(lp, -1);
      back = { last: lp, window: { days: take, available: avail - 1, from, to } };
    }
  }
  const last = input.lastPhysical || back?.last || cap;
  if (last > cap) out.errors.push(release ? 'The last physical working day is after the agreed last day.' : 'The last physical working day is after the end of the notice. If the employee asked for a longer notice, enter it under "Notice stated in the letter" and choose to accept it.');
  if (last < input.letterDate) out.errors.push('The last physical working day is before the letter date.');
  const alUse = input.alUse || 'payout'; const payer = input.payer || 'employee';
  const sal = input.salary || null; const basic = Number(sal?.amount) || 0; const hourly = sal?.pay_basis === 'hourly';
  const orp = hourly ? r2(basic * (Number(input.normalHours) || 8)) : basic / (Number(input.divisor) || 26);

  // annual leave: the balance on the day employment ends; with offset, the end moves to the last leave day (worked out again until it settles)
  let end = last; let A = input.alAt ? input.alAt(end) : null; let W = { days: 0, available: workDaysBetween(addDays(last, 1), cap, H, WD), from: null, to: null };
  if (back) { end = cap; A = input.alAt(end); W = back.window; }
  else if (alUse === 'offset' && A) {
    for (let i = 0; i < 5; i += 1) {
      W = offsetWindow(last, cap, Math.max(0, A.balance), H, WD);
      const e2 = W.days > 0 ? W.to : last;
      if (e2 === end) break;
      end = e2; A = input.alAt(end);
    }
    // the whole notice is covered by leave: employment runs to the notice end
    if (W.days > 0 && W.days >= W.available) end = cap;
  }
  if (alUse !== 'offset' && last === cap) end = cap;
  const bal = A ? r2(A.balance) : null;
  const payoutDays = bal === null ? null : alUse === 'offset' ? r2(bal - W.days) : alUse === 'payout' ? bal : Math.min(0, bal);
  // leave taken beyond what was earned is unpaid leave (CLC 5 Nov 2026): basic ÷ the calendar days of the final month, not ÷ 26
  const excessRate = hourly ? orp : basic / daysInMonth(end);
  const alAmount = payoutDays === null ? 0 : r2(payoutDays < 0 ? payoutDays * excessRate : payoutDays * orp);
  if (alUse === 'offset' && bal !== null && bal > W.days && W.available <= W.days) out.notes.push(`Only ${W.available} working day(s) are left in the notice, so ${num(bal - W.days)} day(s) of leave are paid out instead.`);
  if (bal !== null && bal < 0) out.notes.push(`More leave was taken than earned: ${num(-bal)} day(s) are treated as unpaid leave (basic ÷ ${hourly ? 'the daily rate' : `${daysInMonth(end)} calendar days of the final month`}).`);

  // notice not served: the calendar days after employment ends, to the notice end
  const shortFrom = end < noticeEnd ? addDays(end, 1) : null;
  const P = shortFrom ? (hourly ? null : calendarPay(shortFrom, noticeEnd, basic)) : { days: 0, amount: 0, parts: [] };
  const shortCal = shortFrom ? calDays(shortFrom, noticeEnd) : 0;
  const shortWork = shortFrom ? workDaysBetween(shortFrom, noticeEnd, H, WD) : 0;
  const noticeAmount = !shortFrom ? 0 : hourly ? r2(shortWork * orp) : P.amount;
  const noticeSigned = payer === 'employee' ? -noticeAmount : payer === 'company' ? noticeAmount : 0;
  if (shortFrom && payer === 'waived') out.notes.push('Notice not served is waived: nothing is paid or deducted for it (approver recorded).');
  if (release && shortFrom && shortFrom > addDays(release, 1)) out.notes.push(`Employment ends before the agreed last day (${longDate(release)}): the notice not served counts from ${longDate(shortFrom)}.`);
  const net = r2(alAmount + noticeSigned);

  // a rough last-month figure: basic for the calendar days worked in the month employment ends, plus the settlement
  const monthStart = `${end.slice(0, 7)}-01`; const first = input.joinDate > monthStart ? input.joinDate : monthStart;
  const lastMonthBasic = hourly ? null : r2(basic * calDays(first, end) / daysInMonth(end));
  const finalEst = lastMonthBasic === null ? null : r2(lastMonthBasic + net);
  if (!release && !isWorkDay(noticeEnd, H, WD)) out.notes.push(`The notice ends on a ${dayName(noticeEnd)}${H.has(noticeEnd) ? ' (public holiday)' : ''}; it stays the official end date.`);
  if (!isWorkDay(last, H, WD)) out.notes.push(`The last physical working day is a ${dayName(last)}${H.has(last) ? ' (public holiday)' : ''}.`);

  Object.assign(out, {
    ok: !out.errors.length, years: N.years, weeks: N.weeks, basis: N.basis, onProbation: N.onProbation, noticeStart: N.start, noticeEndPolicy: N.end, noticeEnd,
    lastPhysical: last, employmentEnd: end, alUse, payer, orp: r2(orp), excessRate: r2(excessRate), hourly, basic,
    al: A ? { ...A, balance: bal } : null, offset: W, payoutDays, alAmount,
    short: { from: shortFrom, to: shortFrom ? noticeEnd : null, calendar: shortCal, working: shortWork, parts: P ? P.parts : [] }, noticeAmount, noticeSigned, net, lastMonthBasic, finalEst,
    owed: finalEst !== null && finalEst < 0 ? r2(-finalEst) : 0,
    arrangement: alUse === 'offset' && W.days > 0 ? (end < noticeEnd ? 'in_lieu' : 'offset') : (end < noticeEnd ? 'in_lieu' : 'full'),
    release, decision: choice, earlyRelease: !!release,
    split, probAvail, probBf, probYear: probAvail ? probAvail.year : null, yearCurrent: yS, requestedLast: reqLast, requestedNotice: input.requestedNotice || null, extensionDecision: decision, alPrev: alPrev ? { ...alPrev, balance: r2(alPrev.balance) } : null,
  });
  if (probBf > 0) out.notes.push(`${num(probBf)} day(s) of ${probAvail.year} annual leave earned during probation (not brought forward by the policy) are included in the ${probAvail.year + 1} balance and settled with it.`);
  if (split && alPrev && !(probBf > 0 && probAvail.year === Number(yS))) out.notes.push(`The notice runs into ${Number(yS) + 1}: the ${yS} balance (${num(r2(alPrev.balance))} day(s)) is cleared by 31 Dec ${yS} or paid in the January ${Number(yS) + 1} payroll; the final salary covers ${Number(yS) + 1} leave only.`);
  out.fields = letterFields(out, input);
  return out;
}

/** Values for the resignation letter placeholders. */
export function letterFields(c, input) {
  const A = c.al || {};
  return {
    resignation_date: longDate(input.letterDate), notice_period: `${c.weeks} weeks`, notice_weeks: String(c.weeks), notice_start_date: longDate(c.noticeStart),
    last_notice_date: longDate(c.noticeEnd), lastnotice_day: dayName(c.noticeEnd),
    last_working_day: longDate(c.lastPhysical), lastday_day: dayName(c.lastPhysical),
    employment_end_date: longDate(c.employmentEnd), employment_end_day: dayName(c.employmentEnd),
    start_datetime: longDate(input.joinDate),
    months_worked: A.months != null ? String(A.months) : '', leave_entitlement: A.bandDays != null ? String(A.bandDays) : '',
    // v2026.11.18: entitlement and pro-rating period by period — a service band that changes during the year (e.g. 8 → 12 days on the
    // 2-year anniversary) is shown as two parts, each rounded as the leave balance counts it
    al_entitlement_text: alEntitlementText(A), al_prorated: alProratedText(A),
    calculated_leaves: A.entitled != null ? num((A.entitled || 0) + (A.carried || 0)) : '', al_taken: A.taken != null ? num(A.taken) : '',
    al_asofdate: longDate(A.asOf), al_balance: c.al ? num(c.al.balance) : '',
    al_offset_period: c.offset?.days > 0 ? (c.offset.from === c.offset.to ? longDate(c.offset.from) : `${longDate(c.offset.from)} to ${longDate(c.offset.to)}`) : 'Not applicable',
    al_offset_days: c.offset?.days > 0 ? num(c.offset.days) : '0',
    al_payout_days: c.payoutDays != null ? num(c.payoutDays) : '', al_payout_amount: c.alAmount < 0 ? `−${rm(-c.alAmount)} (${num(-c.payoutDays)} day(s) taken in excess, treated as unpaid leave: ${c.hourly ? 'daily rate' : `basic ÷ ${daysInMonth(c.employmentEnd)} days`})` : rm(c.alAmount), daily_rate: rm(c.orp),
    short_notice_days: String(c.short.calendar || 0), notice_in_lieu_amount: rm(c.noticeAmount),
    net_settlement: `${c.net < 0 ? '−' : ''}${rm(Math.abs(c.net))}`,
    notice_in_lieu_terms: noticeTerms(c),
    // v2026.11.17: longer notice proposed by the employee (accepted / declined) and leave across two years
    contract_last_date: longDate(c.noticeEndPolicy), contract_last_day: dayName(c.noticeEndPolicy),
    ...(c.requestedLast && c.requestedLast > c.noticeEndPolicy
      ? { requested_last_date: longDate(c.requestedLast), requested_last_day: dayName(c.requestedLast),
          requested_notice_period: c.requestedNotice || periodText(c.noticeStart, c.requestedLast), ...(c.extensionDecision ? { notice_extension: c.extensionDecision } : {}) }
      : c.noticeEnd !== c.noticeEndPolicy ? { requested_last_date: longDate(c.noticeEnd), requested_last_day: dayName(c.noticeEnd),
      requested_notice_period: periodText(c.noticeStart, c.noticeEnd), ...(c.noticeEnd > c.noticeEndPolicy ? { notice_extension: 'accepted' } : {}) } : {}),
    // v2027.01.01: probation leave brought forward — the earlier year's balance is then part of the final-year figures (one table)
    al_split: c.split && !(c.probBf > 0 && c.probYear === Number(c.yearCurrent)) ? 'yes' : 'no',
    al_probation_bf: c.probBf > 0 ? 'yes' : 'no', al_bf_year: c.probBf > 0 ? String(c.probYear) : '', al_bf_days: c.probBf > 0 ? num(c.probBf) : '',
    al_bf_text: c.probBf > 0 ? `The total accrued annual leave includes ${num(c.probBf)} day${c.probBf === 1 ? '' : 's'} of annual leave earned in ${c.probYear} during your probation, which is not brought forward under the Company's leave policy and is included in this calculation.` : '',
    ...(c.split ? { al_year_current: c.yearCurrent, al_year_next: String(Number(c.yearCurrent) + 1), al_balance_current: c.alPrev ? num(c.alPrev.balance) : '',
      al_current_payout_month: `January ${Number(c.yearCurrent) + 1}`, al_next_period: `1 January ${Number(c.yearCurrent) + 1} to ${longDate(c.employmentEnd)}` } : {}),
  };
}
/** "12 weeks" when the notice is whole weeks (start + 7 × n), else "N days". */
export function periodText(start, end) {
  const d = Math.round((isoToMs(end) - isoToMs(start)) / DAY);
  return d > 0 && d % 7 === 0 ? `${d / 7} weeks` : `${d} days`;
}
/** The sentence on the notice not served, for the letter. */
export function noticeTerms(c) {
  const d = c.short.calendar || 0;
  if (!d) return 'You will serve your notice period in full. No payment in lieu of notice is due from either party.';
  if (c.release) {
    // v2026.11.18: early release agreed by the Company (the employee's requested last day, or another agreed date)
    const ask = c.decision === 'requested' || (!c.decision && c.requestedLast === c.release)
      ? `In your letter, you requested that your last working day be ${longDate(c.release)} (${dayName(c.release)}). The Company has agreed to your request and releases you from the remaining notice period`
      : `The Company has agreed with you that your last working day shall be ${longDate(c.release)} (${dayName(c.release)}), and releases you from the remaining notice period`;
    const span = `of ${d} calendar day${d === 1 ? '' : 's'} (${longDate(c.short.from)} to ${longDate(c.short.to)})`;
    const basis = c.hourly ? `your ordinary rate of pay for the ${c.short.working} working day(s) not served` : `your basic salary for those ${d} calendar day(s) (monthly basic salary ÷ the number of days in the month)`;
    if (c.payer === 'waived') return `${ask} ${span}. The notice not served is waived by the Company. No payment in lieu of notice is due from either party, and nothing will be deducted from your final salary for it.`;
    if (c.payer === 'company') return `${ask} ${span}. The Company will pay you, in lieu of the notice not served, ${basis}, amounting to ${rm(c.noticeAmount)}, in your final salary (Section 13(1), Employment Act 1955).`;
    return `${ask} ${span}, on the terms that the notice not served is settled by an indemnity equal to ${basis}, amounting to ${rm(c.noticeAmount)}, in accordance with Section 13(1) of the Employment Act 1955. This amount will be deducted from your final salary.`;
  }
  const basis = c.hourly ? `your ordinary rate of pay for the ${c.short.working} working day(s) not served` : `your basic salary for the ${d} calendar day(s) not served (monthly basic salary ÷ the number of days in the month)`;
  if (c.payer === 'company') return `As the Company has asked you to leave before the end of your notice period, the Company will pay you, in lieu of the notice not served, ${basis}, amounting to ${rm(c.noticeAmount)}, in your final salary (Section 13(1), Employment Act 1955).`;
  if (c.payer === 'waived') return `The Company waives the ${d} calendar day(s) of notice not served. No payment in lieu of notice is due from either party.`;
  return `As you will leave before the end of your notice period, the notice not served is settled by an indemnity equal to ${basis}, amounting to ${rm(c.noticeAmount)}, in accordance with Section 13(1) of the Employment Act 1955. This amount will be deducted from your final salary.`;
}
/** What is kept with the resignation record (and used for the final settlement). */
export function calcSnapshot(c) {
  return { weeks: c.weeks, basis: c.basis, on_probation: c.onProbation, notice_end_policy: c.noticeEndPolicy, orp: c.orp, hourly: c.hourly, basic: c.basic,
    al_balance: c.al ? c.al.balance : null, al_asof: c.al?.asOf || null, al_entitled: c.al ? c.al.entitled : null, al_taken: c.al ? c.al.taken : null,
    offset_days: c.offset?.days || 0, offset_from: c.offset?.from || null, offset_to: c.offset?.to || null, payout_days: c.payoutDays, al_amount: c.alAmount,
    short_days: c.short.calendar || 0, short_working: c.short.working || 0, short_from: c.short.from, notice_amount: c.noticeAmount, net: c.net,
    last_month_basic: c.lastMonthBasic, final_estimate: c.finalEst, owed: c.owed, arrangement: c.arrangement,
    prob_bf_days: c.probBf || 0, prob_bf_year: c.probBf > 0 ? c.probYear : null, al_carried: c.al ? c.al.carried || 0 : null };
}

/** "12 days per annum", or one line per service band when the band changes during the final year. */
export function alEntitlementText(A) {
  const P = (A?.periods || []).filter((p) => p.months > 0 || (A.periods || []).length === 1);
  if (!P.length) return A?.bandDays != null ? `${A.bandDays} days per annum` : '';
  const days = [...new Set(P.map((p) => p.days))];
  if (days.length === 1) return `${days[0]} days per annum`;
  return P.map((p) => `${p.days} days per annum (${longDate(p.start)} to ${longDate(p.end)})`).join('; ');
}
/** "11/12 × 12 days", or "4/12 × 8 days = 3 days + 7/12 × 12 days = 7 days" when the band changes during the final year. */
export function alProratedText(A) {
  const P = (A?.periods || []).filter((p) => p.months > 0 || (A.periods || []).length === 1);
  if (!P.length) return A?.months != null && A?.bandDays != null ? `${A.months}/12 × ${A.bandDays} days` : '';
  if (P.length === 1) return `${P[0].months}/12 × ${P[0].days} days`;
  return P.map((p) => `${p.months}/12 × ${p.days} days = ${num(p.entitled)} day${Number(p.entitled) === 1 ? '' : 's'}`).join(' + ');
}
