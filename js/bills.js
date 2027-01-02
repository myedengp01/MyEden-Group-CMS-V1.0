// MyEden Group CMS V1.0 · Finance › Company Bills (v2027.01.01)
// Recurring company bills — rentals, utilities, telco, loans and any category added later: the month board (what is due,
// what is paid), quick and bulk payments with adjustment lines, bills / receipts, follow-up notes, the payment calendar,
// reports with charts (utility comparison, month comparison, year grid, premises, loans, rentals), budgets and forecast,
// Excel and Print / PDF. Set-up: categories, premises, bill items, rates and settings.
// Data lives only in the database (payee bank details behind their own permission). Uses the helpers app.js shares in window.CMSX.
(function () {
  'use strict';
  const X = () => window.CMSX;
  const rpc = (n, a) => X().API.rpc(n, a);
  const esc = (s) => X().esc(s);
  const ic = (n, c) => window.icon(n, c);

  // ---------------------------------------------------------------- set-up cache and small helpers
  let S = null; const IDX = { cat: new Map(), prem: new Map(), item: new Map() };
  async function setup(force) {
    if (!S || force) { S = await rpc('cms_bills_setup'); index(); }
    return S;
  }
  function index() {
    IDX.cat = new Map(S.categories.map((c) => [c.id, c])); IDX.prem = new Map(S.premises.map((p) => [p.id, p])); IDX.item = new Map(S.items.map((i) => [i.id, i]));
  }
  const top = (catId) => { const c = IDX.cat.get(catId); return c && c.parent_id ? IDX.cat.get(c.parent_id) || c : c; };
  const catName = (id) => { const c = IDX.cat.get(id); if (!c) return '—'; const t = top(id); return t && t.id !== c.id ? `${t.name} › ${c.name}` : c.name; };
  const kindOf = (item) => (IDX.cat.get(item.category_id) || {}).kind || 'other';
  const premCode = (id) => (IDX.prem.get(id) || {}).code || '';
  const premLabel = (id) => { const p = IDX.prem.get(id); return p ? `${p.code} · ${p.name}` : '—'; };
  const coName = (c) => (S.companies.find((x) => x.code === c) || {}).name || c || '—';
  const tops = () => S.categories.filter((c) => !c.parent_id).sort((a, b) => a.sort_order - b.sort_order || a.name.localeCompare(b.name));
  const subs = (id) => S.categories.filter((c) => c.parent_id === id).sort((a, b) => a.sort_order - b.sort_order || a.name.localeCompare(b.name));
  const set = (k, d) => { const v = S?.settings?.[k]; return v == null ? d : v; };
  // due day and reminder days: the bill's own, else its sub-category's, else its main category's (reminder: else the setting)
  const catDue = (catId) => { const c = IDX.cat.get(catId); if (!c) return null; return c.due_day ?? (c.parent_id ? IDX.cat.get(c.parent_id)?.due_day : null) ?? null; };
  const catRemind = (catId) => { const c = IDX.cat.get(catId); return c?.remind_days ?? (c?.parent_id ? IDX.cat.get(c.parent_id)?.remind_days : null) ?? Number(set('remind_days', 7)); };
  const catVal = (catId, k) => { const c = IDX.cat.get(catId); if (!c) return null; return c[k] ?? (c.parent_id ? IDX.cat.get(c.parent_id)?.[k] : null) ?? null; };
  const effOffset = (it) => it.pay_offset ?? catVal(it.category_id, 'pay_offset') ?? 0;
  const effCycle = (it) => it.cycle_day ?? catVal(it.category_id, 'cycle_day');
  const PAYIN = [['', 'Category default'], ['0', 'The same month as the bill'], ['1', 'The month after the bill']];
  const effDue = (it) => it.due_day ?? catDue(it.category_id);
  const effRemind = (it) => it.remind_days ?? catRemind(it.category_id);
  const ord = (n) => `${n}${[11, 12, 13].includes(n % 100) ? 'th' : ({ 1: 'st', 2: 'nd', 3: 'rd' }[n % 10] || 'th')}`;
  const dueTxt = (d) => (d == null ? 'No fixed day' : Number(d) >= 31 ? 'End of the month' : `${ord(Number(d))} of the month`);

  const P2 = (n) => String(n).padStart(2, '0');
  const mk = (y, m) => `${y}-${P2(m)}-01`;
  const addM = (p, n) => { let [y, m] = p.split('-').map(Number); m += n; y += Math.floor((m - 1) / 12); m = (((m - 1) % 12) + 12) % 12 + 1; return mk(y, m); };
  const mIdx = (p) => { const [y, m] = p.split('-').map(Number); return y * 12 + m - 1; };
  const ml = (p, long) => new Date(`${p.slice(0, 7)}-01T00:00:00Z`).toLocaleDateString('en-GB', { month: long ? 'long' : 'short', year: 'numeric', timeZone: 'UTC' });
  const mon = (p) => new Date(`${p.slice(0, 7)}-01T00:00:00Z`).toLocaleDateString('en-GB', { month: 'short', timeZone: 'UTC' });
  const thisMonth = () => `${S.today.slice(0, 7)}-01`;
  const yearOf = (p) => Number(p.slice(0, 4));
  const m2 = (n) => (n == null || n === '' || isNaN(n) ? '—' : Number(n).toLocaleString('en-MY', { minimumFractionDigits: 2, maximumFractionDigits: 2 }));
  const m0 = (n) => (n == null || isNaN(n) ? '—' : Number(n).toLocaleString('en-MY', { maximumFractionDigits: 0 }));
  const pct = (n) => (n == null || !isFinite(n) ? '—' : `${n > 0 ? '+' : ''}${Math.round(n)}%`);
  const num = (v) => { const n = Number(String(v ?? '').replace(/[,\s]|RM/gi, '')); return isNaN(n) ? null : n; };
  const daysBetween = (a, b) => Math.round((new Date(`${b}T00:00:00Z`) - new Date(`${a}T00:00:00Z`)) / 86400000);
  const stamp = () => { const d = new Date(); return `${d.getFullYear()}-${P2(d.getMonth() + 1)}-${P2(d.getDate())}_${P2(d.getHours())}${P2(d.getMinutes())}`; };
  const STEP = { monthly: 1, quarterly: 3, half_yearly: 6, yearly: 12 };
  const FREQ = [['monthly', 'Monthly'], ['quarterly', 'Every 3 months'], ['half_yearly', 'Every 6 months'], ['yearly', 'Yearly']];
  const METHODS = [['transfer', 'Bank transfer'], ['auto_debit', 'Auto-debit'], ['online', 'Online / JomPAY'], ['card', 'Card'], ['cheque', 'Cheque'], ['cash', 'Cash'], ['other', 'Other']];
  const KINDS = [['rental', 'Rental'], ['utility', 'Utility'], ['telco', 'Telco'], ['loan', 'Loan'], ['other', 'Other']];
  // categorical palette (validated order); a category keeps its colour wherever it is drawn
  const PALETTE = [['#257de0', 'Blue'], ['#f47230', 'Orange'], ['#00b894', 'Aqua'], ['#f2a600', 'Yellow'], ['#ee7fac', 'Magenta'], ['#008a17', 'Green'], ['#6a4ce2', 'Violet'], ['#ec4647', 'Red'], ['#84b9f3', 'Light blue'], ['#8a94a6', 'Grey']];
  const colorOf = (catId) => (top(catId) || {}).color || '#8a94a6';

  // a bill falls due in a month (frequency, start, end) — same rule as the database
  const dueIn = (it, p) => {
    const s = `${it.start_date.slice(0, 7)}-01`; if (p < s) return false;
    if (it.end_date && p > `${it.end_date.slice(0, 7)}-01`) return false;
    return (mIdx(p) - mIdx(s)) % (STEP[it.frequency] || 1) === 0;
  };
  // expected amount for a month: the rate in force, else (varying bills) the average of the last 3 payments, else the usual amount
  function expectedAt(it, p, rates, pays) {
    const end = addM(p, 1);
    const r = (rates || []).filter((x) => x.i === it.id && x.from < end).sort((a, b) => (a.from < b.from ? 1 : -1))[0];
    if (r) return Number(r.a);
    if (it.amount_varies) {
      const last = (pays || []).filter((y) => y.i === it.id && y.p < p && y.a != null && ['paid', 'part'].includes(y.s)).sort((a, b) => (a.p < b.p ? 1 : -1)).slice(0, 3);
      if (last.length) return Math.round(last.reduce((s, y) => s + Number(y.a), 0) / last.length * 100) / 100;
    }
    return it.expected_amount != null ? Number(it.expected_amount) : null;
  }

  const ST = {
    paid: ['Paid', 'ok'], part: ['Part-paid', 'warn'], skipped: ['No payment', ''], paid_unknown: ['Paid · amount not recorded', 'ok'],
    overdue: ['Overdue', 'bad'], due_soon: ['Due soon', 'warn'], upcoming: ['Upcoming', 'src'], not_recorded: ['Not recorded', ''],
    billed: ['Bill received, not paid', 'src'], to_pay: ['To pay', 'src'], awaiting: ['Awaiting bill', ''], no_bill: ['Bill not in system', 'warn'],
  };
  const stTag = (s) => { const x = ST[s] || [s, '']; return `<span class="tag ${x[1]} xs">${esc(x[0])}</span>`; };

  // ---------------------------------------------------------------- charts (SVG, hover tooltip, legend, table view below each)
  let tipEl = null;
  function tip(html, e) {
    if (!tipEl) { tipEl = document.createElement('div'); tipEl.className = 'bl-tip'; document.body.appendChild(tipEl); }
    if (!html) { tipEl.hidden = true; return; }
    tipEl.innerHTML = html; tipEl.hidden = false;
    const w = tipEl.offsetWidth; const h = tipEl.offsetHeight;
    tipEl.style.left = `${Math.min(window.innerWidth - w - 8, e.clientX + 14)}px`; tipEl.style.top = `${Math.max(8, e.clientY - h - 12)}px`;
  }
  const legend = (series) => (series.length > 1 ? `<div class="bl-legend">${series.map((s) => `<span><i style="background:${esc(s.color)}"></i>${esc(s.name)}</span>`).join('')}</div>` : '');
  const niceMax = (v) => { if (v <= 0) return 1; const p = 10 ** Math.floor(Math.log10(v)); const f = v / p; return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10) * p; };
  const short = (v) => (Math.abs(v) >= 1e6 ? `${(v / 1e6).toFixed(1)}m` : Math.abs(v) >= 1000 ? `${Math.round(v / 100) / 10}k` : Math.abs(v) < 10 && v % 1 ? v.toFixed(2) : String(Math.round(v)));
  // bars: grouped (side by side) or stacked; labels along x; values RM
  function barChart({ labels, series, stacked = false, height = 240, unit = 'RM' }) {
    const W = 760; const H = height; const L = 46; const R = 8; const T = 10; const B = 26;
    const tot = labels.map((_, i) => (stacked ? series.reduce((s, x) => s + (x.values[i] || 0), 0) : Math.max(0, ...series.map((x) => x.values[i] || 0))));
    const max = niceMax(Math.max(0, ...tot)); const pw = W - L - R; const ph = H - T - B; const band = pw / labels.length;
    const y = (v) => T + ph - (v / max) * ph;
    const ticks = [0, 0.25, 0.5, 0.75, 1].map((f) => f * max);
    let g = ticks.map((t) => `<line x1="${L}" x2="${W - R}" y1="${y(t)}" y2="${y(t)}" class="bl-grid"/><text x="${L - 6}" y="${y(t) + 3.5}" class="bl-ax" text-anchor="end">${short(t)}</text>`).join('');
    const n = stacked ? 1 : series.length; const gap = 2; const bw = Math.max(3, Math.min(34, (band * 0.72 - gap * (n - 1)) / n));
    labels.forEach((lab, i) => {
      const x0 = L + band * i + (band - (bw * n + gap * (n - 1))) / 2;
      if (stacked) {
        let acc = 0; const segs = series.map((s) => ({ s, v: s.values[i] || 0 })).filter((z) => z.v > 0);
        segs.forEach((z, k) => {
          const y1 = y(acc + z.v); const y0 = y(acc); const hgt = Math.max(0, y0 - y1 - (k ? gap : 0)); acc += z.v;
          g += k === segs.length - 1 ? roundTop(x0, y1, bw, hgt, z.s.color) : `<rect x="${x0}" y="${y1}" width="${bw}" height="${hgt}" fill="${z.s.color}"/>`;
        });
      } else {
        series.forEach((s, k) => { const v = s.values[i] || 0; if (v > 0) g += roundTop(x0 + k * (bw + gap), y(v), bw, y(0) - y(v), s.color); });
      }
      if (i % Math.ceil(labels.length / 14) === 0) g += `<text x="${L + band * i + band / 2}" y="${H - 8}" class="bl-ax" text-anchor="middle">${esc(lab)}</text>`;
      g += `<rect x="${L + band * i}" y="${T}" width="${band}" height="${ph}" fill="transparent" data-bi="${i}"/>`;
    });
    g += `<line x1="${L}" x2="${W - R}" y1="${y(0)}" y2="${y(0)}" class="bl-base"/>`;
    const id = `bc${Math.random().toString(36).slice(2, 8)}`;
    CHARTS[id] = { labels, series, stacked, unit };
    return `<div class="bl-chart" data-chart="${id}">${legend(series)}<svg viewBox="0 0 ${W} ${H}" role="img" aria-label="Chart">${g}</svg></div>`;
  }
  const roundTop = (x, y0, w, h, c) => { if (h <= 0) return ''; const r = Math.min(4, w / 2, h); return `<path d="M${x},${y0 + h}V${y0 + r}Q${x},${y0} ${x + r},${y0}H${x + w - r}Q${x + w},${y0} ${x + w},${y0 + r}V${y0 + h}Z" fill="${c}"/>`; };
  const CHARTS = {};
  function wireCharts(el) {
    el.querySelectorAll('[data-chart]').forEach((box) => {
      const c = CHARTS[box.dataset.chart]; if (!c) return;
      box.querySelectorAll('[data-bi]').forEach((r) => {
        r.addEventListener('mousemove', (e) => {
          const i = Number(r.dataset.bi); const rows = c.series.map((s) => [s, s.values[i] || 0]);
          const sum = rows.reduce((t, [, v]) => t + v, 0);
          tip(`<b>${esc(c.labels[i])}</b>${rows.map(([s, v]) => `<div><i style="background:${esc(s.color)}"></i>${esc(s.name)}<span>${c.unit === 'RM' ? m2(v) : c.unit === 'cpu' ? Number(v).toFixed(3) : m0(v)}</span></div>`).join('')}${c.stacked && rows.length > 1 ? `<div class="t"><i></i>Total<span>${c.unit === 'RM' ? m2(sum) : m0(sum)}</span></div>` : ''}`, e);
          r.setAttribute('fill', 'rgba(127,127,127,.08)');
        });
        r.addEventListener('mouseleave', () => { tip(null); r.setAttribute('fill', 'transparent'); });
      });
    });
    el.querySelectorAll('[data-tipv]').forEach((c) => {
      c.addEventListener('mousemove', (e) => tip(c.dataset.tipv, e)); c.addEventListener('mouseleave', () => tip(null));
    });
  }
  // sequential blue steps for the heat map (light = low)
  const SEQ = ['#eaf3fe', '#cce3fd', '#9dc8f7', '#6aabf1', '#338ced', '#2370cd', '#1757ac', '#0e3d7e'];
  const heat = (v, max) => { if (v == null || !max) return ''; const k = Math.min(SEQ.length - 1, Math.floor((v / max) * (SEQ.length - 1) + 0.0001)); return `background:${SEQ[k]};color:${k >= 4 ? '#fff' : '#111'}`; };
  const hbars = (rows, color = '#257de0') => { const max = Math.max(1, ...rows.map((r) => r[1])); return `<div class="bl-hbars">${rows.map(([l, v]) => `<div class="bl-hb" data-tipv="${esc(`<b>${esc(l)}</b><div><span>${m2(v)}</span></div>`)}"><span class="l">${esc(l)}</span><span class="b"><i style="width:${(v / max) * 100}%;background:${color}"></i></span><span class="v">${m0(v)}</span></div>`).join('')}</div>`; };

  // ---------------------------------------------------------------- files
  const bucket = () => X().API.sb().storage.from('cms-bills');
  async function uploadFiles(itemId, period, paymentId, files, kind) {
    for (const f of files) {
      if (f.size > 15 * 1024 * 1024) throw new Error(`${f.name} is larger than 15 MB.`);
      const path = `${itemId}/${(period || 'item').slice(0, 7)}/${Date.now()}-${f.name.replace(/[^\w.-]+/g, '_').slice(-80)}`;
      const { error } = await bucket().upload(path, f, { contentType: f.type || 'application/octet-stream', upsert: false });
      if (error) throw new Error(`Upload failed (${f.name}): ${error.message}`);
      await rpc('cms_bills_file_add', { p: { item_id: itemId, payment_id: paymentId || null, kind, path, name: f.name, size: f.size, mime: f.type } });
    }
  }
  async function openFile(path) {
    const { data, error } = await bucket().createSignedUrl(path, 600);
    if (error || !data?.signedUrl) throw new Error(error?.message || 'File not available');
    window.open(data.signedUrl, '_blank', 'noopener');
  }

  // ---------------------------------------------------------------- pay / edit payment
  async function payDialog(row, period, after) {
    const C = X(); const it = IDX.item.get(row.item_id) || row; const y = row.payment || null;
    const adj = (y?.adjustments || []).map((a) => ({ amount: a.amount, reason: a.reason }));
    let st = y ? (['paid_unknown', 'billed'].includes(y.status) ? 'paid' : y.status) : 'paid';
    const unit = it.usage_unit || (IDX.cat.get(it.category_id) || {}).usage_unit || '';
    const body = `<div class="bl-pay-head"><b>${esc(it.name)}</b><span>${esc(ml(period, true))}${row.due_date ? ` · due ${C.dShort(row.due_date)}` : ''}${row.bill_amount != null ? ` · bill RM ${m2(row.bill_amount)}` : ''}${row.payment?.arrears ? ` · arrears on the bill RM ${m2(row.payment.arrears)}` : ''}</span></div>
      <div class="seg" data-pst>${[['paid', 'Paid'], ['part', 'Part-paid'], ['skipped', 'No payment this month']].map(([k, l]) => `<button type="button" data-v="${k}" class="${st === k ? 'on' : ''}">${l}</button>`).join('')}</div>
      <div class="grid-2 tight" style="margin-top:12px" data-amt>
        <label class="fld"><span>Bill amount (RM)</span><input name="base" data-money inputmode="decimal" value="${y?.base_amount != null ? m2(y.base_amount) : row.bill_amount != null ? m2(row.bill_amount) : row.expected != null ? m2(row.expected) : ''}"></label>
        <label class="fld"><span>Date paid</span><input name="paid_on" type="date" data-noclear value="${esc(y?.paid_on || C.state?.todayIso || S.today)}"></label>
        <div class="fld fld-2"><span>Adjustments <small class="muted">(added to or taken off the bill, each with its reason — e.g. +200 arrears, −399 credit)</small></span><div data-adj></div>
          <button type="button" class="btn sm ghost" data-addadj>${ic('plus')} Add adjustment</button></div>
        <div class="fld fld-2 bl-total">Total paid: <b data-total>RM 0.00</b></div>
        <label class="fld"><span>Reference / receipt no.</span><input name="reference" value="${esc(y?.reference || '')}"></label>
        <label class="fld"><span>Paid by</span><select name="method">${METHODS.map(([k, l]) => `<option value="${k}" ${(y?.method || it.pay_method) === k ? 'selected' : ''}>${l}</option>`).join('')}</select></label>
        <label class="fld"><span>Bill date</span><input name="bill_date" type="date" value="${esc(y?.bill_date || '')}"></label>
        ${it.track_usage ? `<label class="fld"><span>Usage on the bill${unit ? ` (${esc(unit)})` : ''}</span><input name="usage" inputmode="decimal" value="${y?.usage != null ? esc(y.usage) : ''}"></label>` : '<span></span>'}
      </div>
      <label class="fld"><span data-notelab>Note</span><textarea name="note" rows="2">${esc(y?.note || '')}</textarea></label>
      <div class="grid-2 tight"><label class="fld"><span>Attach the bill or receipt</span><input name="files" type="file" multiple accept="image/*,application/pdf"></label>
        <label class="fld"><span>File is a</span><select name="fkind"><option value="bill">Bill</option><option value="receipt">Receipt / payment slip</option><option value="other">Other</option></select></label></div>
      ${(y?.files || []).length ? `<div class="bl-files">${y.files.map((f) => `<button type="button" class="tag src" data-open="${esc(f.path)}">${ic('file-check')}${esc(f.name || f.kind)}</button>`).join('')}</div>` : ''}
      ${y && S.can.edit ? `<div class="btn-row"><button type="button" class="btn sm danger ghost" data-undo>${y.status === 'billed' ? 'Remove this bill…' : 'Remove this payment…'}</button></div>` : ''}`;
    let saved = false;
    await C.modal({ title: y && y.status === 'billed' ? 'Pay bill' : y ? 'Change payment' : 'Record payment', ok: 'Save', wide: true, body,
      onOpen: (w, close) => {
        const box = w.querySelector('[data-adj]');
        const total = () => { const b = num(w.querySelector('[name=base]').value) || 0; const a = adj.reduce((s, x) => s + (num(x.amount) || 0), 0); w.querySelector('[data-total]').textContent = `RM ${m2(b + a)}`; };
        const draw = () => {
          box.innerHTML = adj.map((a, i) => `<div class="bl-adj"><input data-aa="${i}" inputmode="decimal" placeholder="+/− RM" value="${a.amount != null ? esc(a.amount) : ''}" aria-label="Adjustment amount"><input data-ar="${i}" placeholder="Reason" value="${esc(a.reason || '')}" aria-label="Reason"><button type="button" class="icon-btn sm" data-ax="${i}" aria-label="Remove">${ic('x')}</button></div>`).join('') || '<p class="muted small" style="margin:0">None</p>';
          box.querySelectorAll('[data-aa]').forEach((x) => x.addEventListener('input', () => { adj[x.dataset.aa].amount = x.value; total(); }));
          box.querySelectorAll('[data-ar]').forEach((x) => x.addEventListener('input', () => { adj[x.dataset.ar].reason = x.value; }));
          box.querySelectorAll('[data-ax]').forEach((x) => x.addEventListener('click', () => { adj.splice(Number(x.dataset.ax), 1); draw(); total(); }));
        };
        const mode = () => {
          w.querySelectorAll('[data-pst] button').forEach((b) => b.classList.toggle('on', b.dataset.v === st));
          w.querySelector('[data-amt]').style.display = st === 'skipped' ? 'none' : '';
          w.querySelector('[data-notelab]').textContent = st === 'skipped' ? 'Why there is no payment this month (required)' : 'Note';
        };
        w.querySelectorAll('[data-pst] button').forEach((b) => b.addEventListener('click', () => { st = b.dataset.v; mode(); }));
        w.querySelector('[data-addadj]').addEventListener('click', () => { adj.push({ amount: '', reason: '' }); draw(); });
        w.querySelector('[name=base]').addEventListener('input', total);
        w.querySelectorAll('[data-open]').forEach((b) => b.addEventListener('click', () => openFile(b.dataset.open).catch((e) => C.toast(e.message, 'err'))));
        w.querySelector('[data-undo]')?.addEventListener('click', async () => {
          const ok = await C.modal({ title: 'Remove this payment', ok: 'Remove', danger: true, body: `<p class="confirm-txt">The payment for <b>${esc(it.name)}</b> · ${esc(ml(period, true))} is removed (kept in the audit log). The month shows as not paid again.</p><label class="fld"><span>Reason</span><input name="r" required></label>`,
            onOk: async (f) => { await rpc('cms_bills_pay_undo', { p_id: y.id, p_reason: f.r.value }); } });
          if (ok) { saved = true; close(true); }
        });
        draw(); mode(); total();
      },
      onOk: async (f) => {
        const p = { item_id: it.id || row.item_id, period, status: st, note: f.note.value };
        if (st !== 'skipped') {
          Object.assign(p, { base_amount: num(f.base.value), paid_on: f.paid_on.value, reference: f.reference.value, method: f.method.value, bill_date: f.bill_date.value,
            usage: f.usage ? f.usage.value : (y?.usage ?? ''), adjustments: adj.filter((a) => String(a.amount).trim() !== '').map((a) => ({ amount: num(a.amount), reason: a.reason })) });
          if (p.base_amount == null) throw new Error('Enter the bill amount.');
          if (p.adjustments.some((a) => a.amount == null)) throw new Error('An adjustment amount is not a number.');
          if (p.adjustments.some((a) => !String(a.reason || '').trim())) throw new Error('Give the reason for each adjustment.');
        }
        const id = await rpc('cms_bills_pay', { p });
        const files = [...(f.files.files || [])];
        if (files.length) await uploadFiles(p.item_id, period, id, files, f.fkind.value);
        saved = true;
      } });
    if (saved) { C.toast('Saved'); loadReminders(); if (after) after(); }
  }

  // ---------------------------------------------------------------- one bill: details, payments, rates, notes, files
  async function itemDialog(itemId, after) {
    const C = X(); let D = await rpc('cms_bills_item_get', { p_id: itemId }); let tab = 'over'; let changed = false;
    const body = '<div class="seg" data-tabs></div><div data-body style="margin-top:12px"></div>';
    await C.modal({ title: D.item.name, ok: null, cancel: 'Close', wide: true, body,
      onOpen: (w) => {
        const draw = () => {
          const it = D.item; const k = kindOf(it);
          const T = [['over', 'Details'], ['pay', `Payments <span>${D.payments.length}</span>`], ['rates', 'Price history'], ['notes', `Notes${D.notes.filter((n) => !n.done_at).length ? ` <span>${D.notes.filter((n) => !n.done_at).length}</span>` : ''}`], ['files', `Files <span>${D.files.length}</span>`]];
          w.querySelector('[data-tabs]').innerHTML = T.map(([k2, l]) => `<button type="button" data-t="${k2}" class="${tab === k2 ? 'on' : ''}">${l}</button>`).join('');
          w.querySelectorAll('[data-t]').forEach((b) => b.addEventListener('click', () => { tab = b.dataset.t; draw(); }));
          const box = w.querySelector('[data-body]');
          if (tab === 'over') {
            const last12 = []; for (let i = 11; i >= 0; i--) last12.push(addM(thisMonth(), -i));
            const pm = new Map(D.payments.map((y) => [y.period, y]));
            const kv = (l, v) => (v == null || v === '' ? '' : `<div class="kv-row"><span>${esc(l)}</span><b>${v}</b></div>`);
            const det = (DETAIL[k] || []).map(([key, lab, type]) => kv(lab, it.details?.[key] == null || it.details[key] === '' ? '' : type === 'date' ? C.dShort(it.details[key]) : type === 'money' ? `RM ${m2(it.details[key])}` : esc(it.details[key]))).join('');
            box.innerHTML = `<div class="bl-kv">${kv('Category', esc(catName(it.category_id)))}${kv('Premises', esc(premLabel(it.premises_id)))}${kv('Paid by company', esc(coName(it.company_code)))}
                ${kv('Provider / payee', esc(it.provider || ''))}${kv('Account no.', esc(it.account_no || ''))}${kv('Usual amount', it.amount_varies ? 'Changes every month' : it.expected_amount != null ? `RM ${m2(it.expected_amount)}` : '')}
                ${kv('How often', esc((FREQ.find((f) => f[0] === it.frequency) || [])[1] || ''))}${kv('Due day', `${dueTxt(effDue(it))}${it.due_day == null ? ' <span class="muted small">(category default)</span>' : ''}`)}${kv('Billing cycle', esc([effCycle(it) ? `starts day ${effCycle(it)}` : '', it.cycle_note || ''].filter(Boolean).join(' · ')))}${kv('Paid in', effOffset(it) ? 'the month after the bill' : 'the same month as the bill')}
                ${kv('Paid by', esc((METHODS.find((m) => m[0] === it.pay_method) || [])[1] || ''))}${kv('From', C.dShort(it.start_date))}${kv('Until', it.end_date ? C.dShort(it.end_date) : '')}
                ${kv('Status', esc(it.status === 'active' ? 'Active' : it.status === 'paused' ? 'Paused' : `Ended${it.end_reason ? ` — ${it.end_reason}` : ''}`))}${kv('Reminder', `${effRemind(it)}${it.remind_days == null ? ' <span class="muted small">(default)</span>' : ''} days before the due day`)}
                ${it.track_usage ? kv('Usage tracked', esc(it.usage_unit || 'yes')) : ''}${det}
                ${it.payee_hidden ? kv('Payee bank details', '<span class="muted">Hidden (needs “See payee bank details”)</span>') : `${kv('Account holder', esc(it.account_name || ''))}${kv('Bank', esc(it.payee_bank || ''))}${kv('Bank account', esc(it.payee_account || ''))}${kv('Billing email', esc(it.billing_email || ''))}`}
                ${kv('Note', esc(it.note || ''))}</div>
              <h4 class="bl-h">Last 12 months</h4>${barChart({ labels: last12.map(mon), series: [{ name: 'Paid', color: colorOf(it.category_id), values: last12.map((p) => Number(pm.get(p)?.amount || 0)) }], height: 170 })}
              ${S.can.manage ? `<div class="btn-row"><button type="button" class="btn sm" data-edit>${ic('list')} Edit this bill</button></div>` : ''}`;
            box.querySelector('[data-edit]')?.addEventListener('click', async () => { if (await itemEdit(it)) { D = await rpc('cms_bills_item_get', { p_id: itemId }); changed = true; draw(); } });
            wireCharts(box);
          } else if (tab === 'pay') {
            box.innerHTML = `<div class="table-wrap"><table class="data"><thead><tr><th>Month</th><th>Status</th><th class="num">Bill</th><th>Adjustments</th><th class="num">Paid</th><th>Date paid</th><th>Ref</th>${it.track_usage ? `<th class="num">Usage</th>` : ''}<th>Note</th><th></th></tr></thead><tbody>
              ${D.payments.map((y) => `<tr><td class="nowrap">${esc(ml(y.period))}</td><td>${stTag(y.status)}</td><td class="num">${m2(y.base_amount)}</td>
                <td class="small">${(y.adjustments || []).map((a) => `${a.amount > 0 ? '+' : ''}${m2(a.amount)} ${esc(a.reason)}`).join('<br>') || ''}</td><td class="num"><b>${m2(y.amount)}</b></td>
                <td class="nowrap">${C.dShort(y.paid_on)}</td><td>${esc(y.reference || '')}</td>${it.track_usage ? `<td class="num">${y.usage != null ? m0(y.usage) : ''}</td>` : ''}<td class="small">${esc(y.note || '')}${y.source === 'import' ? ' <span class="tag xs">imported</span>' : ''}</td>
                <td>${S.can.edit ? `<button type="button" class="btn sm ghost" data-py="${esc(y.period)}">Change</button>` : ''}</td></tr>`).join('') || '<tr><td colspan="10"><div class="empty small"><p>No payments recorded</p></div></td></tr>'}</tbody></table></div>`;
            box.querySelectorAll('[data-py]').forEach((b) => b.addEventListener('click', async () => {
              const m = await rpc('cms_bills_month', { p_period: b.dataset.py }); const row = m.rows.find((r) => r.item_id === itemId);
              if (row) await payDialog(row, b.dataset.py, async () => { D = await rpc('cms_bills_item_get', { p_id: itemId }); changed = true; draw(); });
            }));
          } else if (tab === 'rates') {
            box.innerHTML = `<div class="table-wrap"><table class="data"><thead><tr><th>From</th><th class="num">Amount (RM)</th><th>Reason</th><th>By</th><th></th></tr></thead><tbody>
              ${D.rates.map((r) => `<tr><td>${esc(ml(r.effective_from, true))}</td><td class="num">${m2(r.amount)}</td><td>${esc(r.reason || '')}</td><td class="small">${esc(r.created_by_name || '')}</td>
                <td>${S.can.manage ? `<button type="button" class="btn sm ghost" data-rdel="${esc(r.effective_from)}">Remove</button>` : ''}</td></tr>`).join('') || '<tr><td colspan="5" class="muted">No price changes recorded.</td></tr>'}</tbody></table></div>
              ${S.can.manage ? `<div class="grid-2 tight" style="margin-top:12px"><label class="fld"><span>New amount from (month)</span><input type="month" data-rf value="${S.today.slice(0, 7)}"></label>
                <label class="fld"><span>Amount (RM)</span><input data-ra data-money inputmode="decimal"></label><label class="fld fld-2"><span>Reason (e.g. rent review, new tariff, new plan)</span><input data-rr></label></div>
                <button type="button" class="btn sm primary" data-radd>Save price change</button>` : ''}`;
            box.querySelector('[data-radd]')?.addEventListener('click', async () => {
              try { await rpc('cms_bills_rate_save', { p_item: itemId, p_from: `${box.querySelector('[data-rf]').value}-01`, p_amount: num(box.querySelector('[data-ra]').value), p_reason: box.querySelector('[data-rr]').value, p_delete: false });
                D = await rpc('cms_bills_item_get', { p_id: itemId }); changed = true; C.toast('Price change saved'); draw(); } catch (e) { C.toast(e.message, 'err'); }
            });
            box.querySelectorAll('[data-rdel]').forEach((b) => b.addEventListener('click', async () => {
              try { await rpc('cms_bills_rate_save', { p_item: itemId, p_from: b.dataset.rdel, p_amount: null, p_reason: null, p_delete: true }); D = await rpc('cms_bills_item_get', { p_id: itemId }); changed = true; draw(); } catch (e) { C.toast(e.message, 'err'); }
            }));
          } else if (tab === 'notes') {
            box.innerHTML = `${S.can.record ? `<div class="grid-2 tight"><label class="fld fld-2"><span>Note or follow-up</span><textarea data-nn rows="2" placeholder="e.g. Asked landlord for the stamped agreement"></textarea></label>
                <label class="fld"><span>Follow up on (optional — shows in the bell)</span><input type="date" data-nf></label><label class="fld"><span>For month (optional)</span><input type="month" data-nm></label></div>
                <button type="button" class="btn sm primary" data-nadd>Add note</button>` : ''}
              <div class="bl-notes">${D.notes.map((n) => `<div class="bl-note ${n.done_at ? 'done' : ''}"><div><b>${esc(n.note)}</b><small>${esc(n.created_by_name || '')} · ${C.dtShort(n.created_at)}${n.period ? ` · ${esc(ml(n.period))}` : ''}${n.follow_up ? ` · follow up ${C.dShort(n.follow_up)}` : ''}${n.done_at ? ` · done ${C.dShort(n.done_at)} ${esc(n.done_by_name || '')}` : ''}</small></div>
                ${S.can.record ? `<button type="button" class="btn sm ghost" data-ndone="${esc(n.id)}" data-d="${n.done_at ? 0 : 1}">${n.done_at ? 'Reopen' : 'Done'}</button>` : ''}</div>`).join('') || '<p class="muted">No notes yet.</p>'}</div>`;
            box.querySelector('[data-nadd]')?.addEventListener('click', async () => {
              try { const mv = box.querySelector('[data-nm]').value; await rpc('cms_bills_note_add', { p_item: itemId, p_period: mv ? `${mv}-01` : null, p_note: box.querySelector('[data-nn]').value, p_follow_up: box.querySelector('[data-nf]').value || null });
                D = await rpc('cms_bills_item_get', { p_id: itemId }); changed = true; loadReminders(); draw(); } catch (e) { C.toast(e.message, 'err'); }
            });
            box.querySelectorAll('[data-ndone]').forEach((b) => b.addEventListener('click', async () => {
              try { await rpc('cms_bills_note_done', { p_id: b.dataset.ndone, p_done: b.dataset.d === '1' }); D = await rpc('cms_bills_item_get', { p_id: itemId }); changed = true; loadReminders(); draw(); } catch (e) { C.toast(e.message, 'err'); }
            }));
          } else {
            box.innerHTML = `<div class="table-wrap"><table class="data"><thead><tr><th>File</th><th>Kind</th><th>Month</th><th>By</th><th></th></tr></thead><tbody>
              ${D.files.map((f) => { const pay = D.payments.find((y) => y.id === f.payment_id); return `<tr><td><button type="button" class="linkish" data-open="${esc(f.path)}">${esc(f.name || 'file')}</button></td><td>${esc(f.kind)}</td><td>${pay ? esc(ml(pay.period)) : '—'}</td>
                <td class="small">${esc(f.uploaded_by_name || '')} · ${C.dShort(f.uploaded_at)}</td><td>${S.can.edit || S.can.manage ? `<button type="button" class="btn sm ghost" data-fdel="${esc(f.id)}">Remove</button>` : ''}</td></tr>`; }).join('') || '<tr><td colspan="5" class="muted">No files.</td></tr>'}</tbody></table></div>
              ${S.can.record || S.can.manage ? `<div class="grid-2 tight" style="margin-top:12px"><label class="fld"><span>Add files</span><input type="file" data-ff multiple accept="image/*,application/pdf"></label>
                <label class="fld"><span>Kind</span><select data-fk><option value="agreement">Tenancy / loan agreement</option><option value="stamping">Stamping certificate</option><option value="bill">Bill</option><option value="receipt">Receipt</option><option value="other">Other</option></select></label></div>
                <button type="button" class="btn sm primary" data-fup>Upload</button>` : ''}`;
            box.querySelectorAll('[data-open]').forEach((b) => b.addEventListener('click', () => openFile(b.dataset.open).catch((e) => C.toast(e.message, 'err'))));
            box.querySelector('[data-fup]')?.addEventListener('click', async () => {
              const fl = [...box.querySelector('[data-ff]').files]; if (!fl.length) { C.toast('Choose a file first', 'err'); return; }
              try { await uploadFiles(itemId, null, null, fl, box.querySelector('[data-fk]').value); D = await rpc('cms_bills_item_get', { p_id: itemId }); changed = true; C.toast('Uploaded'); draw(); } catch (e) { C.toast(e.message, 'err'); }
            });
            box.querySelectorAll('[data-fdel]').forEach((b) => b.addEventListener('click', async () => {
              const ok = await C.confirmBox('Remove file', 'Remove this file from the bill?', 'Remove', true, async () => { const path = await rpc('cms_bills_file_delete', { p_id: b.dataset.fdel }); await bucket().remove([path]).catch(() => {}); });
              if (ok) { D = await rpc('cms_bills_item_get', { p_id: itemId }); changed = true; draw(); }
            }));
          }
        };
        draw();
      } });
    if (changed && after) after();
  }

  // ---------------------------------------------------------------- bill item set-up (add / edit)
  const DETAIL = {
    rental: [['landlord', 'Landlord', 'text'], ['tenancy_start', 'Tenancy starts', 'date'], ['tenancy_end', 'Tenancy ends', 'date'], ['deposit_rent', 'Rental deposit (RM)', 'money'], ['deposit_utility', 'Utility deposit (RM)', 'money'],
      ['agreement_ref', 'Agreement no. / reference', 'text'], ['stamped', 'Agreement stamped', 'yesno'], ['renewal_terms', 'Renewal / rent review terms', 'text']],
    loan: [['lender', 'Lender', 'text'], ['asset', 'Asset (vehicle plate / property)', 'text'], ['financed', 'Amount financed (RM)', 'money'], ['rate', 'Interest rate (% a year)', 'number'], ['tenure', 'Tenure (months)', 'number'],
      ['first_due', 'First instalment', 'date'], ['last_due', 'Last instalment', 'date']],
    utility: [['meter_no', 'Meter no.', 'text'], ['tariff', 'Tariff / category', 'text'], ['deposit', 'Deposit (RM)', 'money']],
    telco: [['plan', 'Plan', 'text'], ['speed', 'Speed / data', 'text'], ['contract_end', 'Contract ends', 'date'], ['numbers', 'Lines / phone numbers', 'text']],
    other: [],
  };
  const detailFields = (kind, d) => (DETAIL[kind] || []).map(([k, l, t]) => t === 'yesno'
    ? `<label class="fld"><span>${esc(l)}</span><select data-det="${k}"><option value=""></option><option ${d[k] === 'Yes' ? 'selected' : ''}>Yes</option><option ${d[k] === 'No' ? 'selected' : ''}>No</option></select></label>`
    : `<label class="fld"><span>${esc(l)}</span><input data-det="${k}" ${t === 'date' ? 'type="date"' : t === 'money' ? 'data-money inputmode="decimal"' : t === 'number' ? 'inputmode="decimal"' : ''} value="${esc(d[k] == null ? '' : t === 'money' ? m2(d[k]) : d[k])}"></label>`).join('');
  const catOptions = (sel) => tops().map((t) => `<optgroup label="${esc(t.name)}"><option value="${t.id}" ${sel === t.id ? 'selected' : ''}>${esc(t.name)} (general)</option>${subs(t.id).map((c) => `<option value="${c.id}" ${sel === c.id ? 'selected' : ''}>${esc(c.name)}</option>`).join('')}</optgroup>`).join('');
  async function itemEdit(it0) {
    const C = X(); const it = it0 || { status: 'active', frequency: 'monthly', pay_method: 'transfer', details: {}, start_date: `${S.today.slice(0, 7)}-01` };
    const d = { ...(it.details || {}) };
    const body = `<div class="grid-2 tight">
      <label class="fld fld-2"><span>Bill name</span><input name="name" required value="${esc(it.name || '')}" placeholder="e.g. Rental · No 63 (E1)"></label>
      <label class="fld"><span>Category</span><select name="cat" required><option value=""></option>${catOptions(it.category_id)}</select></label>
      <label class="fld"><span>Premises</span><select name="prem"><option value="">— none —</option>${S.premises.map((p) => `<option value="${p.id}" ${it.premises_id === p.id ? 'selected' : ''}>${esc(p.code)} · ${esc(p.name)}</option>`).join('')}</select></label>
      <label class="fld"><span>Paid by company</span><select name="co" required><option value=""></option>${S.companies.map((c) => `<option value="${esc(c.code)}" ${it.company_code === c.code ? 'selected' : ''}>${esc(c.name)}</option>`).join('')}</select></label>
      <label class="fld"><span>Provider / payee (TNB, SAJ, landlord, bank)</span><input name="provider" value="${esc(it.provider || '')}"></label>
      <label class="fld"><span>Account no. (with the provider)</span><input name="account_no" value="${esc(it.account_no || '')}"></label>
      <label class="fld"><span>Paid by</span><select name="pay_method">${METHODS.map(([k, l]) => `<option value="${k}" ${it.pay_method === k ? 'selected' : ''}>${l}</option>`).join('')}</select></label>
      ${S.can.payee ? `<label class="fld"><span>Account holder (payee)</span><input name="account_name" value="${esc(it.account_name || '')}"></label>
        <label class="fld"><span>Payee bank</span><input name="payee_bank" value="${esc(it.payee_bank || '')}"></label>
        <label class="fld"><span>Payee bank account</span><input name="payee_account" value="${esc(it.payee_account || '')}"></label>
        <label class="fld"><span>Billing email</span><input name="billing_email" type="email" value="${esc(it.billing_email || '')}"></label>` : '<p class="muted small bl-span">Payee bank details are hidden for you.</p>'}
      <label class="fld"><span>Usual amount (RM)</span><input name="amt" data-money inputmode="decimal" value="${it.expected_amount != null ? m2(it.expected_amount) : ''}"></label>
      <div class="fld"><span>&nbsp;</span><label class="chk"><input type="checkbox" name="varies" ${it.amount_varies ? 'checked' : ''}> Amount changes every month (utilities, telco)</label></div>
      ${it.id ? `<div class="bl-span grid-2 tight" data-ratebox hidden><label class="fld"><span>New amount applies from (month)</span><input type="month" name="rate_from" value="${S.today.slice(0, 7)}"></label>
        <label class="fld"><span>Reason for the change</span><input name="rate_reason" placeholder="e.g. rent review"></label></div>` : ''}
      <label class="fld"><span>How often</span><select name="frequency">${FREQ.map(([k, l]) => `<option value="${k}" ${it.frequency === k ? 'selected' : ''}>${l}</option>`).join('')}</select></label>
      <label class="fld"><span>Due day (1–31, 31 = end of the month) <small class="muted" data-duehint></small></span><input name="due_day" type="number" min="1" max="31" value="${esc(it.due_day ?? '')}" placeholder="category default"></label>
      <label class="fld"><span>Bill paid in <small class="muted" data-payhint></small></span><select name="pay_offset">${PAYIN.map(([k, l]) => `<option value="${k}" ${String(it.pay_offset ?? '') === k ? 'selected' : ''}>${l}</option>`).join('')}</select></label>
      <label class="fld"><span>Billing cycle starts on day (bill issued about then) <small class="muted" data-cychint></small></span><input name="cycle_day" type="number" min="1" max="31" value="${esc(it.cycle_day ?? '')}" placeholder="category default"></label>
      <label class="fld"><span>Billing cycle note (e.g. 16th to 15th)</span><input name="cycle_note" value="${esc(it.cycle_note || '')}"></label>
      <label class="fld"><span>Remind this many days before <small class="muted" data-remhint></small></span><input name="remind_days" type="number" min="0" max="60" value="${esc(it.remind_days ?? '')}" placeholder="category default"></label>
      <label class="fld"><span>First month billed</span><input name="start_date" type="date" required value="${esc(it.start_date || '')}"></label>
      <label class="fld"><span>Last month billed (blank = ongoing)</span><input name="end_date" type="date" value="${esc(it.end_date || '')}"></label>
      <label class="fld"><span>Status</span><select name="status"><option value="active" ${it.status === 'active' ? 'selected' : ''}>Active</option><option value="paused" ${it.status === 'paused' ? 'selected' : ''}>Paused</option><option value="ended" ${it.status === 'ended' ? 'selected' : ''}>Ended</option></select></label>
      <label class="fld"><span>Why it ended (if ended)</span><input name="end_reason" value="${esc(it.end_reason || '')}"></label>
      <div class="fld"><span>&nbsp;</span><label class="chk"><input type="checkbox" name="track" ${it.track_usage ? 'checked' : ''}> Record usage (kWh, m³) from each bill</label></div>
      <label class="fld"><span>Usage unit</span><input name="unit" value="${esc(it.usage_unit || '')}" placeholder="kWh / m³"></label>
      <h4 class="bl-h bl-span" data-dethead></h4><div class="bl-span grid-2 tight" data-det-box></div>
      <label class="fld fld-2"><span>Note</span><textarea name="note" rows="2">${esc(it.note || '')}</textarea></label></div>`;
    return C.modal({ title: it.id ? `Edit bill · ${it.name}` : 'New bill', ok: 'Save', wide: true, body,
      onOpen: (w) => {
        const f = w.querySelector('form');
        const detDraw = () => {
          w.querySelectorAll('[data-det]').forEach((x) => { const t = (Object.values(DETAIL).flat().find((z) => z[0] === x.dataset.det) || [])[2]; const v = x.value.trim(); d[x.dataset.det] = v === '' ? null : (t === 'money' || t === 'number') ? num(v) : v; });
          const k = (IDX.cat.get(f.cat.value) || {}).kind || 'other';
          w.querySelector('[data-dethead]').textContent = (DETAIL[k] || []).length ? `${(KINDS.find((x) => x[0] === k) || [])[1]} details` : '';
          w.querySelector('[data-det-box]').innerHTML = detailFields(k, d);
          const cu = (IDX.cat.get(f.cat.value) || {}).usage_unit; if (cu && !f.unit.value) f.unit.value = cu;
          w.querySelector('[data-duehint]').textContent = f.cat.value ? `blank = category default: ${dueTxt(catDue(f.cat.value)).replace(' of the month', '')}` : '';
          w.querySelector('[data-remhint]').textContent = f.cat.value ? `blank = default: ${catRemind(f.cat.value)} days` : '';
          w.querySelector('[data-payhint]').textContent = f.cat.value ? `default: ${Number(catVal(f.cat.value, 'pay_offset') || 0) ? 'month after' : 'same month'}` : '';
          w.querySelector('[data-cychint]').textContent = f.cat.value && catVal(f.cat.value, 'cycle_day') ? `default: ${catVal(f.cat.value, 'cycle_day')}` : '';
        };
        f.cat.addEventListener('change', detDraw);
        f.amt.addEventListener('input', () => { const rb = w.querySelector('[data-ratebox]'); if (rb) rb.hidden = num(f.amt.value) === (it.expected_amount != null ? Number(it.expected_amount) : null); });
        f.prem.addEventListener('change', () => { const p = IDX.prem.get(f.prem.value); if (p?.company_code && !f.co.value) f.co.value = p.company_code; });
        detDraw();
      },
      onOk: async (f) => {
        const det = {}; f.querySelectorAll('[data-det]').forEach((x) => { const t = (Object.values(DETAIL).flat().find((z) => z[0] === x.dataset.det) || [])[2]; const v = x.value.trim(); if (v !== '') det[x.dataset.det] = t === 'money' || t === 'number' ? num(v) : v; });
        const p = { id: it.id || null, cycle_day: f.cycle_day.value, pay_offset: f.pay_offset.value, name: f.name.value, category_id: f.cat.value, premises_id: f.prem.value, company_code: f.co.value, provider: f.provider.value, account_no: f.account_no.value, pay_method: f.pay_method.value,
          expected_amount: f.amt.value.trim() === '' ? '' : num(f.amt.value), amount_varies: f.varies.checked, frequency: f.frequency.value, due_day: f.due_day.value, cycle_note: f.cycle_note.value, remind_days: f.remind_days.value,
          start_date: f.start_date.value, end_date: f.end_date.value, status: f.status.value, end_reason: f.end_reason.value, track_usage: f.track.checked, usage_unit: f.unit.value, details: det, note: f.note.value };
        if (S.can.payee) Object.assign(p, { account_name: f.account_name.value, payee_bank: f.payee_bank.value, payee_account: f.payee_account.value, billing_email: f.billing_email.value });
        if (f.rate_from) Object.assign(p, { rate_from: `${f.rate_from.value}-01`, rate_reason: f.rate_reason.value });
        if (p.due_day && (p.due_day < 1 || p.due_day > 31)) throw new Error('The due day is 1 to 31.');
        if (p.end_date && p.start_date && p.end_date < p.start_date) throw new Error('“Last month billed” is before “First month billed”.');
        if (p.status === 'ended' && !p.end_date) { p.end_date = S.today; C.toast('No last month given: the bill counts as ended from today.'); }
        await rpc('cms_bills_item_save', { p });
        await setup(true);
      } });
  }

  // ================================================================ PAGE: Company Bills (the month board)
  // ---------------------------------------------------------------- record a bill when it arrives (utilities, telco …); it is paid later
  async function billDialog(row, after, prefill) {
    const C = X(); const it = IDX.item.get(row.item_id) || row; const y = row.payment && row.payment.status === 'billed' ? row.payment : null; const pf = prefill || {};
    const unit = it.usage_unit || (IDX.cat.get(it.category_id) || {}).usage_unit || '';
    let saved = false;
    await C.modal({ title: y ? 'Change bill' : 'Add bill', ok: 'Save bill', wide: true,
      body: `<div class="bl-pay-head"><b>${esc(it.name)}</b><span>Bill for ${esc(ml(row.period, true))}${row.due_date ? ` · usually due ${C.dShort(row.due_date)}` : ''}${row.estimate != null ? ` · recent bills about RM ${m2(row.estimate)}` : ''}</span></div>
        <div class="grid-2 tight">
          <label class="fld"><span>Bill amount — this month's charges (RM)</span><input name="base" data-money inputmode="decimal" required value="${esc(pf.base_amount ?? (y?.base_amount != null ? m2(y.base_amount) : ''))}"></label>
          <label class="fld"><span>Arrears on the bill (RM)</span><input name="arrears" data-money inputmode="decimal" value="${esc(pf.arrears ?? (y?.arrears != null ? m2(y.arrears) : ''))}"></label>
          <label class="fld"><span>Bill date</span><input name="bill_date" type="date" value="${esc(pf.bill_date || y?.bill_date || '')}"></label>
          <label class="fld"><span>Pay by (due date)</span><input name="due_on" type="date" value="${esc(pf.due_on || y?.due_on || row.due_date || '')}"></label>
          <label class="fld"><span>Usage${unit ? ` (${esc(unit)})` : ''}</span><input name="usage" inputmode="decimal" value="${esc(pf.usage ?? (y?.usage ?? ''))}"></label>
          <label class="fld"><span>Bill no. (optional)</span><input name="bill_no" value="${esc(pf.bill_no || y?.bill_no || '')}"></label>
        </div>
        <label class="fld"><span>Note</span><input name="note" value="${esc(pf.note || y?.note || '')}"></label>
        ${pf.file ? `<p class="small muted">Attached: ${esc(pf.file.name)}</p>` : '<label class="fld"><span>Attach the bill (PDF or photo)</span><input name="files" type="file" multiple accept="image/*,application/pdf"></label>'}`,
      onOk: async (f) => {
        const p = { item_id: it.id || row.item_id, period: row.period, base_amount: num(f.base.value), arrears: f.arrears.value.trim() === '' ? '' : num(f.arrears.value), bill_date: f.bill_date.value, due_on: f.due_on.value,
          usage: f.usage.value.trim(), bill_no: f.bill_no.value, note: f.note.value, bill: pf.bill || undefined };
        if (p.base_amount == null) throw new Error('Enter the bill amount.');
        const id = await rpc('cms_bills_bill', { p });
        const files = pf.file ? [pf.file] : [...(f.files?.files || [])];
        if (files.length) await uploadFiles(p.item_id, row.period, id, files, 'bill');
        saved = true;
      } });
    if (saved) { C.toast('Bill saved'); loadReminders(); if (after) after(); }
    return saved;
  }

  // ---------------------------------------------------------------- "brought forward?": a month with no payment followed by about double
  function broughtForward(D) {
    const dis = new Set(set('bf_dismissed', []) || []); const out = [];
    const byItem = new Map(); D.payments.forEach((y) => { if (!byItem.has(y.i)) byItem.set(y.i, new Map()); byItem.get(y.i).set(y.p, y); });
    byItem.forEach((pm, id) => {
      const it = IDX.item.get(id); if (!it || !['utility', 'telco'].includes(kindOf(it))) return;
      const paid = [...pm.values()].filter((y) => ['paid', 'part'].includes(y.s) && y.a != null).sort((a, b) => (a.p < b.p ? -1 : 1)); if (paid.length < 3) return;
      for (let p = paid[0].p; p < paid[paid.length - 1].p; p = addM(p, 1)) {
        if (p < '2023-01-01') continue;
        const cur = pm.get(p); if (cur && cur.s !== 'skipped') continue;
        if (dis.has(`${id}|${p}`)) continue;
        const nx = paid.find((y) => y.p > p); if (!nx) continue;
        const near = paid.filter((y) => y.p !== nx.p && Math.abs(mIdx(y.p) - mIdx(nx.p)) <= 4).map((y) => Number(y.a)).sort((a, b) => a - b); if (near.length < 2) continue;
        const med = near[Math.floor(near.length / 2)];
        if (med > 0 && Number(nx.a) > 1.6 * med) { const missed = []; for (let q = p; q < nx.p; q = addM(q, 1)) { const c2 = pm.get(q); if (!c2 || c2.s === 'skipped') missed.push(q); }
          out.push({ it, missed: p, count: missed.length, next: nx.p, amount: Number(nx.a), med }); p = addM(nx.p, -1); }
      }
    });
    return out.sort((a, b) => (a.missed < b.missed ? 1 : -1));
  }
  async function splitBack(f, after) {
    const C = X(); const share = Math.max(0.01, Math.round(((f.amount - f.med) / Math.max(1, f.count)) * 100) / 100);
    const ok = await C.modal({ title: 'Split back a brought-forward payment', ok: 'Split back',
      body: `<p class="confirm-txt"><b>${esc(f.it.name)}</b>: nothing was recorded for <b>${esc(ml(f.missed, true))}</b>, and <b>${esc(ml(f.next, true))}</b> was RM ${m2(f.amount)} (usually about RM ${m2(f.med)}).
        The amount below is moved back to ${esc(ml(f.missed, true))} as paid together with ${esc(ml(f.next, true))}; ${esc(ml(f.next, true))} keeps the rest. The total stays RM ${m2(f.amount)}.</p>
        <label class="fld"><span>Amount to move back to ${esc(ml(f.missed))} (RM)</span><input name="s" data-money inputmode="decimal" value="${m2(share)}" required></label>`,
      onOk: async (fm) => { await rpc('cms_bills_split_back', { p_item: f.it.id, p_missed: f.missed, p_next: f.next, p_share: num(fm.s.value) }); } });
    if (ok) { C.toast('Split back'); if (after) after(); }
  }

  // ================================================================ PAGE: Company Bills (the month board)
  const FB = { p: null, view: 'due', st: 'all', q: '', f: { cats: [], prems: [], cos: [], items: [], status: [] } };
  async function boardPage(item, el) {
    const C = X(); await setup(true);
    if (!FB.p) FB.p = thisMonth();
    el.innerHTML = `${C.pageHead(item)}<div id="bl-body">${C.loading()}</div>`;
    const load = async () => {
      const [M, D] = await Promise.all([rpc('cms_bills_month', { p_period: FB.p, p_view: FB.view }), rpc('cms_bills_data', { p_from: '2022-01-01', p_to: `${yearOf(thisMonth())}-12-01` })]);
      draw(M, D);
    };
    const draw = (M, D) => {
      const rows = M.rows; const F = FB.f; const has = (a, v) => !a.length || a.includes(v);
      const okF = (r) => { const it = IDX.item.get(r.item_id) || {}; return has(F.cos, r.company_code) && (!F.cats.length || F.cats.includes(r.category_id) || F.cats.includes(top(r.category_id)?.id))
        && has(F.prems, r.premises_id || '') && has(F.items, r.item_id) && has(F.status, it.status); };
      const open = (r) => ['overdue', 'due_soon', 'upcoming', 'to_pay', 'no_bill', 'awaiting'].includes(r.status);
      const okRow = (r) => okF(r) && (FB.st === 'all' || (FB.st === 'open' ? open(r) : FB.st === 'flag' ? (r.unusual || r.unusual_usage || r.differs)
          : FB.st === 'nobill' ? ['no_bill', 'awaiting'].includes(r.status) : FB.st === 'paid' ? ['paid', 'paid_unknown'].includes(r.status) : r.status === FB.st))
        && (!FB.q || `${r.name} ${r.account_no || ''} ${r.provider || ''} ${premCode(r.premises_id)}`.toLowerCase().includes(FB.q.toLowerCase()));
      const base = rows.filter(okF); const list = base.filter(okRow);
      const paid = base.filter((r) => r.payment && r.payment.amount != null).reduce((s, r) => s + Number(r.payment.amount), 0);
      const toPay = base.filter((r) => open(r) && r.bill_amount != null); const toPayAmt = toPay.reduce((s, r) => s + Number(r.bill_amount), 0);
      const waiting = base.filter((r) => ['no_bill', 'awaiting'].includes(r.status)); const over = base.filter((r) => r.status === 'overdue');
      const flags = base.filter((r) => r.unusual || r.unusual_usage);
      const yr = yearOf(FB.p); const alertPct = Number(set('budget_alert_pct', 90));
      const spent = new Map(); D.payments.forEach((y) => { const it = IDX.item.get(y.i); if (it && y.a != null && yearOf(y.p) === yr) { const t = top(it.category_id)?.id; spent.set(t, (spent.get(t) || 0) + Number(y.a)); } });
      const bAlerts = tops().map((t) => { const b = D.budgets.filter((x) => x.year === yr && (x.category_id === t.id || IDX.cat.get(x.category_id)?.parent_id === t.id)).reduce((s, x) => s + Number(x.amount), 0); const sp = spent.get(t.id) || 0; return b ? { t, b, sp, p: (sp / b) * 100 } : null; }).filter((x) => x && x.p >= alertPct);
      const bf = broughtForward(D);
      const kpi = (icn, lab, val, note, tone) => `<div class="kpi ${tone}"><span class="kpi-ic">${ic(icn)}</span><div><span class="kpi-label">${lab}</span><b class="kpi-val">${val}</b><span class="kpi-note">${note}</span></div></div>`;
      const cnt = (fn) => base.filter(fn).length;
      const STS = [['all', 'All', base.length], ['open', 'To pay', cnt(open)], ['nobill', 'Bill not in yet', waiting.length], ['overdue', 'Overdue', over.length], ['paid', 'Paid', cnt((r) => ['paid', 'paid_unknown'].includes(r.status))],
        ['part', 'Part-paid', cnt((r) => r.status === 'part')], ['skipped', 'No payment', cnt((r) => r.status === 'skipped')], ['flag', 'Flagged', cnt((r) => r.unusual || r.unusual_usage || r.differs)]];
      const byTop = new Map(); list.forEach((r) => { const t = top(r.category_id); const k = t?.id || ''; if (!byTop.has(k)) byTop.set(k, { t, rows: [] }); byTop.get(k).rows.push(r); });
      const groups = [...byTop.values()].sort((a, b) => (a.t?.sort_order || 999) - (b.t?.sort_order || 999));
      const canPay = S.can.record; const selectable = (r) => canPay && r.bill_amount != null && (r.billed || !r.payment) && r.status !== 'not_recorded' && (r.billed || !r.varies);
      const flagHtml = (r) => [r.unusual ? `<span class="tag bad xs" title="Bill ${r.unusual.pct}% above the ${r.unusual.n}-month average (RM ${m2(r.unusual.avg)})">+${r.unusual.pct}% vs avg</span>` : '',
        r.unusual_usage ? `<span class="tag bad xs" title="Usage ${r.unusual_usage.pct}% above the average">usage +${r.unusual_usage.pct}%</span>` : '',
        r.differs ? '<span class="tag warn xs" title="Paid amount differs from the usual amount">≠ usual</span>' : '',
        r.payment?.arrears ? `<span class="tag warn xs" title="Arrears on the bill">arrears ${m2(r.payment.arrears)}</span>` : '',
        bf.some((f) => f.it.id === r.item_id && (f.next === r.period)) ? '<span class="tag warn xs" title="The month before has no payment and this one is about double">brought forward?</span>' : '',
        r.notes_open ? `<span class="tag xs" title="Open notes">${ic('list')}${r.notes_open}</span>` : ''].join(' ');
      const amtCell = (r) => (r.bill_amount != null ? `${m2(r.bill_amount)}${r.billed ? '<small class="sub">bill received</small>' : ''}`
        : r.estimate != null ? `<span class="bl-est" title="Estimate only: average of recent bills">est. ${m2(r.estimate)}</span><small class="sub">awaiting bill</small>` : '—');
      const paidCell = (r) => (!r.payment || r.billed ? '—' : r.payment.status === 'skipped' ? '—' : r.payment.amount != null
        ? `<b>${m2(r.payment.amount)}</b>${(r.payment.adjustments || []).length ? `<small class="sub" title="${esc(r.payment.adjustments.map((a) => `${a.amount > 0 ? '+' : ''}${m2(a.amount)} ${a.reason}`).join('\n'))}">incl. ${r.payment.adjustments.length} adj.</small>` : ''}${r.payment.paid_on ? `<small class="sub">${C.dShort(r.payment.paid_on)}</small>` : ''}`
        : r.payment.status === 'paid_unknown' ? '<span title="Paid, amount not recorded">✓</span>' : '—');
      const actions = (r) => {
        if (r.payment && !r.billed) return S.can.edit ? `<button type="button" class="btn sm ghost" data-pay="${esc(r.item_id)}">Change</button>` : '';
        if (!canPay) return '';
        if (r.billed) return `<button type="button" class="btn sm primary" data-pay="${esc(r.item_id)}">Pay</button><button type="button" class="btn sm ghost" data-bill="${esc(r.item_id)}" title="Change the bill">Bill</button>`;
        if (r.varies) return `<button type="button" class="btn sm" data-bill="${esc(r.item_id)}">${ic('plus')} Add bill</button><button type="button" class="btn sm primary" disabled title="Add the bill first">Pay</button>`;
        return r.status === 'not_recorded' && !r.bill_amount ? '' : `<button type="button" class="btn sm primary" data-pay="${esc(r.item_id)}">Pay</button>`;
      };
      const due = FB.view === 'due';
      el.querySelector('#bl-body').innerHTML = `
        ${bAlerts.length ? `<div class="bl-alert">${ic('bell')}<span>Budget ${yr}: ${bAlerts.map((a) => `<b>${esc(a.t.name)}</b> ${Math.round(a.p)}% used (RM ${m0(a.sp)} of ${m0(a.b)})`).join(' · ')}</span><a href="#/bills/budget">Budgets</a></div>` : ''}
        <section class="kpis small bl-kpis">${kpi('wallet', `Paid · ${esc(ml(FB.p))}`, `RM ${m0(paid)}`, `${base.filter((r) => r.payment && !r.billed).length} of ${base.length} bills`, 'green')}
          ${kpi('clock', 'Still to pay', `RM ${m0(toPayAmt)}`, `${toPay.length} bill${toPay.length === 1 ? '' : 's'} with an amount`, 'blue')}
          ${kpi('file-check', 'Bills not in yet', String(waiting.length), waiting.length ? 'add or upload them' : 'all bills in', waiting.length ? 'orange' : 'violet')}
          ${kpi('bell', 'Overdue', String(over.length), over.length ? `RM ${m0(over.reduce((s, r) => s + Number(r.bill_amount || r.estimate || 0), 0))}` : 'nothing overdue', over.length ? 'rose' : 'violet')}</section>
        <section class="card" style="margin-top:16px">
          <div class="toolbar"><div class="seg">${[['due', 'What to pay this month'], ['bill', 'By billing month']].map(([k, l]) => `<button type="button" data-view="${k}" class="${FB.view === k ? 'on' : ''}">${l}</button>`).join('')}</div>
            <div class="bl-month"><button type="button" class="icon-btn sm" data-mv="-1" aria-label="Previous month">‹</button><input type="month" id="bl-m" value="${FB.p.slice(0, 7)}" aria-label="Month" data-noclear><button type="button" class="icon-btn sm" data-mv="1" aria-label="Next month">›</button>${FB.p !== thisMonth() ? '<button type="button" class="btn sm ghost" data-now>This month</button>' : ''}</div>
            <label class="search-in">${ic('search')}<input id="bl-q" type="search" placeholder="Bill, account no. or premises" value="${esc(FB.q)}" aria-label="Search"></label>
            ${canPay ? `<a class="btn sm" href="#/bills/upload">${ic('download')} Upload bills</a>` : ''}</div>
          <div class="toolbar bl-filters">${filterBar(F, ['cats', 'prems', 'cos', 'items', 'status'])}${Object.values(F).some((a) => a.length) ? '<button type="button" class="btn sm ghost" data-fclear>Clear filters</button>' : ''}</div>
          <div class="toolbar"><div class="seg">${STS.map(([k, l, n]) => `<button type="button" data-st="${k}" class="${FB.st === k ? 'on' : ''}">${l} <span>${n}</span></button>`).join('')}</div>
            ${canPay ? '<button type="button" class="btn sm" data-bulk disabled>Mark selected as paid</button>' : ''}
            ${S.can.manage ? `<a class="btn sm ghost" href="#/bills/setup">${ic('plus')} Add or change bills</a>` : ''}</div>
          <p class="muted small" style="margin:0 0 6px">${due ? `Bills falling due in ${esc(ml(FB.p, true))}: utilities and telco are the bills of the month before, rent and loans of this month.` : `The bills of ${esc(ml(FB.p, true))} (billing month), whenever they are paid.`}
            ${FB.p < M.tracking_from ? ` ${esc(ml(FB.p, true))} is before tracking started (${esc(ml(M.tracking_from, true))}): months without a record show “Not recorded”.` : ''}</p>
          <div class="table-wrap"><table class="data bl-board"><thead><tr>${canPay ? '<th class="sel"><input type="checkbox" id="bl-all" aria-label="Select all"></th>' : ''}<th>Bill</th>${due ? '<th>Bill month</th>' : ''}<th>Due</th><th class="num">Bill amount</th><th class="num">Paid</th><th>Status</th><th></th><th></th></tr></thead><tbody>
          ${groups.map((g) => { const sub = g.rows.reduce((s, r) => s + Number(r.payment && !r.billed ? r.payment.amount || 0 : 0), 0); const subB = g.rows.reduce((s, r) => s + Number(r.bill_amount || 0), 0);
            return `<tr class="bl-grp"><td colspan="${(canPay ? 8 : 7) + (due ? 1 : 0)}"><i style="background:${esc(g.t?.color || '#8a94a6')}"></i><b>${esc(g.t?.name || 'Other')}</b><span>${g.rows.length} · bills RM ${m0(subB)} · paid RM ${m0(sub)}</span></td></tr>
            ${g.rows.map((r) => `<tr data-row="${esc(r.item_id)}">${canPay ? `<td class="sel">${selectable(r) ? `<input type="checkbox" data-sel="${esc(r.item_id)}" aria-label="Select">` : ''}</td>` : ''}
              <td><button type="button" class="linkish" data-item="${esc(r.item_id)}"><b>${esc(r.name)}</b></button><small class="sub">${esc([premCode(r.premises_id), (IDX.cat.get(r.category_id) || {}).parent_id ? IDX.cat.get(r.category_id).name : '', r.account_no, S.companies.length > 1 ? r.company_code : ''].filter(Boolean).join(' · '))}</small></td>
              ${due ? `<td class="nowrap small">${esc(ml(r.period))}</td>` : ''}
              <td class="nowrap">${r.due_date ? C.dShort(r.due_date) : '<span class="muted small">no fixed day</span>'}${r.status === 'awaiting' && r.issue_date ? `<small class="sub">bill about ${C.dShort(r.issue_date)}</small>` : ''}</td>
              <td class="num">${amtCell(r)}</td><td class="num">${paidCell(r)}</td>
              <td>${stTag(r.status)}${r.payment?.usage != null ? `<small class="sub">${m0(r.payment.usage)} ${esc(r.usage_unit || '')}</small>` : ''}</td><td>${flagHtml(r)}</td>
              <td class="nowrap"><div class="bl-act">${actions(r)}</div></td></tr>`).join('')}`; }).join('')
            || `<tr><td colspan="9"><div class="empty small">${ic('wallet')}<p>No bills ${rows.length ? 'match the filters' : `in ${esc(ml(FB.p, true))}`}</p>${!S.items.length && S.can.manage ? '<span>Start by adding your bills in <a href="#/bills/setup">Bills Set-up</a>.</span>' : ''}</div></td></tr>`}</tbody></table></div></section>
        ${bf.length ? `<section class="card" style="margin-top:16px"><h3 class="bl-h" style="margin-top:0">Possibly brought forward <span class="tag warn xs">${bf.length}</span></h3>
          <p class="muted small">A month with no payment, then about double the next month: the missed bill was probably paid together with the next one. <b>Split back</b> moves the extra to the missed month (the total stays the same); <b>Not brought forward</b> hides it.</p>
          <div class="table-wrap no-freeze"><table class="data"><thead><tr><th>Bill</th><th>No payment</th><th>Paid with</th><th class="num">Paid</th><th class="num">Usually</th><th></th></tr></thead><tbody>
          ${bf.map((f, k) => `<tr><td>${esc(f.it.name)}</td><td>${esc(ml(f.missed))}${f.count > 1 ? ` <span class="muted small">(+${f.count - 1} more)</span>` : ''}</td><td>${esc(ml(f.next))}</td><td class="num">${m2(f.amount)}</td><td class="num">${m2(f.med)}</td>
            <td class="nowrap">${S.can.edit ? `<button type="button" class="btn sm" data-split="${k}">Split back…</button><button type="button" class="btn sm ghost" data-bfok="${k}">Not brought forward</button>` : ''}</td></tr>`).join('')}</tbody></table></div></section>` : ''}
        <section class="card" style="margin-top:16px"><h3 class="bl-h" style="margin-top:0">Follow-ups</h3>${(D.notes_open || []).length ? `<div class="bl-notes">${D.notes_open.map((n) => { const it = IDX.item.get(n.i); return `<div class="bl-note"><div><b>${esc(n.note)}</b><small>${esc(it?.name || '')} · ${esc(n.by || '')} · ${C.dShort(n.at)}${n.follow_up ? ` · follow up <span class="${n.follow_up <= S.today ? 'bad-txt' : ''}">${C.dShort(n.follow_up)}</span>` : ''}</small></div><button type="button" class="btn sm ghost" data-item="${esc(n.i)}">Open</button></div>`; }).join('')}</div>` : '<p class="muted small">No open follow-ups. Add notes from a bill (click its name).</p>'}</section>`;
      const reload = () => setup(true).then(load).catch((e) => C.toast(e.message, 'err'));
      const go = (p) => { FB.p = p; reload(); };
      el.querySelectorAll('[data-view]').forEach((b) => b.addEventListener('click', () => { FB.view = b.dataset.view; reload(); }));
      el.querySelectorAll('[data-mv]').forEach((b) => b.addEventListener('click', () => go(addM(FB.p, Number(b.dataset.mv)))));
      el.querySelector('[data-now]')?.addEventListener('click', () => go(thisMonth()));
      el.querySelector('#bl-m').addEventListener('change', (e) => e.target.value && go(`${e.target.value}-01`));
      el.querySelector('#bl-q').addEventListener('input', (e) => { FB.q = e.target.value; draw(M, D); const i = el.querySelector('#bl-q'); i.focus(); i.setSelectionRange(i.value.length, i.value.length); });
      wireFilters(el.querySelector('.bl-filters'), () => draw(M, D), F);
      el.querySelector('[data-fclear]')?.addEventListener('click', () => { Object.keys(F).forEach((k) => { F[k] = []; }); draw(M, D); });
      el.querySelectorAll('[data-st]').forEach((b) => b.addEventListener('click', () => { FB.st = b.dataset.st; draw(M, D); }));
      const rowOf = (id) => rows.find((r) => r.item_id === id);
      el.querySelectorAll('[data-pay]').forEach((b) => b.addEventListener('click', () => { const r = rowOf(b.dataset.pay); payDialog(r, r.period, reload); }));
      el.querySelectorAll('[data-bill]').forEach((b) => b.addEventListener('click', () => billDialog(rowOf(b.dataset.bill), reload)));
      el.querySelectorAll('[data-item]').forEach((b) => b.addEventListener('click', () => itemDialog(b.dataset.item, reload)));
      el.querySelectorAll('[data-split]').forEach((b) => b.addEventListener('click', () => splitBack(bf[Number(b.dataset.split)], reload)));
      el.querySelectorAll('[data-bfok]').forEach((b) => b.addEventListener('click', async () => { const f = bf[Number(b.dataset.bfok)]; try { await rpc('cms_bills_bf_dismiss', { p_item: f.it.id, p_period: f.missed }); reload(); } catch (e) { C.toast(e.message, 'err'); } }));
      const bulk = el.querySelector('[data-bulk]'); const sels = () => [...el.querySelectorAll('[data-sel]:checked')].map((x) => x.dataset.sel);
      const upd = () => { if (bulk) { const n = sels().length; bulk.disabled = !n; bulk.textContent = n ? `Mark ${n} as paid` : 'Mark selected as paid'; } };
      el.querySelectorAll('[data-sel]').forEach((x) => x.addEventListener('change', upd));
      el.querySelector('#bl-all')?.addEventListener('change', (e) => { el.querySelectorAll('[data-sel]').forEach((x) => { x.checked = e.target.checked; }); upd(); });
      bulk?.addEventListener('click', async () => {
        const ids = sels(); const chosen = ids.map(rowOf); const tot = chosen.reduce((s, r) => s + Number(r.bill_amount || 0), 0);
        const byPeriod = new Map(); chosen.forEach((r) => { if (!byPeriod.has(r.period)) byPeriod.set(r.period, []); byPeriod.get(r.period).push(r.item_id); });
        const ok = await C.modal({ title: 'Mark as paid', ok: 'Mark as paid', body: `<p class="confirm-txt">${ids.length} bill${ids.length === 1 ? '' : 's'}, each at its bill amount (total RM ${m2(tot)}). Change any one afterwards if the amount paid was different.</p><label class="fld"><span>Date paid</span><input type="date" name="d" value="${S.today}" required></label>`,
          onOk: async (f) => { for (const [per, list2] of byPeriod) await rpc('cms_bills_pay_bulk', { p_items: list2, p_period: per, p_paid_on: f.d.value }); } });
        if (ok) { C.toast('Marked as paid'); loadReminders(); reload(); }
      });
      C.fitTables?.();
    };
    try { await load(); } catch (e) { el.querySelector('#bl-body').innerHTML = C.errorCard(e.message); C.wireRetry(el); }
  }

  // ================================================================ PAGE: Upload Bills (read PDFs, match by account no., record them)
  const PDFJS = 'https://cdn.jsdelivr.net/npm/pdfjs-dist@3.11.174/build/pdf.min.js';
  async function pdfText(file) {
    const C = X(); const lib = await C.rpLib('pdfjsLib', PDFJS);
    if (!lib.GlobalWorkerOptions.workerSrc) lib.GlobalWorkerOptions.workerSrc = PDFJS.replace('pdf.min.js', 'pdf.worker.min.js');
    const doc = await lib.getDocument({ data: new Uint8Array(await file.arrayBuffer()) }).promise; let out = '';
    for (let n = 1; n <= Math.min(doc.numPages, 4); n++) {
      const tc = await (await doc.getPage(n)).getTextContent(); const lines = new Map();
      tc.items.forEach((t) => { const yk = Math.round(t.transform[5] / 2); if (!lines.has(yk)) lines.set(yk, []); lines.get(yk).push([t.transform[4], t.str]); });
      out += [...lines.entries()].sort((a, b) => b[0] - a[0]).map(([, it]) => it.sort((a, b) => a[0] - b[0]).map((x) => x[1]).join(' ').replace(/\s+/g, ' ').trim()).filter(Boolean).join('\n') + '\n';
    }
    return out;
  }
  const normAcc = (s) => String(s || '').toUpperCase().replace(/[^A-Z0-9]/g, '');
  const dmy = (s) => { const m = /(\d{2})\/(\d{2})\/(\d{4})/.exec(s || ''); return m ? `${m[3]}-${m[2]}-${m[1]}` : ''; };
  const dayBefore = (iso) => { const d = new Date(`${iso}T00:00:00Z`); d.setUTCDate(d.getUTCDate() - 1); return d.toISOString().slice(0, 10); };
  // readers per provider; anything else is matched by account no. and keyed in
  const READERS = [
    { name: 'SAJ', test: (t) => /RANHILL SAJ/i.test(t), read: (t) => {
      const j = /JUMLAH BIL SEMASA\s+(\d{2}\/\d{2}\/\d{4})\s+([\d,]+\.\d{2})\s+(\d{2}\/\d{2}\/\d{4})/.exec(t);
      const r = { acc: (/(\d{8})-?(N\d{7})/.exec(t) || []).slice(1).join(''), bill_date: j ? dmy(j[1]) : '', base_amount: j ? Number(j[2].replace(/,/g, '')) : null, pay_before: j ? dmy(j[3]) : '',
        arrears: Number(((/TUNGGAKAN\s+([\d,]+\.\d{2})/.exec(t) || [])[1] || '0').replace(/,/g, '')), usage: Number((/PENGGUNAAN AIR\s+([\d.]+)/.exec(t) || [])[1] ?? NaN) };
      const mt = /(SAJ\w+)\s+(\d{2}\/\d{2}\/\d{4})\s+(\d+)\s+[\d.]+\s*\n\s*(\d{2}\/\d{2}\/\d{4})\s+(\d+)/.exec(t);
      r.bill = { provider: 'SAJ', meter: mt?.[1], read_to: mt?.[3], read_to_date: mt?.[2], read_from: mt?.[5], read_from_date: mt?.[4], days: Number((/BILANGAN HARI\s+(\d+)/.exec(t) || [])[1]) || null, deposit: (/DEPOSIT:\s*([\d.,]+)/.exec(t) || [])[1], tariff: (/JENIS TARIF\s*:\s*(\d+)/.exec(t) || [])[1], pay_before: r.pay_before };
      if (r.pay_before) r.due_on = dayBefore(r.pay_before);
      if (isNaN(r.usage)) r.usage = null;
      return r; } },
  ];
  async function readBill(file) {
    const row = { file, name: file.name, status: 'unread', include: true };
    if (!/pdf$/i.test(file.type || file.name)) { row.status = 'manual'; row.why = 'Photo: key in the amounts'; return row; }
    let t = '';
    try { t = await pdfText(file); } catch (e) { row.status = 'manual'; row.why = `Could not open the PDF (${e.message})`; return row; }
    if (t.replace(/\s/g, '').length < 40) { row.status = 'manual'; row.why = 'Scanned PDF (no text): key in the amounts'; return row; }
    const rd = READERS.find((x) => x.test(t)); const got = rd ? rd.read(t) : {};
    Object.assign(row, got, { provider: rd?.name || '' });
    const flat = normAcc(t);
    let it = got.acc ? S.items.find((i) => normAcc(i.account_no) === normAcc(got.acc)) : null;
    if (!it) it = S.items.filter((i) => normAcc(i.account_no).length >= 8).find((i) => flat.includes(normAcc(i.account_no)));
    row.item_id = it?.id || ''; row.period = (row.bill_date || S.today).slice(0, 7) + '-01';
    row.status = !it ? 'unknown' : row.base_amount == null ? 'manual' : 'ok';
    if (!it) row.why = got.acc ? `Account ${got.acc} is not in Bills Set-up` : 'No known account no. found in the PDF';
    else if (row.base_amount == null) row.why = 'Matched by account no.; this bill type cannot be read yet: key in the amount';
    return row;
  }
  async function uploadPage(item, el) {
    const C = X(); await setup(true);
    let rows = []; let known = new Map();
    el.innerHTML = `${C.pageHead(item)}<section class="card"><div class="bl-drop" id="bl-drop"><p><b>Drop bill PDFs here</b> or</p><label class="btn primary">${ic('download')} Choose files<input type="file" id="bl-files" multiple accept="application/pdf,image/*" hidden></label>
      <p class="muted small">Each PDF is read, matched to its bill by the account no., and put in its billing month (the month of the bill date). Readable now: SAJ. Other PDFs are matched by account no. and you key in the amount; scanned PDFs and photos are keyed in by hand. Nothing is saved until you press <b>Save bills</b>.</p></div>
      <div id="bl-up"></div></section>`;
    const itemOpts = (sel) => `<option value="">— choose the bill —</option>${tops().map((t) => { const its = S.items.filter((i) => top(i.category_id)?.id === t.id && i.status !== 'ended'); return its.length ? `<optgroup label="${esc(t.name)}">${its.map((i) => `<option value="${i.id}" ${sel === i.id ? 'selected' : ''}>${esc(i.name)}${i.account_no ? ` · ${esc(i.account_no)}` : ''}</option>`).join('')}</optgroup>` : ''; }).join('')}`;
    const refreshKnown = async () => {
      const ps = [...new Set(rows.map((r) => r.period).filter(Boolean))]; known = new Map();
      for (const p of ps) { const M = await rpc('cms_bills_month', { p_period: p, p_view: 'bill' }); M.rows.forEach((r) => { if (r.payment) known.set(`${r.item_id}|${p}`, r.payment.status); }); }
    };
    const state = (r) => { if (!r.item_id) return ['unknown', r.why ? `${r.why} — choose the bill` : 'Choose the bill']; const k = known.get(`${r.item_id}|${r.period}`);
      if (k === 'billed') return ['update', 'Bill already in: will be updated']; if (k) return ['attach', 'Already paid: the PDF and missing details are added'];
      if (r.base_amount == null || r.base_amount === '') return ['manual', r.why || 'Key in the amount']; return ['new', 'New bill']; };
    const draw = () => {
      const box = el.querySelector('#bl-up'); if (!rows.length) { box.innerHTML = ''; return; }
      const dup = new Map(); rows.forEach((r) => { if (r.item_id) dup.set(`${r.item_id}|${r.period}`, (dup.get(`${r.item_id}|${r.period}`) || 0) + 1); });
      box.innerHTML = `<div class="table-wrap no-freeze"><table class="data bl-upt"><thead><tr><th></th><th>File</th><th>Bill</th><th>Billing month</th><th class="num">Bill amount</th><th class="num">Arrears</th><th>Bill date</th><th>Pay by</th><th class="num">Usage</th><th>Check</th></tr></thead><tbody>
        ${rows.map((r, k) => { const [s, why] = state(r); const d2 = r.item_id && dup.get(`${r.item_id}|${r.period}`) > 1;
          return `<tr data-k="${k}"><td><input type="checkbox" data-inc ${r.include ? 'checked' : ''} aria-label="Include"></td><td class="small">${esc(r.name)}${r.provider ? ` <span class="tag xs">${esc(r.provider)}</span>` : ''}</td>
          <td><select data-f="item_id">${itemOpts(r.item_id)}</select></td><td><input type="month" data-f="period" value="${esc((r.period || '').slice(0, 7))}" data-noclear></td>
          <td class="num"><input data-f="base_amount" inputmode="decimal" value="${r.base_amount != null ? esc(r.base_amount) : ''}" class="bl-uin"></td><td class="num"><input data-f="arrears" inputmode="decimal" value="${r.arrears ? esc(r.arrears) : ''}" class="bl-uin"></td>
          <td><input type="date" data-f="bill_date" value="${esc(r.bill_date || '')}"></td><td><input type="date" data-f="due_on" value="${esc(r.due_on || '')}"></td><td class="num"><input data-f="usage" inputmode="decimal" value="${r.usage != null ? esc(r.usage) : ''}" class="bl-uin"></td>
          <td><span class="tag xs ${s === 'new' ? 'ok' : s === 'update' || s === 'attach' ? 'src' : 'warn'}">${esc(why)}</span>${d2 ? ' <span class="tag bad xs">twice in this upload</span>' : ''}</td></tr>`; }).join('')}</tbody></table></div>
        <div class="btn-row"><button type="button" class="btn primary" data-save>Save bills</button><button type="button" class="btn ghost" data-clear>Clear the list</button><span class="muted small">${rows.filter((r) => r.include && state(r)[0] !== 'unknown' && state(r)[0] !== 'manual').length} of ${rows.length} ready</span></div>`;
      box.querySelectorAll('tr[data-k]').forEach((tr) => { const r = rows[Number(tr.dataset.k)];
        tr.querySelector('[data-inc]').addEventListener('change', (e) => { r.include = e.target.checked; draw(); });
        tr.querySelectorAll('[data-f]').forEach((x) => x.addEventListener('change', async () => { const f = x.dataset.f; let v = x.value;
          if (f === 'period') v = v ? `${v}-01` : ''; if (['base_amount', 'arrears', 'usage'].includes(f)) v = v.trim() === '' ? null : num(v); r[f] = v;
          if (f === 'item_id' || f === 'period') await refreshKnown(); draw(); })); });
      box.querySelector('[data-clear]').addEventListener('click', () => { rows = []; draw(); });
      box.querySelector('[data-save]').addEventListener('click', async (e) => {
        const btn = e.currentTarget; const todo = rows.filter((r) => r.include && ['new', 'update', 'attach'].includes(state(r)[0]));
        if (!todo.length) { C.toast('Nothing ready to save', 'err'); return; }
        btn.disabled = true; let n = 0; const errs = [];
        for (const r of todo) {
          try { const id = await rpc('cms_bills_bill', { p: { item_id: r.item_id, period: r.period, base_amount: r.base_amount, arrears: r.arrears ?? '', bill_date: r.bill_date || '', due_on: r.due_on || '', usage: r.usage ?? '', bill: r.bill, source: 'manual', note: r.provider ? `${r.provider} bill (PDF read)` : '' } });
            await uploadFiles(r.item_id, r.period, id, [r.file], 'bill'); r.done = true; n++; } catch (x) { errs.push(`${r.name}: ${x.message}`); }
        }
        rows = rows.filter((r) => !r.done); btn.disabled = false; await refreshKnown(); draw(); loadReminders();
        C.toast(`${n} bill${n === 1 ? '' : 's'} saved${errs.length ? `; ${errs.length} not saved` : ''}`, errs.length ? 'err' : undefined);
        if (errs.length) C.modal({ title: 'Not saved', ok: null, cancel: 'Close', body: `<ul>${errs.map((x) => `<li>${esc(x)}</li>`).join('')}</ul>` });
      });
      wireFits();
    };
    const wireFits = () => C.fitTables?.();
    const add = async (files) => {
      const box = el.querySelector('#bl-up'); box.insertAdjacentHTML('afterbegin', `<p class="muted" id="bl-reading">Reading ${files.length} file(s)…</p>`);
      for (const f of files) rows.push(await readBill(f));
      await refreshKnown(); el.querySelector('#bl-reading')?.remove(); draw();
    };
    el.querySelector('#bl-files').addEventListener('change', (e) => { add([...e.target.files]).catch((x) => C.toast(x.message, 'err')); e.target.value = ''; });
    const drop = el.querySelector('#bl-drop');
    ['dragover', 'dragenter'].forEach((ev) => drop.addEventListener(ev, (e) => { e.preventDefault(); drop.classList.add('on'); }));
    ['dragleave', 'drop'].forEach((ev) => drop.addEventListener(ev, (e) => { e.preventDefault(); drop.classList.remove('on'); }));
    drop.addEventListener('drop', (e) => add([...e.dataTransfer.files]).catch((x) => C.toast(x.message, 'err')));
  }
  // ================================================================ PAGE: Payment Calendar
  const FC = { p: null };
  async function calendarPage(item, el) {
    const C = X(); await setup(); if (!FC.p) FC.p = thisMonth();
    el.innerHTML = `${C.pageHead(item)}<section class="card" id="bl-cal">${C.loading()}</section>`;
    const load = async () => {
      const M = await rpc('cms_bills_month', { p_period: FC.p, p_view: 'due' });
      const [y, m] = FC.p.split('-').map(Number); const days = new Date(Date.UTC(y, m, 0)).getUTCDate(); const first = (new Date(Date.UTC(y, m - 1, 1)).getUTCDay() + 6) % 7;
      const byDay = new Map(); const noDay = [];
      M.rows.forEach((r) => { if (r.due_date) { const d = Number(r.due_date.slice(8, 10)); if (!byDay.has(d)) byDay.set(d, []); byDay.get(d).push(r); } else noDay.push(r); });
      const chip = (r) => `<button type="button" class="bl-chip st-${esc(r.status)}" data-pay="${esc(r.item_id)}" title="${esc(`${r.name} · ${ST[r.status]?.[0] || r.status}${r.expected != null ? ` · RM ${m2(r.expected)}` : ''}`)}"><i style="background:${esc(colorOf(r.category_id))}"></i><em>${esc(r.name)}</em><span>${r.payment?.amount != null ? m0(r.payment.amount) : r.expected != null ? m0(r.expected) : ''}</span></button>`;
      let cells = ''; for (let i = 0; i < first; i++) cells += '<div class="bl-day empty"></div>';
      for (let d = 1; d <= days; d++) {
        const iso = `${FC.p.slice(0, 8)}${P2(d)}`; const its = byDay.get(d) || []; const due = its.filter((r) => !r.payment).reduce((s, r) => s + Number(r.expected || 0), 0);
        cells += `<div class="bl-day ${iso === S.today ? 'today' : ''}"><div class="bl-dn">${d}${due ? `<span>RM ${m0(due)}</span>` : ''}</div>${its.map(chip).join('')}</div>`;
      }
      el.querySelector('#bl-cal').innerHTML = `<div class="toolbar"><div class="bl-month"><button type="button" class="icon-btn sm" data-mv="-1" aria-label="Previous month">‹</button><b class="bl-mt">${esc(ml(FC.p, true))}</b><button type="button" class="icon-btn sm" data-mv="1" aria-label="Next month">›</button></div>
          <div class="bl-legend"><span><i class="st st-overdue"></i>Overdue</span><span><i class="st st-due_soon"></i>Due soon</span><span><i class="st st-upcoming"></i>Upcoming</span><span><i class="st st-paid"></i>Paid</span></div></div>
        <div class="bl-cal"><div class="bl-wd">Mon</div><div class="bl-wd">Tue</div><div class="bl-wd">Wed</div><div class="bl-wd">Thu</div><div class="bl-wd">Fri</div><div class="bl-wd">Sat</div><div class="bl-wd">Sun</div>${cells}</div>
        ${noDay.length ? `<h4 class="bl-h">No fixed due day</h4><div class="bl-nodays">${noDay.map(chip).join('')}</div>` : ''}`;
      el.querySelectorAll('[data-mv]').forEach((b) => b.addEventListener('click', () => { FC.p = addM(FC.p, Number(b.dataset.mv)); load(); }));
      el.querySelectorAll('[data-pay]').forEach((b) => b.addEventListener('click', () => { const r = M.rows.find((x) => x.item_id === b.dataset.pay); if (S.can.record && r.varies && !r.payment) billDialog(r, load); else if (S.can.record || (S.can.edit && r.payment)) payDialog(r, r.period, load); else itemDialog(r.item_id); }));
    };
    try { await load(); } catch (e) { el.querySelector('#bl-cal').innerHTML = C.errorCard(e.message); C.wireRetry(el); }
  }

  // ================================================================ PAGE: Reports & Charts
  const FR = { y: null, y0: null, tab: 'over', util: null, metric: 'amount', a: null, b: null, f: { years: [], months: [], cos: [], cats: [], prems: [], items: [], status: [] }, c: { x: 'month', s: 'year', measure: 'amount', chart: 'line' } };
  const FIRST_YEAR = 2022;
  async function reportsPage(item, el) {
    const C = X(); await setup(true);
    el.innerHTML = `${C.pageHead(item)}<div id="bl-rep">${C.loading()}</div>`;
    let D = null; let loadedY = null;
    const load = async () => { D = await rpc('cms_bills_data', { p_from: `${FIRST_YEAR}-01-01`, p_to: `${yearOf(thisMonth())}-12-01` }); loadedY = true; draw(); };
    const draw = () => {
      // filters (several values each; none ticked = all) apply to every tab; tabs that show one year use the latest ticked year
      const F = FR.f; const has = (a, v) => !a.length || a.includes(v);
      const yrs = F.years.length ? [...F.years].map(Number).sort((a, b) => a - b) : null;
      FR.y = yrs ? yrs[yrs.length - 1] : yearOf(thisMonth()); FR.y0 = yrs && yrs.length > 1 ? yrs[yrs.length - 2] : FR.y - 1;
      const items = S.items.filter((i) => has(F.cos, i.company_code) && (!F.cats.length || F.cats.includes(i.category_id) || F.cats.includes(top(i.category_id)?.id))
        && has(F.prems, i.premises_id || '') && has(F.items, i.id) && has(F.status, i.status));
      const itemIds = new Set(items.map((i) => i.id));
      const inM = (p) => has(F.months, Number(p.slice(5, 7)));
      const pays = D.payments.filter((y) => itemIds.has(y.i)); const PM = new Map(pays.map((y) => [`${y.i}|${y.p}`, y]));
      const months = (y) => Array.from({ length: 12 }, (_, i) => mk(y, i + 1)).filter(inM);
      const upTo = (p) => Number(p.slice(5, 7)) <= (FR.y === yearOf(thisMonth()) ? Number(thisMonth().slice(5, 7)) : 12);
      const amt = (i, p) => { const y = PM.get(`${i}|${p}`); return y && y.a != null ? Number(y.a) : 0; };
      const sumBy = (filter, p) => items.filter(filter).reduce((s, it) => s + amt(it.id, p), 0);
      const T = [['over', 'Overview'], ['multi', 'Compare'], ['util', 'Utilities'], ['cmp', 'Month comparison'], ['grid', 'Year grid'], ['prem', 'By premises'], ['loan', 'Loans'], ['rent', 'Rentals']];
      let html = ''; let table = null;   // table = { title, head, rows, foot } for Excel / Print
      const cell = (v) => (v ? m2(v) : '');
      if (FR.tab === 'over') {
        const ms = months(FR.y); const tp = tops();
        const series = tp.map((t) => ({ name: t.name, color: t.color || '#8a94a6', values: ms.map((p) => sumBy((it) => top(it.category_id)?.id === t.id, p)) })).filter((s) => s.values.some((v) => v));
        const tot = ms.map((p) => sumBy(() => true, p)); const ytd = ms.reduce((a, p, i) => a + (upTo(p) ? tot[i] : 0), 0); const nM = ms.filter(upTo).length || 1;
        const prevYtd = months(FR.y0).filter((p) => upTo(`${FR.y}${p.slice(4)}`)).reduce((s, p) => s + sumBy(() => true, p), 0);
        const big = series.map((s) => [s.name, s.values.reduce((a, b) => a + b, 0)]).sort((a, b) => b[1] - a[1])[0];
        table = { title: `Bills by category · ${FR.y}`, head: ['Category', ...ms.map(mon), 'Total'], rows: tp.flatMap((t) => { const sb = subs(t.id); const lines = [t, ...sb].map((c) => { const vals = ms.map((p) => sumBy((it) => (c.parent_id ? it.category_id === c.id : it.category_id === c.id || (!sb.length && top(it.category_id)?.id === t.id)), p)); return [c.parent_id ? `   ${c.name}` : `${t.name}${sb.length ? ' (general)' : ''}`, ...vals, vals.reduce((a, b) => a + b, 0)]; }).filter((r) => r.slice(1).some((v) => v)); const tv = ms.map((p) => sumBy((it) => top(it.category_id)?.id === t.id, p)); return tv.some((v) => v) ? [[`${t.name} total`, ...tv, tv.reduce((a, b) => a + b, 0)], ...(sb.length ? lines : [])] : []; }),
          foot: ['Total', ...tot, tot.reduce((a, b) => a + b, 0)] };
        html = `<section class="kpis small bl-kpis" style="grid-template-columns:repeat(4,minmax(0,1fr))">
            <div class="kpi blue"><span class="kpi-ic">${ic('wallet')}</span><div><span class="kpi-label">${FR.y === yearOf(thisMonth()) ? 'Year to date' : `Total ${FR.y}`}</span><b class="kpi-val">RM ${m0(ytd)}</b><span class="kpi-note">${esc(ms.filter(upTo).length ? `${mon(ms[0])}–${mon(ms.filter(upTo).slice(-1)[0])}` : '')}</span></div></div>
            <div class="kpi ${ytd > prevYtd ? 'orange' : 'green'}"><span class="kpi-ic">${ic('trend')}</span><div><span class="kpi-label">vs same months ${FR.y0}</span><b class="kpi-val">${prevYtd ? pct(((ytd - prevYtd) / prevYtd) * 100) : '—'}</b><span class="kpi-note">RM ${m0(prevYtd)} in ${FR.y0}</span></div></div>
            <div class="kpi violet"><span class="kpi-ic">${ic('calendar')}</span><div><span class="kpi-label">Monthly average</span><b class="kpi-val">RM ${m0(ytd / nM)}</b><span class="kpi-note">over ${nM} month${nM === 1 ? '' : 's'}</span></div></div>
            <div class="kpi green"><span class="kpi-ic">${ic('chart')}</span><div><span class="kpi-label">Largest category</span><b class="kpi-val">${esc(big ? big[0] : '—')}</b><span class="kpi-note">${big ? `RM ${m0(big[1])}` : ''}</span></div></div></section>
          <h4 class="bl-h">Paid each month by category · ${FR.y}</h4>${barChart({ labels: ms.map(mon), series, stacked: true })}`;
      } else if (FR.tab === 'multi') {
        const r = compareData(items, pays, yrs, inM); table = r.table; html = r.html; REP_CHART = r.chart;
      } else if (FR.tab === 'util') {
        const uc = S.categories.filter((c) => c.kind === 'utility' && c.parent_id); if (!FR.util || !IDX.cat.get(FR.util)) FR.util = (uc[0] || {}).id;
        const its = items.filter((it) => it.category_id === FR.util); const unit = (IDX.cat.get(FR.util) || {}).usage_unit || its.find((i) => i.usage_unit)?.usage_unit || '';
        const hasU = its.some((i) => i.track_usage); const useU = hasU && FR.metric === 'usage';
        const val = (it, p) => { const y = PM.get(`${it.id}|${p}`); if (!y) return null; return useU ? (y.u != null ? Number(y.u) : null) : (y.a != null ? Number(y.a) : null); };
        const ms = months(FR.y); const mp = months(FR.y0);
        const totY = ms.map((p) => its.reduce((s, it) => s + (val(it, p) || 0), 0)); const totP = mp.map((p) => its.reduce((s, it) => s + (val(it, p) || 0), 0));
        const max = Math.max(0, ...its.flatMap((it) => ms.map((p) => val(it, p) || 0)));
        const ap = Number(set('anomaly_pct', 30)); const an = Number(set('anomaly_months', 6)); const flags = [];
        its.forEach((it) => ms.forEach((p) => { const v = val(it, p); if (v == null) return; const prev = []; for (let k = 1; k <= an; k++) { const q = val(it, addM(p, -k)); if (q != null) prev.push(q); } if (prev.length >= 3) { const avg = prev.reduce((a, b) => a + b, 0) / prev.length; if (avg > 0 && v > avg * (1 + ap / 100)) flags.push([it, p, v, avg]); } }));
        const label = (it) => premCode(it.premises_id) || it.name;
        table = { title: `${(IDX.cat.get(FR.util) || {}).name || 'Utility'} · ${useU ? `usage (${unit})` : 'RM'} · ${FR.y}`, head: ['Premises / bill', ...ms.map(mon), 'Total', `Same months ${FR.y0}`, 'Change'],
          rows: its.map((it) => { const v = ms.map((p) => val(it, p) || 0); const t = v.reduce((a, b) => a + b, 0); const tp = mp.filter((q) => upTo(`${FR.y}${q.slice(4)}`)).map((q) => val(it, q) || 0).reduce((a, b) => a + b, 0); const ty = ms.reduce((a, q, k) => a + (upTo(q) ? v[k] : 0), 0); return [`${label(it)} · ${it.name}`, ...v, t, tp, tp ? `${Math.round(((ty - tp) / tp) * 100)}%` : '']; }),
          foot: ['Total', ...totY, totY.reduce((a, b) => a + b, 0), mp.reduce((a, q, k) => a + (upTo(`${FR.y}${q.slice(4)}`) ? totP[k] : 0), 0), ''], usage: useU };
        const cpu = hasU ? ms.map((p) => { const a = its.reduce((s, it) => s + amt(it.id, p), 0); const u = its.reduce((s, it) => s + Number(PM.get(`${it.id}|${p}`)?.u || 0), 0); return u ? a / u : null; }) : null;
        html = `<div class="toolbar"><select id="bl-util" aria-label="Utility">${uc.map((c) => `<option value="${c.id}" ${FR.util === c.id ? 'selected' : ''}>${esc(c.name)}</option>`).join('')}</select>
            ${hasU ? `<div class="seg">${[['amount', 'RM'], ['usage', `Usage (${esc(unit || 'units')})`]].map(([k, l]) => `<button type="button" data-metric="${k}" class="${FR.metric === k ? 'on' : ''}">${l}</button>`).join('')}</div>` : '<span class="muted small">Usage is not recorded for these bills (switch it on per bill in Set-up).</span>'}</div>
          <h4 class="bl-h">${FR.y} against ${FR.y0}, all premises</h4>${barChart({ labels: ms.map(mon), series: [{ name: String(FR.y0), color: '#9dc8f7', values: totP }, { name: String(FR.y), color: '#2370cd', values: totY }], unit: useU ? 'u' : 'RM' })}
          <h4 class="bl-h">Each premises by month · ${FR.y} <small class="muted">(darker = higher)</small></h4>
          <div class="table-wrap no-freeze"><table class="data bl-heat"><thead><tr><th>Premises</th>${ms.map((p) => `<th class="num">${mon(p)}</th>`).join('')}<th class="num">Total</th></tr></thead><tbody>
            ${its.map((it) => `<tr><td><b>${esc(label(it))}</b><small class="sub">${esc(it.name)}</small></td>${ms.map((p) => { const v = val(it, p); return `<td class="num" style="${heat(v, max)}">${v != null ? (useU ? m0(v) : m0(v)) : ''}</td>`; }).join('')}<td class="num"><b>${m0(ms.reduce((s, p) => s + (val(it, p) || 0), 0))}</b></td></tr>`).join('') || `<tr><td colspan="14" class="muted">No bills in this category.</td></tr>`}</tbody></table></div>
          ${cpu ? `<h4 class="bl-h">Cost per ${esc(unit || 'unit')} (RM)</h4><div class="table-wrap no-freeze"><table class="data"><thead><tr>${ms.map((p) => `<th class="num">${mon(p)}</th>`).join('')}</tr></thead><tbody><tr>${cpu.map((v) => `<td class="num">${v ? v.toFixed(3) : ''}</td>`).join('')}</tr></tbody></table></div>` : ''}
          <h4 class="bl-h">Unusual months (${ap}% above the ${an}-month average)</h4>${flags.length ? `<div class="table-wrap no-freeze"><table class="data"><thead><tr><th>Premises</th><th>Month</th><th class="num">${useU ? esc(unit) : 'RM'}</th><th class="num">Average</th><th class="num">Above</th></tr></thead><tbody>${flags.map(([it, p, v, a]) => `<tr><td>${esc(label(it))} · ${esc(it.name)}</td><td>${esc(ml(p))}</td><td class="num">${useU ? m0(v) : m2(v)}</td><td class="num">${useU ? m0(a) : m2(a)}</td><td class="num"><span class="tag bad xs">${pct(((v - a) / a) * 100)}</span></td></tr>`).join('')}</tbody></table></div>` : '<p class="muted small">None.</p>'}`;
      } else if (FR.tab === 'cmp') {
        const opts = []; for (let p = [mk(FR.y, 12), thisMonth()].sort()[0]; p >= mk(FIRST_YEAR, 1); p = addM(p, -1)) opts.push(p);
        if (!FR.a || !opts.includes(FR.a)) FR.a = FR.y === yearOf(thisMonth()) ? thisMonth() : mk(FR.y, 12);
        if (!FR.b || !opts.includes(FR.b)) FR.b = addM(FR.a, -1);
        const rows = []; let ta = 0; let tb = 0;
        tops().forEach((t) => { const its = items.filter((it) => top(it.category_id)?.id === t.id).filter((it) => PM.has(`${it.id}|${FR.a}`) || PM.has(`${it.id}|${FR.b}`)); if (!its.length) return;
          let sa = 0; let sb = 0; const lines = its.map((it) => { const a = amt(it.id, FR.a); const b = amt(it.id, FR.b); sa += a; sb += b; return [`   ${it.name}${it.premises_id ? ` (${premCode(it.premises_id)})` : ''}`, a, b, a - b, b ? `${Math.round(((a - b) / b) * 100)}%` : '']; });
          rows.push([t.name, sa, sb, sa - sb, sb ? `${Math.round(((sa - sb) / sb) * 100)}%` : ''], ...lines); ta += sa; tb += sb; });
        table = { title: `Month comparison · ${ml(FR.a, true)} against ${ml(FR.b, true)}`, head: ['Bill', ml(FR.a), ml(FR.b), 'Difference', 'Change'], rows, foot: ['Total', ta, tb, ta - tb, tb ? `${Math.round(((ta - tb) / tb) * 100)}%` : ''] };
        html = `<div class="toolbar"><label>Compare <select id="bl-a">${opts.map((p) => `<option value="${p}" ${FR.a === p ? 'selected' : ''}>${esc(ml(p, true))}</option>`).join('')}</select></label>
            <label>with <select id="bl-b">${opts.map((p) => `<option value="${p}" ${FR.b === p ? 'selected' : ''}>${esc(ml(p, true))}</option>`).join('')}</select></label>
            <button type="button" class="btn sm ghost" data-prev>Previous month</button><button type="button" class="btn sm ghost" data-ly>Same month last year</button></div>
          ${barChart({ labels: tops().map((t) => t.name), series: [{ name: ml(FR.b), color: '#9dc8f7', values: tops().map((t) => items.filter((it) => top(it.category_id)?.id === t.id).reduce((s, it) => s + amt(it.id, FR.b), 0)) }, { name: ml(FR.a), color: '#2370cd', values: tops().map((t) => items.filter((it) => top(it.category_id)?.id === t.id).reduce((s, it) => s + amt(it.id, FR.a), 0)) }], height: 200 })}`;
      } else if (FR.tab === 'grid') {
        const ms = months(FR.y); const rows = [];
        tops().forEach((t) => { const its = items.filter((it) => top(it.category_id)?.id === t.id && ms.some((p) => PM.has(`${it.id}|${p}`) || (dueIn(it, p) && it.status !== 'paused'))); if (!its.length) return;
          rows.push({ g: t.name, color: t.color });
          its.forEach((it) => rows.push({ it, vals: ms.map((p) => { const y = PM.get(`${it.id}|${p}`); return y ? (y.s === 'skipped' ? '—' : y.a != null ? Number(y.a) : '✓') : ''; }), un: ms.map((p) => PM.get(`${it.id}|${p}`)?.s === 'billed') }));
          rows.push({ sub: t.name, vals: ms.map((p) => its.reduce((s, it) => s + amt(it.id, p), 0)) }); });
        const tot = ms.map((p) => items.reduce((s, it) => s + amt(it.id, p), 0));
        const rt = (v) => v.reduce((s, x) => s + (typeof x === 'number' ? x : 0), 0);
        table = { title: `Year grid · ${FR.y}`, head: ['Bill', 'Account no.', ...ms.map(mon), 'Total'], rows: rows.map((r) => (r.g ? [r.g] : r.sub ? [`${r.sub} total`, '', ...r.vals, rt(r.vals)] : [`   ${r.it.name}`, r.it.account_no || '', ...r.vals, rt(r.vals)])), foot: ['Total', '', ...tot, rt(tot)], groups: true };
        html = `<div class="table-wrap"><table class="data bl-grid"><thead><tr><th>Bill</th>${ms.map((p) => `<th class="num">${mon(p)}</th>`).join('')}<th class="num">Total</th></tr></thead><tbody>
          ${rows.map((r) => (r.g ? `<tr class="bl-grp"><td colspan="14"><i style="background:${esc(r.color || '#8a94a6')}"></i><b>${esc(r.g)}</b></td></tr>`
            : r.sub ? `<tr class="bl-subt"><td>${esc(r.sub)} total</td>${r.vals.map((v) => `<td class="num">${cell(v)}</td>`).join('')}<td class="num">${cell(rt(r.vals))}</td></tr>`
            : `<tr><td><button type="button" class="linkish" data-item="${esc(r.it.id)}">${esc(r.it.name)}</button><small class="sub">${esc([premCode(r.it.premises_id), r.it.account_no].filter(Boolean).join(' · '))}</small></td>${r.vals.map((v, vi) => `<td class="num ${v === '✓' ? 'ok-txt' : ''} ${r.un?.[vi] ? 'bl-unpaid' : ''}">${typeof v === 'number' ? m2(v) : esc(v)}</td>`).join('')}<td class="num"><b>${rt(r.vals) ? m2(rt(r.vals)) : ''}</b></td></tr>`)).join('')}
          </tbody><tfoot><tr><th>Total</th>${tot.map((v) => `<th class="num">${m2(v)}</th>`).join('')}<th class="num">${m2(rt(tot))}</th></tr></tfoot></table></div>
          <p class="muted small">✓ = paid, amount not recorded · — = no payment that month · <i class="bl-unpaid">italic</i> = bill received, not paid yet · blank = nothing recorded.</p>`;
      } else if (FR.tab === 'prem') {
        const ms = months(FR.y); const tp = tops();
        const P = [...S.premises, { id: '', code: '—', name: 'No premises' }];
        const rows = P.map((p) => { const vals = tp.map((t) => items.filter((it) => (it.premises_id || '') === p.id && top(it.category_id)?.id === t.id).reduce((s, it) => s + ms.reduce((a, q) => a + amt(it.id, q), 0), 0)); return [`${p.code} · ${p.name}`, ...vals, vals.reduce((a, b) => a + b, 0)]; }).filter((r) => r[r.length - 1]);
        table = { title: `Cost by premises · ${FR.y}`, head: ['Premises', ...tp.map((t) => t.name), 'Total'], rows, foot: ['Total', ...tp.map((_, i) => rows.reduce((s, r) => s + r[i + 1], 0)), rows.reduce((s, r) => s + r[r.length - 1], 0)] };
        html = `<h4 class="bl-h">Total cost per premises · ${FR.y}</h4>${hbars(rows.map((r) => [r[0], r[r.length - 1]]).sort((a, b) => b[1] - a[1]))}`;
      } else if (FR.tab === 'loan') {
        const its = items.filter((it) => kindOf(it) === 'loan');
        const rows = its.map((it) => { const d = it.details || {}; const inst = Number(it.expected_amount || 0); const last = d.last_due || it.end_date; const first = d.first_due || it.start_date;
          const left = last ? Math.max(0, mIdx(`${last.slice(0, 7)}-01`) - mIdx(thisMonth()) + (PM.has(`${it.id}|${thisMonth()}`) ? 0 : 1)) : null;
          const rec = pays.filter((y) => y.i === it.id && ['paid', 'part', 'paid_unknown'].includes(y.s)).length;
          return [it.name, d.lender || it.provider || '', d.asset || '', inst, d.financed != null ? Number(d.financed) : '', d.tenure || '', first ? C.dShort(first) : '', last ? C.dShort(last) : '', left ?? '', left != null ? left * inst : '', rec]; });
        table = { title: 'Loans and hire purchase', head: ['Loan', 'Lender', 'Asset', 'Instalment', 'Financed', 'Tenure (months)', 'First', 'Last', 'Instalments left', 'Still to pay (est.)', 'Recorded payments'], rows, foot: ['Total', '', '', rows.reduce((s, r) => s + (Number(r[3]) || 0), 0), rows.reduce((s, r) => s + (Number(r[4]) || 0), 0), '', '', '', '', rows.reduce((s, r) => s + (Number(r[9]) || 0), 0), ''] };
        html = `<p class="muted small">Instalments left and the amount still to pay are counted from the last instalment date on each loan (Set-up › the loan's details) and the usual instalment.</p>`;
      } else {
        const its = items.filter((it) => kindOf(it) === 'rental');
        const rows = its.map((it) => { const d = it.details || {}; const end = d.tenancy_end || it.end_date; const left = end ? daysBetween(S.today, end) : null;
          const lastRate = D.rates.filter((r) => r.i === it.id && r.why !== 'Starting amount').sort((a, b) => (a.from < b.from ? 1 : -1))[0];
          return [premLabel(it.premises_id), it.name, it.payee_hidden ? '(hidden)' : (d.landlord || it.account_name || ''), Number(it.expected_amount || 0), d.tenancy_start ? C.dShort(d.tenancy_start) : '', end ? C.dShort(end) : '', left != null ? (left < 0 ? 'ended' : `${left} days`) : '',
            d.deposit_rent != null ? Number(d.deposit_rent) : '', d.deposit_utility != null ? Number(d.deposit_utility) : '', d.stamped || '', lastRate ? `${ml(lastRate.from)}: RM ${m2(lastRate.a)}` : '', it.status]; });
        table = { title: 'Rent roll', head: ['Premises', 'Bill', 'Landlord', 'Monthly rent', 'Tenancy starts', 'Tenancy ends', 'Time left', 'Rental deposit', 'Utility deposit', 'Stamped', 'Last rent change', 'Status'], rows,
          foot: ['Total', '', '', rows.filter((r) => r[11] === 'active').reduce((s, r) => s + r[3], 0), '', '', '', rows.reduce((s, r) => s + (Number(r[7]) || 0), 0), rows.reduce((s, r) => s + (Number(r[8]) || 0), 0), '', '', ''] };
        html = `<p class="muted small">Rent for active tenancies: RM ${m2(table.foot[3])} a month · RM ${m2(table.foot[3] * 12)} a year.</p>`;
      }
      const tableHtml = table && FR.tab !== 'grid' && FR.tab !== 'multi' ? `<div class="table-wrap no-freeze"><table class="data"><thead><tr>${table.head.map((h, i) => `<th class="${i ? 'num' : ''}">${esc(h)}</th>`).join('')}</tr></thead><tbody>
          ${table.rows.map((r) => `<tr class="${/^\s{3}/.test(r[0]) ? 'bl-ind' : r.length === 1 ? 'bl-grp' : /total$/.test(r[0]) || (FR.tab === 'cmp' && !/^\s{3}/.test(r[0])) ? 'bl-subt' : ''}">${r.map((v, i) => `<td class="${i ? 'num' : ''}">${typeof v === 'number' ? (v === 0 ? '' : FR.tab === 'util' && FR.metric === 'usage' ? m0(v) : m2(v)) : esc(String(v).trim())}</td>`).join('')}</tr>`).join('') || `<tr><td colspan="${table.head.length}" class="muted">Nothing to show.</td></tr>`}</tbody>
          ${table.foot ? `<tfoot><tr>${table.foot.map((v, i) => `<th class="${i ? 'num' : ''}">${typeof v === 'number' ? (v === 0 ? '' : FR.tab === 'util' && FR.metric === 'usage' ? m0(v) : m2(v)) : esc(v)}</th>`).join('')}</tr></tfoot>` : ''}</table></div>` : '';
      el.querySelector('#bl-rep').innerHTML = `<section class="card"><div class="toolbar bl-filters">${filterBar()}
          ${Object.values(F).some((a) => a.length) ? '<button type="button" class="btn sm ghost" data-fclear>Clear filters</button>' : ''}
          <span style="flex:1"></span>${S.can.export ? `<button type="button" class="btn sm" data-xl>${ic('download')} Excel (all reports)</button><button type="button" class="btn sm" data-pr>${ic('download')} Print / PDF</button>` : ''}</div>
        <div class="seg ss-tabs">${T.map(([k, l]) => `<button type="button" data-tab="${k}" class="${FR.tab === k ? 'on' : ''}">${l}</button>`).join('')}</div>
        ${FR.tab !== 'multi' && FR.tab !== 'loan' && FR.tab !== 'rent' ? `<p class="muted small bl-fnote">${esc(`Showing ${FR.y}${yrs && yrs.length > 1 ? ` (latest ticked year), compared with ${FR.y0}` : ''}${filterSummary()}. Use Compare for several years side by side.`)}</p>` : ''}
        <div class="bl-repbody">${html}${tableHtml}</div></section>`;
      wireFilters(el.querySelector('.bl-filters'), draw);
      el.querySelector('[data-fclear]')?.addEventListener('click', () => { Object.keys(F).forEach((k) => { F[k] = []; }); draw(); });
      wireCompare(el, draw);
      el.querySelectorAll('[data-tab]').forEach((b) => b.addEventListener('click', () => { FR.tab = b.dataset.tab; draw(); }));
      el.querySelector('#bl-util')?.addEventListener('change', (e) => { FR.util = e.target.value; draw(); });
      el.querySelectorAll('[data-metric]').forEach((b) => b.addEventListener('click', () => { FR.metric = b.dataset.metric; draw(); }));
      el.querySelector('#bl-a')?.addEventListener('change', (e) => { FR.a = e.target.value; draw(); });
      el.querySelector('#bl-b')?.addEventListener('change', (e) => { FR.b = e.target.value; draw(); });
      el.querySelector('[data-prev]')?.addEventListener('click', () => { FR.b = addM(FR.a, -1); draw(); });
      el.querySelector('[data-ly]')?.addEventListener('click', () => { FR.b = addM(FR.a, -12); draw(); });
      el.querySelectorAll('[data-item]').forEach((b) => b.addEventListener('click', () => itemDialog(b.dataset.item, () => load())));
      el.querySelector('[data-pr]')?.addEventListener('click', () => printTable(table, FR.tab === 'multi' ? REP_CHART : ''));
      el.querySelector('[data-xl]')?.addEventListener('click', async (e) => {
        const btn = e.currentTarget; btn.disabled = true;
        try { const keep = FR.tab; const tabs = {}; for (const [k] of T) { FR.tab = k; draw(); tabs[k] = REP_LAST; } FR.tab = keep; draw(); await excelReport(Object.values(tabs).filter(Boolean)); }
        catch (x) { C.toast(x.message, 'err'); } finally { btn.disabled = false; }
      });
      REP_LAST = table; wireCharts(el);
    };
    try { await load(); } catch (e) { el.querySelector('#bl-rep').innerHTML = C.errorCard(e.message); C.wireRetry(el); }
    void loadedY;
  }
  let REP_LAST = null; let REP_CHART = '';
  // ---------------------------------------------------------------- report filters (several values per filter; none ticked = all)
  const MON = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  const siteOf = (premId) => { const p = IDX.prem.get(premId); return p && p.site_id ? S.sites.find((x) => x.id === p.site_id) : null; };
  function filterOpts(key) {
    if (key === 'years') { const o = []; for (let y = yearOf(thisMonth()); y >= FIRST_YEAR; y--) o.push({ v: String(y), l: String(y) }); return o; }
    if (key === 'months') return MON.map((m, i) => ({ v: i + 1, l: m }));
    if (key === 'cos') return S.companies.map((c) => ({ v: c.code, l: c.name }));
    if (key === 'status') return [{ v: 'active', l: 'Active' }, { v: 'ended', l: 'Ended' }, { v: 'paused', l: 'Paused' }];
    if (key === 'cats') return tops().flatMap((t) => [{ v: t.id, l: t.name, b: true }, ...subs(t.id).map((c) => ({ v: c.id, l: c.name, ind: true }))]);
    if (key === 'prems') {
      const o = []; S.sites.forEach((st) => { const ps = S.premises.filter((p) => p.site_id === st.id); if (ps.length) { o.push({ g: true, l: st.name, kids: ps.map((p) => p.id) }); ps.forEach((p) => o.push({ v: p.id, l: `${p.code} · ${p.name}`, ind: true })); } });
      const rest = S.premises.filter((p) => !p.site_id); if (rest.length) { o.push({ g: true, l: 'Not a CMS centre', kids: rest.map((p) => p.id) }); rest.forEach((p) => o.push({ v: p.id, l: `${p.code} · ${p.name}`, ind: true })); }
      o.push({ v: '', l: 'No premises (loans, mobile)' }); return o;
    }
    if (key === 'items') return tops().flatMap((t) => { const its = S.items.filter((i) => top(i.category_id)?.id === t.id).sort((a, b) => a.sort_order - b.sort_order || a.name.localeCompare(b.name)); return its.length ? [{ g: true, l: t.name, kids: its.map((i) => i.id) }, ...its.map((i) => ({ v: i.id, l: i.name, ind: true }))] : []; });
    return [];
  }
  const FLAB = { years: ['Years', 'All years'], months: ['Months', 'All months'], cos: ['Companies', 'All companies'], cats: ['Categories', 'All categories'], prems: ['Centre / premises', 'All centres & premises'], items: ['Bills', 'All bills'], status: ['Status', 'Any status'] };
  function fSum(key, st = FR.f) {
    const sel = st[key]; if (!sel.length) return FLAB[key][1];
    const names = filterOpts(key).filter((o) => !o.g && sel.map(String).includes(String(o.v))).map((o) => (key === 'prems' ? String(o.l).split(' · ')[0] : o.l));
    return names.length <= 3 ? names.join(', ') : `${FLAB[key][0]}: ${names.length}`;
  }
  const filterSummary = (st = FR.f) => Object.keys(FLAB).filter((k) => k !== 'years' && st[k]?.length).map((k) => ` · ${fSum(k, st)}`).join('');
  const filterBar = (st = FR.f, keys = Object.keys(FLAB)) => keys.map((k) => { const sel = st[k].map(String);
    return `<div class="bl-ms" data-ms="${k}"><button type="button" class="bl-ms-b ${sel.length ? 'on' : ''}" aria-haspopup="true"><span>${esc(fSum(k, st))}</span> ▾</button><div class="bl-ms-p" hidden>
      <div class="bl-ms-a"><b>${FLAB[k][0]}</b><button type="button" data-all>All</button><button type="button" data-done class="btn sm primary">Apply</button></div><div class="bl-ms-l">
      ${filterOpts(k).map((o) => (o.g ? `<label class="g"><input type="checkbox" data-grp="${esc(o.kids.join(','))}" ${o.kids.every((v) => sel.includes(String(v))) ? 'checked' : ''}> ${esc(o.l)}</label>`
        : `<label class="${o.ind ? 'ind' : ''} ${o.b ? 'b' : ''}"><input type="checkbox" value="${esc(o.v)}" ${sel.includes(String(o.v)) ? 'checked' : ''}> ${esc(o.l)}</label>`)).join('')}</div></div></div>`; }).join('');
  function wireFilters(box, redraw, st = FR.f) {
    if (!box) return;
    let open = null;
    const apply = (ms) => { const k = ms.dataset.ms; const vals = [...ms.querySelectorAll('input[value]:checked')].map((x) => (k === 'months' ? Number(x.value) : x.value)); st[k] = vals; open = null; redraw(); };
    box.querySelectorAll('[data-ms]').forEach((ms) => {
      const pop = ms.querySelector('.bl-ms-p');
      ms.querySelector('.bl-ms-b').addEventListener('click', (e) => { e.stopPropagation(); const was = !pop.hidden; box.querySelectorAll('.bl-ms-p').forEach((x) => { x.hidden = true; }); if (open && open !== ms) apply(open); pop.hidden = was; open = was ? null : ms; if (was) apply(ms); });
      pop.addEventListener('click', (e) => e.stopPropagation());
      pop.querySelector('[data-all]').addEventListener('click', () => { pop.querySelectorAll('input').forEach((x) => { x.checked = false; }); apply(ms); });
      pop.querySelector('[data-done]').addEventListener('click', () => apply(ms));
      pop.querySelectorAll('[data-grp]').forEach((g) => g.addEventListener('change', () => { const kids = g.dataset.grp.split(','); pop.querySelectorAll('input[value]').forEach((x) => { if (kids.includes(x.value)) x.checked = g.checked; }); }));
    });
    const outside = () => { if (open && document.body.contains(open)) apply(open); document.removeEventListener('click', outside); };
    document.addEventListener('click', outside);
  }

  // ---------------------------------------------------------------- Compare: any period or dimension across, any dimension or year as the series
  const XOPTS = [['month', 'Month'], ['quarter', 'Quarter'], ['year', 'Year'], ['premises', 'Premises'], ['centre', 'Centre'], ['company', 'Company'], ['category', 'Category'], ['subcat', 'Sub-category'], ['bill', 'Bill']];
  const SOPTS = [['none', 'Nothing (one total)'], ['year', 'Year'], ['premises', 'Premises'], ['centre', 'Centre'], ['company', 'Company'], ['category', 'Category'], ['subcat', 'Sub-category'], ['bill', 'Bill']];
  const MEAS = [['amount', 'Amount (RM)'], ['usage', 'Usage (kWh / m³)'], ['cpu', 'Cost per unit (RM)'], ['count', 'Number of payments']];
  const CTYPES = [['line', 'Lines'], ['grouped', 'Bars side by side'], ['stacked', 'Stacked bars'], ['heat', 'Heat map'], ['ranked', 'Ranked bars']];
  const PRESETS = [['pm', 'Same premises · by month'], ['py', 'Same premises · by year'], ['am', 'All premises · by month'], ['ay', 'All premises · by year']];
  function dimOf(dim, it) {
    if (dim === 'premises') { const p = IDX.prem.get(it.premises_id); return p ? { k: p.id, l: `${p.code} · ${p.name}`, o: p.sort_order } : { k: '-', l: 'No premises', o: 9999 }; }
    if (dim === 'centre') { const st = siteOf(it.premises_id); if (st) return { k: st.id, l: st.name, o: S.sites.indexOf(st) }; const p = IDX.prem.get(it.premises_id); return p ? { k: `p${p.id}`, l: `${p.code} · ${p.name}`, o: 100 + p.sort_order } : { k: '-', l: 'No premises', o: 9999 }; }
    if (dim === 'company') return { k: it.company_code, l: coName(it.company_code), o: S.companies.findIndex((c) => c.code === it.company_code) };
    if (dim === 'category') { const t = top(it.category_id) || {}; return { k: t.id, l: t.name || '—', o: t.sort_order, c: t.color }; }
    if (dim === 'subcat') { const c = IDX.cat.get(it.category_id) || {}; return { k: c.id, l: catName(c.id), o: (top(c.id)?.sort_order || 0) * 1000 + (c.sort_order || 0), c: c.color }; }
    if (dim === 'bill') return { k: it.id, l: it.name, o: (top(it.category_id)?.sort_order || 0) * 1000 + it.sort_order };
    return { k: 'all', l: 'Total', o: 0 };
  }
  function compareData(items, pays, yrs, inM) {
    const c = FR.c; if (c.x === c.s) c.s = 'none';
    const yset = yrs ? new Set(yrs) : null; const byId = new Map(items.map((i) => [i.id, i]));
    const overlay = c.s === 'year' && (c.x === 'month' || c.x === 'quarter');
    const xKey = (y, it) => { const yy = y.p.slice(0, 4); const mm = Number(y.p.slice(5, 7)); const q = Math.ceil(mm / 3);
      if (c.x === 'month') return overlay ? { k: String(mm).padStart(2, '0'), l: MON[mm - 1], o: mm } : { k: y.p.slice(0, 7), l: `${MON[mm - 1]} ${yy.slice(2)}`, o: Number(yy) * 100 + mm };
      if (c.x === 'quarter') return overlay ? { k: `Q${q}`, l: `Q${q}`, o: q } : { k: `${yy}-Q${q}`, l: `Q${q} ${yy}`, o: Number(yy) * 10 + q };
      if (c.x === 'year') return { k: yy, l: yy, o: Number(yy) };
      return dimOf(c.x, it); };
    const sKey = (y, it) => (c.s === 'year' ? { k: y.p.slice(0, 4), l: y.p.slice(0, 4), o: Number(y.p.slice(0, 4)) } : c.s === 'none' ? { k: 'all', l: MEAS.find((m) => m[0] === c.measure)[1], o: 0 } : dimOf(c.s, it));
    const X0 = new Map(); const S0 = new Map(); const A = new Map();
    pays.forEach((y) => {
      const it = byId.get(y.i); if (!it || (yset && !yset.has(Number(y.p.slice(0, 4)))) || !inM(y.p) || y.s === 'skipped') return;
      if (c.measure !== 'count' && y.a == null) return;
      const xk = xKey(y, it); const sk = sKey(y, it); X0.set(xk.k, xk); S0.set(sk.k, sk);
      const key = `${xk.k}|${sk.k}`; const v = A.get(key) || { a: 0, u: 0, au: 0, n: 0 };
      v.a += Number(y.a || 0); v.n += 1; if (y.u != null) { v.u += Number(y.u); v.au += Number(y.a || 0); }
      A.set(key, v);
    });
    // every month / quarter / year in the selection shows, even without data
    if (['month', 'quarter', 'year'].includes(c.x) && X0.size) {
      const ys = yrs || [...new Set(pays.map((y) => Number(y.p.slice(0, 4))))].filter((y) => y <= yearOf(thisMonth())).sort();
      const endP = thisMonth();
      ys.forEach((yy) => MON.forEach((_, i) => { const p = mk(yy, i + 1); if (p > endP || !inM(p)) return; const k = xKey({ p }, null); if (!X0.has(k.k)) X0.set(k.k, k); }));
    }
    const val = (v) => { if (!v) return null; if (c.measure === 'amount') return v.a; if (c.measure === 'count') return v.n; if (c.measure === 'usage') return v.u || null; return v.u ? v.au / v.u : null; };
    const xs = [...X0.values()].sort((a, b) => a.o - b.o || String(a.l).localeCompare(String(b.l)));
    let ss = [...S0.values()].sort((a, b) => a.o - b.o || String(a.l).localeCompare(String(b.l)));
    const cellV = (xk, sk) => val(A.get(`${xk}|${sk}`));
    const sumOf = (list) => { const t = { a: 0, u: 0, au: 0, n: 0 }; list.forEach((v) => { if (v) { t.a += v.a; t.u += v.u; t.au += v.au; t.n += v.n; } }); return t; };
    const rowTot = (sk) => val(sumOf(xs.map((x) => A.get(`${x.k}|${sk}`))));
    const colTot = (xk) => val(sumOf(ss.map((s2) => A.get(`${xk}|${s2.k}`))));
    let others = null;
    if (ss.length > 8 && !['heat', 'ranked'].includes(c.chart)) {
      const rank = [...ss].sort((a, b) => (rowTot(b.k) || 0) - (rowTot(a.k) || 0)); const keep = new Set(rank.slice(0, 7).map((x) => x.k));
      others = ss.filter((x) => !keep.has(x.k)); ss = ss.filter((x) => keep.has(x.k));
      xs.forEach((x) => { A.set(`${x.k}|__o`, sumOf(others.map((o) => A.get(`${x.k}|${o.k}`)))); }); ss.push({ k: '__o', l: `Others (${others.length})`, o: 1e9 });
    }
    const colors = ss.map((x, i) => (x.k === '__o' ? '#8a94a6' : (['category', 'subcat'].includes(c.s) && x.c) ? x.c : c.s === 'none' ? '#257de0' : PALETTE[i % 8][0]));
    const unit = c.measure === 'amount' ? 'RM' : c.measure === 'cpu' ? 'cpu' : 'u';
    const fmt = (v) => (v == null ? '' : unit === 'RM' ? m2(v) : unit === 'cpu' ? Number(v).toFixed(3) : m0(v));
    const series = ss.map((x, i) => ({ name: x.l, color: colors[i], values: xs.map((xx) => cellV(xx.k, x.k)) }));
    let chart = '';
    if (!xs.length) chart = '<div class="empty small"><p>No payments match these filters.</p></div>';
    else if (c.chart === 'line') chart = lineChart({ labels: xs.map((x) => x.l), series, unit });
    else if (c.chart === 'grouped' || c.chart === 'stacked') chart = barChart({ labels: xs.map((x) => x.l), series: series.map((x) => ({ ...x, values: x.values.map((v) => v || 0) })), stacked: c.chart === 'stacked' && c.measure !== 'cpu', unit });
    else if (c.chart === 'heat') { const mx = Math.max(0, ...ss.flatMap((x) => xs.map((xx) => cellV(xx.k, x.k) || 0)));
      chart = `<div class="table-wrap no-freeze"><table class="data bl-heat"><thead><tr><th></th>${xs.map((x) => `<th class="num">${esc(x.l)}</th>`).join('')}</tr></thead><tbody>${ss.map((x) => `<tr><td><b>${esc(x.l)}</b></td>${xs.map((xx) => { const v = cellV(xx.k, x.k); return `<td class="num" style="${heat(v, mx)}">${v == null ? '' : unit === 'cpu' ? Number(v).toFixed(2) : m0(v)}</td>`; }).join('')}</tr>`).join('')}</tbody></table></div>`; }
    else { const rows = (ss.length > 1 ? ss.map((x) => [x.l, rowTot(x.k) || 0]) : xs.map((x) => [x.l, colTot(x.k) || 0])).sort((a, b) => b[1] - a[1]); chart = hbars(rows); }
    const sName = (SOPTS.find((o) => o[0] === c.s) || [])[1]; const xName = (XOPTS.find((o) => o[0] === c.x) || [])[1];
    const yearSeries = c.s === 'year' && ss.length > 1; const periodX = ['month', 'quarter', 'year'].includes(c.x);
    const chgHead = yearSeries ? `vs ${ss[0].l}` : periodX && xs.length > 1 ? `${xs[0].l} → ${xs[xs.length - 1].l}` : '';
    const rows = ss.map((x) => { const vals = xs.map((xx) => cellV(xx.k, x.k)); const tot = rowTot(x.k); let chg = '';
      if (yearSeries && x !== ss[0]) { const b = rowTot(ss[0].k); chg = b ? `${Math.round(((tot - b) / b) * 100)}%` : ''; }
      else if (!yearSeries && chgHead) { const f = vals[0]; const l = vals[vals.length - 1]; chg = f ? `${Math.round(((l - f) / f) * 100)}%` : ''; }
      return [x.l, ...vals.map((v) => (v == null ? '' : v)), tot == null ? '' : tot, ...(chgHead ? [chg] : [])]; });
    const foot = ['Total', ...xs.map((x) => colTot(x.k) ?? ''), val(sumOf([...A.entries()].filter(([k]) => !k.endsWith('|__o') || true).filter(([k]) => ss.some((s2) => k.endsWith(`|${s2.k}`))).map(([, v]) => v))) ?? '', ...(chgHead ? [''] : [])];
    const title = `${MEAS.find((m) => m[0] === c.measure)[1]} by ${xName.toLowerCase()}${c.s !== 'none' ? `, by ${sName.toLowerCase()}` : ''}`;
    const sub = `${yrs ? yrs.join(', ') : 'All years'}${filterSummary()}`;
    const table = { title: `Compare · ${title}`, sub, head: [c.s === 'none' ? '' : sName, ...xs.map((x) => x.l), 'Total', ...(chgHead ? [chgHead] : [])], rows, foot, usage: unit !== 'RM', cpu: unit === 'cpu' };
    const prevPct = (vals, i) => { if (!periodX || i === 0 || vals[i] === '' || vals[i - 1] === '' || !vals[i - 1]) return ''; const p2 = ((vals[i] - vals[i - 1]) / vals[i - 1]) * 100; return `<small class="bl-chg ${p2 > 0 ? 'up' : 'down'}">${p2 > 0 ? '+' : ''}${Math.round(p2)}%</small>`; };
    const sel = (id, opts, v) => `<select data-c="${id}" aria-label="${id}">${opts.map(([k, l]) => `<option value="${k}" ${v === k ? 'selected' : ''}>${esc(l)}</option>`).join('')}</select>`;
    const html = `<div class="bl-cmp-ctl"><label>Across ${sel('x', XOPTS, c.x)}</label><label>Compare by ${sel('s', SOPTS.filter((o) => o[0] !== c.x), c.s)}</label><label>Show ${sel('measure', MEAS, c.measure)}</label><label>Chart ${sel('chart', CTYPES, c.chart)}</label></div>
      <div class="bl-presets"><span class="muted small">Quick views:</span>${PRESETS.map(([k, l]) => `<button type="button" class="btn sm ghost" data-preset="${k}">${esc(l)}</button>`).join('')}</div>
      <h4 class="bl-h">${esc(title)} <small class="muted">· ${esc(sub)}</small></h4>${chart}${others ? `<p class="muted small">Others: ${esc(others.map((o) => o.l).join(', '))}</p>` : ''}
      <div class="table-wrap no-freeze"><table class="data bl-cmpt"><thead><tr>${table.head.map((h, i) => `<th class="${i ? 'num' : ''}">${esc(h)}</th>`).join('')}</tr></thead><tbody>
      ${rows.map((r, ri) => `<tr><td><i class="bl-dot" style="background:${esc(colors[ri])}"></i>${esc(r[0])}</td>${r.slice(1, xs.length + 1).map((v, i, arr) => `<td class="num">${fmt(v === '' ? null : v)}${prevPct(arr, i)}</td>`).join('')}<td class="num"><b>${fmt(r[xs.length + 1] === '' ? null : r[xs.length + 1])}</b></td>${chgHead ? `<td class="num">${esc(r[xs.length + 2])}</td>` : ''}</tr>`).join('') || `<tr><td colspan="${table.head.length}" class="muted">Nothing to show.</td></tr>`}</tbody>
      <tfoot><tr>${foot.map((v, i) => `<th class="${i ? 'num' : ''}">${i === 0 ? 'Total' : v === '' ? '' : fmt(v)}</th>`).join('')}</tr></tfoot></table></div>
      <p class="muted small">${periodX ? 'Small figures under each value: change against the period before. ' : ''}${c.measure === 'usage' || c.measure === 'cpu' ? 'Usage counts only bills where usage is recorded.' : ''}</p>`;
    return { html, table, chart: `<h4 class="bl-h">${esc(title)}</h4><p class="muted small">${esc(sub)}</p>${chart}` };
  }
  function wireCompare(el, redraw) {
    el.querySelectorAll('[data-c]').forEach((s2) => s2.addEventListener('change', () => { FR.c[s2.dataset.c] = s2.value; if (FR.c.x === FR.c.s) FR.c.s = 'none'; redraw(); }));
    el.querySelectorAll('[data-preset]').forEach((b) => b.addEventListener('click', () => {
      const k = b.dataset.preset; const C = X(); const onePrem = FR.f.prems.filter((v) => v !== '').length === 1;
      if ((k === 'pm' || k === 'py') && !onePrem) { C.toast('Tick one premises in “Centre / premises” first, then tap this again.', 'err'); setTimeout(() => el.querySelector('[data-ms="prems"] .bl-ms-b')?.click(), 0); return; }
      if (k === 'pm') Object.assign(FR.c, { x: 'month', s: 'year', chart: 'line' });
      if (k === 'py') Object.assign(FR.c, { x: 'year', s: 'subcat', chart: 'stacked' });
      if (k === 'am') { Object.assign(FR.c, { x: 'month', s: 'premises', chart: 'heat' }); if (!FR.f.years.length) FR.f.years = [String(yearOf(thisMonth()) - (Number(thisMonth().slice(5, 7)) <= 2 ? 1 : 0))]; }
      if (k === 'ay') Object.assign(FR.c, { x: 'premises', s: 'year', chart: 'grouped' });
      redraw();
    }));
  }
  function lineChart({ labels, series, unit = 'RM', height = 260 }) {
    const W = 760; const H = height; const L = 50; const R = 10; const T = 10; const B = 26;
    const all = series.flatMap((s) => s.values.filter((v) => v != null)); const max = niceMax(Math.max(0, ...all)); const pw = W - L - R; const ph = H - T - B; const band = pw / Math.max(1, labels.length);
    const y = (v) => T + ph - (v / max) * ph; const xc = (i) => L + band * i + band / 2; const step = Math.ceil(labels.length / 14);
    let g = [0, 0.25, 0.5, 0.75, 1].map((f) => f * max).map((t) => `<line x1="${L}" x2="${W - R}" y1="${y(t)}" y2="${y(t)}" class="bl-grid"/><text x="${L - 6}" y="${y(t) + 3.5}" class="bl-ax" text-anchor="end">${short(t)}</text>`).join('');
    labels.forEach((lab, i) => { if (i % step === 0) g += `<text x="${xc(i)}" y="${H - 8}" class="bl-ax" text-anchor="middle">${esc(lab)}</text>`; });
    g += `<line x1="${L}" x2="${W - R}" y1="${y(0)}" y2="${y(0)}" class="bl-base"/>`;
    series.forEach((s) => { let d = ''; let pen = false; s.values.forEach((v, i) => { if (v == null) { pen = false; return; } d += `${pen ? 'L' : 'M'}${xc(i).toFixed(1)},${y(v).toFixed(1)}`; pen = true; });
      g += `<path d="${d}" fill="none" stroke="${s.color}" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"/>`;
      if (labels.length <= 40) s.values.forEach((v, i) => { if (v != null) g += `<circle cx="${xc(i)}" cy="${y(v)}" r="3.5" fill="${s.color}" stroke="var(--card)" stroke-width="2"/>`; }); });
    labels.forEach((_, i) => { g += `<rect x="${L + band * i}" y="${T}" width="${band}" height="${ph}" fill="transparent" data-bi="${i}"/>`; });
    const id = `lc${Math.random().toString(36).slice(2, 8)}`; CHARTS[id] = { labels, series: series.map((s) => ({ ...s, values: s.values.map((v) => v ?? 0) })), stacked: false, unit };
    return `<div class="bl-chart" data-chart="${id}">${legend(series)}<svg viewBox="0 0 ${W} ${H}" role="img" aria-label="Line chart">${g}</svg></div>`;
  }

  function printTable(t, chartHtml) {
    if (!t) return; const C = X();
    const rows = t.rows; const per = 30; const parts = []; for (let i = 0; i < Math.max(1, rows.length); i += per) parts.push(rows.slice(i, i + per));
    const fmt = (v) => (typeof v === 'number' ? (v === 0 ? '' : t.cpu ? v.toFixed(3) : t.usage ? m0(v) : m2(v)) : esc(String(v ?? '').trim()));
    const ind = rows.some((r) => /^\s{3}/.test(String(r[0])));
    const pre = chartHtml ? [`<section class="sheet bl-land"><div class="bl-ph"><b>MyEden Group · Company Bills</b><span>${esc(t.title)}</span></div><div class="bl-pchart">${chartHtml}</div></section>`] : [];
    C.docOverlay(`${t.title} · MyEden Group`, pre.concat(parts.map((ch, k) => `<section class="sheet bl-land"><div class="bl-ph"><b>MyEden Group · Company Bills</b><span>${esc(t.title)}</span></div>${t.sub ? `<p class="bl-psub">${esc(t.sub)}</p>` : ''}
      <table class="bl-pt"><thead><tr>${t.head.map((h, i) => `<th class="${i ? 'n' : ''}">${esc(h)}</th>`).join('')}</tr></thead><tbody>
      ${ch.map((r) => (r.length === 1 ? `<tr class="g"><td colspan="${t.head.length}">${esc(r[0])}</td></tr>` : `<tr class="${ind && !/^\s{3}/.test(r[0]) ? 's' : ''}">${r.map((v, i) => `<td class="${i ? 'n' : ''}">${fmt(v)}</td>`).join('')}</tr>`)).join('')}</tbody>
      ${k === parts.length - 1 && t.foot ? `<tfoot><tr>${t.foot.map((v, i) => `<th class="${i ? 'n' : ''}">${fmt(v)}</th>`).join('')}</tr></tfoot>` : ''}</table>
      <div class="bl-pf"><span>Printed ${esc(new Date().toLocaleString('en-GB'))}</span><span>Page ${k + 1} of ${parts.length}</span></div></section>`)));
  }
  async function excelReport(tables) {
    const C = X(); const EX = await C.rpLib('ExcelJS', 'https://cdn.jsdelivr.net/npm/exceljs@4.4.0/dist/exceljs.min.js');
    const wb = new EX.Workbook(); wb.creator = 'MyEden Group CMS'; wb.created = new Date(); const used = new Set();
    for (const t of tables) {
      let nm = t.title.split(' · ')[0].replace(/[\\/?*[\]:]/g, ' ').slice(0, 28); let k = 2; while (used.has(nm)) nm = `${nm.slice(0, 25)} ${k++}`; used.add(nm);
      const ws = wb.addWorksheet(nm, { views: [{ state: 'frozen', ySplit: 3, xSplit: 1 }] });
      ws.pageSetup = { paperSize: 9, orientation: 'landscape', fitToPage: true, fitToWidth: 1, fitToHeight: 0, margins: { left: 0.3, right: 0.3, top: 0.4, bottom: 0.4, header: 0.2, footer: 0.2 } };
      ws.getCell('A1').value = t.title; ws.getCell('A1').font = { bold: true, size: 14, color: { argb: 'FF13294B' } };
      ws.getCell('A2').value = `MyEden Group · Company Bills · ${t.sub ? `${t.sub} · ` : ''}${new Date().toLocaleString('en-GB')}`; ws.getCell('A2').font = { color: { argb: 'FF555555' }, size: 9 };
      const h = ws.getRow(3); t.head.forEach((x, i) => { const c = h.getCell(i + 1); c.value = x; c.font = { bold: true, color: { argb: 'FFFFFFFF' } }; c.fill = { type: 'pattern', pattern: 'solid', fgColor: { argb: 'FF13294B' } }; c.alignment = { horizontal: i ? 'center' : 'left', vertical: 'middle', wrapText: true }; });
      let r = 4;
      for (const row of t.rows) {
        const R = ws.getRow(r++);
        if (row.length === 1) { R.getCell(1).value = row[0]; R.font = { bold: true, color: { argb: 'FF13294B' } }; R.getCell(1).fill = { type: 'pattern', pattern: 'solid', fgColor: { argb: 'FFEEF3FA' } }; continue; }
        row.forEach((v, i) => { const c = R.getCell(i + 1); c.value = typeof v === 'number' ? v : String(v ?? '').replace(/^\s{3}/, '   '); if (typeof v === 'number') c.numFmt = t.cpu ? '0.000' : t.usage ? '#,##0' : '#,##0.00'; if (i) c.alignment = { horizontal: 'right' }; });
        if (!/^\s{3}/.test(String(row[0])) && t.rows.some((x) => /^\s{3}/.test(String(x[0])))) R.font = { bold: true };
      }
      if (t.foot) { const R = ws.getRow(r); t.foot.forEach((v, i) => { const c = R.getCell(i + 1); c.value = typeof v === 'number' ? v : v; if (typeof v === 'number') c.numFmt = '#,##0.00'; c.font = { bold: true }; c.border = { top: { style: 'thin' } }; }); }
      ws.getColumn(1).width = 38; for (let i = 2; i <= t.head.length; i++) ws.getColumn(i).width = 13;
    }
    const buf = await wb.xlsx.writeBuffer();
    C.download(`Company-Bills-${FR.y}_${stamp()}.xlsx`, new Blob([buf], { type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' }));
  }

  // ================================================================ PAGE: Budgets & Forecast
  const FG = { y: null };
  async function budgetPage(item, el) {
    const C = X(); await setup(true); if (!FG.y) FG.y = yearOf(thisMonth());
    el.innerHTML = `${C.pageHead(item)}<div id="bl-bud">${C.loading()}</div>`;
    const load = async () => {
      const D = await rpc('cms_bills_data', { p_from: `${FG.y - 1}-01-01`, p_to: `${FG.y}-12-01` });
      const yr = FG.y; const cur = yearOf(thisMonth()); const lastM = yr === cur ? Number(thisMonth().slice(5, 7)) : yr < cur ? 12 : 0;
      const ms = Array.from({ length: 12 }, (_, i) => mk(yr, i + 1));
      const PM = new Map(D.payments.map((y) => [`${y.i}|${y.p}`, y]));
      const rates = D.rates; const alertPct = Number(set('budget_alert_pct', 90));
      // actual = recorded payments; forecast = actual for months with a payment, else the expected amount for months still to come (this month onward)
      const fc = (it, p) => { const y = PM.get(`${it.id}|${p}`); if (y) return y.a != null ? Number(y.a) : 0; if (p < thisMonth() || it.status !== 'active' || !dueIn(it, p)) return 0; return expectedAt(it, p, rates, D.payments) || 0; };
      const act = (it, p) => { const y = PM.get(`${it.id}|${p}`); return y && y.a != null ? Number(y.a) : 0; };
      const cats = tops().flatMap((t) => [t, ...subs(t.id)]);
      const inCat = (it, c) => (c.parent_id ? it.category_id === c.id : top(it.category_id)?.id === c.id);
      const budOf = (c) => { const b = D.budgets.filter((x) => x.year === yr && (x.category_id === c.id || (!c.parent_id && IDX.cat.get(x.category_id)?.parent_id === c.id))); return b.length ? b.reduce((s, x) => s + Number(x.amount), 0) : null; };
      const ownBud = (c) => { const b = D.budgets.find((x) => x.year === yr && x.category_id === c.id && !x.company_code); return b ? Number(b.amount) : null; };
      const rows = cats.map((c) => { const its = S.items.filter((it) => inCat(it, c)); const a = its.reduce((s, it) => s + ms.reduce((q, p) => q + act(it, p), 0), 0); const f = its.reduce((s, it) => s + ms.reduce((q, p) => q + fc(it, p), 0), 0); const ly = its.reduce((s, it) => s + ms.reduce((q, p) => q + act(it, addM(p, -12)), 0), 0); return { c, a, f, ly, b: budOf(c), own: ownBud(c) }; });
      const next = Array.from({ length: 6 }, (_, i) => addM(thisMonth(), i));
      const nextRows = tops().map((t) => ({ t, vals: next.map((p) => S.items.filter((it) => top(it.category_id)?.id === t.id).reduce((s, it) => s + (PM.has(`${it.id}|${p}`) ? 0 : (it.status === 'active' && dueIn(it, p) ? expectedAt(it, p, rates, D.payments) || 0 : 0)), 0)) })).filter((r) => r.vals.some((v) => v));
      const bar = (r) => { if (!r.b) return '<span class="muted small">no budget</span>'; const pa = (r.a / r.b) * 100; const pf = (r.f / r.b) * 100; const tone = pf > 100 ? 'bad' : pa >= alertPct || pf >= alertPct ? 'warn' : 'ok';
        return `<div class="bl-bud-bar" data-tipv="${esc(`<b>${esc(r.c.name)}</b><div>Spent<span>${m2(r.a)}</span></div><div>Forecast<span>${m2(r.f)}</span></div><div>Budget<span>${m2(r.b)}</span></div>`)}"><i class="f ${tone}" style="width:${Math.min(100, pf)}%"></i><i class="a ${tone}" style="width:${Math.min(100, pa)}%"></i></div><small class="${tone === 'bad' ? 'bad-txt' : ''}">${Math.round(pa)}% spent · ${Math.round(pf)}% forecast</small>`; };
      el.querySelector('#bl-bud').innerHTML = `<section class="card"><div class="toolbar"><label>Year <select id="bl-by">${[1, 0, -1, -2].map((k) => cur + k).map((y) => `<option ${FG.y === y ? 'selected' : ''}>${y}</option>`).join('')}</select></label>
          <span class="muted small">Alert at ${alertPct}% of the budget. Forecast = paid so far + expected amounts for the months still to come (${lastM < 12 ? `${esc(mon(mk(yr, Math.max(1, lastM))))}–Dec` : 'none left'}).</span><span style="flex:1"></span>
          ${S.can.manage ? '<button type="button" class="btn sm primary" data-bsave>Save budgets</button>' : ''}</div>
        <div class="table-wrap no-freeze"><table class="data bl-budt"><thead><tr><th>Category</th><th class="num">Budget ${yr} (RM)</th><th class="num">Spent</th><th class="num">Forecast ${yr}</th><th class="num">${yr - 1}</th><th style="min-width:200px">Used</th></tr></thead><tbody>
          ${rows.map((r) => `<tr class="${r.c.parent_id ? 'bl-ind' : 'bl-subt'}"><td>${r.c.parent_id ? '' : `<i class="bl-dot" style="background:${esc(r.c.color || '#8a94a6')}"></i>`}${esc(r.c.name)}</td>
            <td class="num">${S.can.manage ? `<input class="bl-bin" data-bcat="${r.c.id}" data-money inputmode="decimal" value="${r.own != null ? m2(r.own) : ''}" placeholder="${!r.c.parent_id && r.b != null && r.own == null ? m2(r.b) : ''}" aria-label="Budget for ${esc(r.c.name)}">` : m2(r.b)}</td>
            <td class="num">${m2(r.a)}</td><td class="num">${m2(r.f)}</td><td class="num muted">${m2(r.ly)}</td><td>${bar(r)}</td></tr>`).join('')}</tbody></table></div>
        <p class="muted small">A main category's budget is its own amount, or — when left blank — the sum of its sub-category budgets (shown greyed).</p></section>
        <section class="card" style="margin-top:16px"><h3 class="bl-h" style="margin-top:0">Forecast · next 6 months (bills not yet paid)</h3>
          ${barChart({ labels: next.map((p) => ml(p)), series: nextRows.map((r) => ({ name: r.t.name, color: r.t.color || '#8a94a6', values: r.vals })), stacked: true, height: 200 })}
          <div class="table-wrap no-freeze"><table class="data"><thead><tr><th>Category</th>${next.map((p) => `<th class="num">${esc(ml(p))}</th>`).join('')}<th class="num">Total</th></tr></thead><tbody>
          ${nextRows.map((r) => `<tr><td>${esc(r.t.name)}</td>${r.vals.map((v) => `<td class="num">${m2(v)}</td>`).join('')}<td class="num"><b>${m2(r.vals.reduce((a, b) => a + b, 0))}</b></td></tr>`).join('')}</tbody>
          <tfoot><tr><th>Total</th>${next.map((_, i) => `<th class="num">${m2(nextRows.reduce((s, r) => s + r.vals[i], 0))}</th>`).join('')}<th class="num">${m2(nextRows.reduce((s, r) => s + r.vals.reduce((a, b) => a + b, 0), 0))}</th></tr></tfoot></table></div></section>`;
      el.querySelector('#bl-by').addEventListener('change', (e) => { FG.y = Number(e.target.value); load(); });
      el.querySelector('[data-bsave]')?.addEventListener('click', async () => {
        const rowsB = [...el.querySelectorAll('[data-bcat]')].map((x) => ({ category_id: x.dataset.bcat, company_code: '', amount: x.value.trim() === '' ? '' : num(x.value) }));
        try { await rpc('cms_bills_budget_save', { p_year: yr, p_rows: rowsB }); C.toast('Budgets saved'); load(); } catch (e) { C.toast(e.message, 'err'); }
      });
      wireCharts(el);
    };
    try { await load(); } catch (e) { el.querySelector('#bl-bud').innerHTML = C.errorCard(e.message); C.wireRetry(el); }
  }

  // ================================================================ PAGE: Bills Set-up
  const FS = { tab: 'items', q: '', cat: 'all', st: 'active' };
  async function setupPage(item, el) {
    const C = X(); await setup(true);
    el.innerHTML = `${C.pageHead(item)}<section class="card" id="bl-set">${C.loading()}</section>`;
    const reload = async () => { await setup(true); draw(); };
    const draw = () => {
      const box = el.querySelector('#bl-set'); const M = S.can.manage;
      const T = [['items', `Bills <span>${S.items.length}</span>`], ['prem', `Premises <span>${S.premises.length}</span>`], ['cats', `Categories <span>${S.categories.length}</span>`], ['settings', 'Settings']];
      let h = `<div class="seg ss-tabs">${T.map(([k, l]) => `<button type="button" data-tab="${k}" class="${FS.tab === k ? 'on' : ''}">${l}</button>`).join('')}</div>`;
      if (FS.tab === 'items') {
        const t = FS.q.trim().toLowerCase();
        const list = S.items.filter((i) => (FS.st === 'all' || i.status === FS.st) && (FS.cat === 'all' || top(i.category_id)?.id === FS.cat) && (!t || `${i.name} ${i.account_no || ''} ${i.provider || ''} ${premCode(i.premises_id)}`.toLowerCase().includes(t)))
          .sort((a, b) => (top(a.category_id)?.sort_order || 0) - (top(b.category_id)?.sort_order || 0) || a.sort_order - b.sort_order || a.name.localeCompare(b.name));
        h += `<div class="toolbar"><label class="search-in">${ic('search')}<input id="bs-q" type="search" placeholder="Bill, account or premises" value="${esc(FS.q)}" aria-label="Search"></label>
            <select id="bs-cat" aria-label="Category"><option value="all">All categories</option>${tops().map((c) => `<option value="${c.id}" ${FS.cat === c.id ? 'selected' : ''}>${esc(c.name)}</option>`).join('')}</select>
            <div class="seg">${[['active', 'Active'], ['paused', 'Paused'], ['ended', 'Ended'], ['all', 'All']].map(([k, l]) => `<button type="button" data-bst="${k}" class="${FS.st === k ? 'on' : ''}">${l} <span>${k === 'all' ? S.items.length : S.items.filter((i) => i.status === k).length}</span></button>`).join('')}</div>
            ${M ? `<button type="button" class="btn sm primary" data-new>${ic('plus')} New bill</button>` : ''}</div>
          <div class="table-wrap fill"><table class="data click"><thead><tr><th>Bill</th><th>Category</th><th>Premises</th><th>Company</th><th class="num">Usual (RM)</th><th>Due</th><th>How often</th><th>Status</th></tr></thead><tbody>
          ${list.map((i) => `<tr data-it="${esc(i.id)}" class="click"><td><b>${esc(i.name)}</b><small class="sub">${esc([i.provider, i.account_no].filter(Boolean).join(' · '))}</small></td><td><i class="bl-dot" style="background:${esc(colorOf(i.category_id))}"></i>${esc(catName(i.category_id))}</td>
            <td>${esc(premCode(i.premises_id) || '—')}</td><td>${esc(i.company_code)}</td><td class="num">${i.amount_varies ? '<span class="muted small">varies</span>' : m2(i.expected_amount)}</td><td class="nowrap">${effDue(i) == null ? '—' : effDue(i) >= 31 ? 'End of month' : esc(ord(effDue(i)))}${i.due_day == null && effDue(i) != null ? ' <span class="muted small">default</span>' : ''}</td>
            <td class="small">${esc((FREQ.find((f) => f[0] === i.frequency) || [])[1] || '')}</td><td>${i.status === 'active' ? '<span class="tag ok xs">Active</span>' : i.status === 'paused' ? '<span class="tag warn xs">Paused</span>' : '<span class="tag xs">Ended</span>'}</td></tr>`).join('')
            || `<tr><td colspan="8"><div class="empty small">${ic('wallet')}<p>No bills here</p>${M ? '<span>Add each recurring bill once: rent, TNB, SAJ, Indah Water, internet, mobile, loans. Payments are then recorded month by month.</span>' : ''}</div></td></tr>`}</tbody></table></div>`;
      } else if (FS.tab === 'prem') {
        h += `<div class="toolbar">${M ? `<button type="button" class="btn sm primary" data-pnew>${ic('plus')} New premises</button>` : ''}<span class="muted small">Each unit (E1, E3+, HQ …) and other places the company pays for, such as staff housing. Centre units link to the CMS centres.</span></div>
          <div class="table-wrap"><table class="data ${M ? 'click' : ''}"><thead><tr><th>Code</th><th>Name</th><th>Address</th><th>CMS centre</th><th>Company</th><th class="num">Bills</th><th></th></tr></thead><tbody>
          ${S.premises.map((p) => `<tr data-pr="${esc(p.id)}" class="${M ? 'click' : ''} ${p.active ? '' : 'muted'}"><td><b>${esc(p.code)}</b></td><td>${esc(p.name)}</td><td class="small">${esc(p.address || '')}</td><td>${p.site ? esc(p.site) : p.is_centre ? '<span class="muted small">not linked</span>' : '<span class="tag xs">not a centre</span>'}</td>
            <td>${esc(p.company_code || '')}</td><td class="num">${S.items.filter((i) => i.premises_id === p.id).length}</td><td>${p.active ? '' : '<span class="tag xs">not used</span>'}</td></tr>`).join('')}</tbody></table></div>`;
      } else if (FS.tab === 'cats') {
        h += `<div class="toolbar">${M ? `<button type="button" class="btn sm primary" data-cnew>${ic('plus')} New category</button>` : ''}<span class="muted small">Main categories (Rental, Utilities, Telco, Loans …) and their sub-categories. The type decides which details a bill asks for.</span></div>
          <div class="table-wrap"><table class="data ${M ? 'click' : ''}"><thead><tr><th>Category</th><th>Type</th><th>Bill cycle starts</th><th>Paid in</th><th>Due day</th><th class="num">Remind (days before)</th><th>Usage unit</th><th class="num">Bills</th><th></th></tr></thead><tbody>
          ${tops().map((t) => [t, ...subs(t.id)].map((c) => `<tr data-ct="${esc(c.id)}" class="${M ? 'click' : ''} ${c.active ? '' : 'muted'}"><td>${c.parent_id ? '<span class="bl-indent"></span>' : ''}<i class="bl-dot" style="background:${esc(c.color || colorOf(c.id))}"></i>${c.parent_id ? esc(c.name) : `<b>${esc(c.name)}</b>`}</td>
            <td>${esc((KINDS.find((k) => k[0] === c.kind) || [])[1] || c.kind)}</td>
            <td>${c.cycle_day != null ? `day ${esc(c.cycle_day)}` : `<span class="muted small">${c.parent_id ? 'as main' : '—'}</span>`}</td>
            <td>${c.pay_offset != null ? (c.pay_offset ? 'month after' : 'same month') : `<span class="muted small">${c.parent_id ? 'as main' : 'same month'}</span>`}</td>
            <td>${c.due_day != null ? esc(dueTxt(c.due_day).replace(' of the month', '')) : c.parent_id ? `<span class="muted small">as ${esc(IDX.cat.get(c.parent_id)?.name || '')}</span>` : '<span class="muted small">no fixed day</span>'}</td>
            <td class="num">${c.remind_days != null ? esc(c.remind_days) : `<span class="muted small">${c.parent_id ? 'as main' : `setting (${esc(set('remind_days', 7))})`}</span>`}</td><td>${esc(c.usage_unit || '')}</td><td class="num">${S.items.filter((i) => (c.parent_id ? i.category_id === c.id : top(i.category_id)?.id === c.id)).length}</td><td>${c.active ? '' : '<span class="tag xs">not used</span>'}</td></tr>`).join('')).join('')}</tbody></table></div>`;
      } else {
        const sv = (k, d) => esc(String(set(k, d)).replace(/"/g, ''));
        h += `<form id="bs-set" class="grid-2 tight" style="max-width:760px;margin-top:12px">
            <label class="fld"><span>Unusual amount: more than this % above the average</span><input name="anomaly_pct" type="number" min="5" max="500" value="${sv('anomaly_pct', 30)}" ${M ? '' : 'disabled'}></label>
            <label class="fld"><span>… of the last this many months</span><input name="anomaly_months" type="number" min="3" max="24" value="${sv('anomaly_months', 6)}" ${M ? '' : 'disabled'}></label>
            <p class="muted small bl-span" style="margin:0">Due days and reminders are set per category (Categories tab); a bill can have its own. This reminder is used when neither sets one.</p>
            <label class="fld"><span>Default reminder (days before the due day)</span><input name="remind_days" type="number" min="0" max="60" value="${sv('remind_days', 7)}" ${M ? '' : 'disabled'}></label>
            <label class="fld"><span>Remind before a tenancy / contract / loan ends (days)</span><input name="renewal_days" type="number" min="7" max="365" value="${sv('renewal_days', 60)}" ${M ? '' : 'disabled'}></label>
            <label class="fld"><span>Budget alert at (% of budget)</span><input name="budget_alert_pct" type="number" min="50" max="100" value="${sv('budget_alert_pct', 90)}" ${M ? '' : 'disabled'}></label>
            <label class="fld"><span>Tracking starts (months before this are history: never “overdue”)</span><input name="tracking_from" type="month" value="${sv('tracking_from', '2027-01-01').slice(0, 7)}" ${M ? '' : 'disabled'}></label>
            ${M ? '<div class="bl-span"><button type="submit" class="btn primary">Save settings</button></div>' : ''}</form>`;
      }
      box.innerHTML = h;
      box.querySelectorAll('[data-tab]').forEach((b) => b.addEventListener('click', () => { FS.tab = b.dataset.tab; draw(); }));
      box.querySelector('#bs-q')?.addEventListener('input', (e) => { FS.q = e.target.value; draw(); const i = box.querySelector('#bs-q'); i.focus(); i.setSelectionRange(i.value.length, i.value.length); });
      box.querySelector('#bs-cat')?.addEventListener('change', (e) => { FS.cat = e.target.value; draw(); });
      box.querySelectorAll('[data-bst]').forEach((b) => b.addEventListener('click', () => { FS.st = b.dataset.bst; draw(); }));
      box.querySelector('[data-new]')?.addEventListener('click', async () => { if (await itemEdit(null)) { C.toast('Bill added'); draw(); } });
      box.querySelectorAll('[data-it]').forEach((r) => r.addEventListener('click', () => itemDialog(r.dataset.it, reload)));
      if (M) {
        box.querySelector('[data-pnew]')?.addEventListener('click', () => premEdit(null).then((ok) => ok && reload()));
        box.querySelectorAll('[data-pr]').forEach((r) => r.addEventListener('click', () => premEdit(IDX.prem.get(r.dataset.pr)).then((ok) => ok && reload())));
        box.querySelector('[data-cnew]')?.addEventListener('click', () => catEdit(null).then((ok) => ok && reload()));
        box.querySelectorAll('[data-ct]').forEach((r) => r.addEventListener('click', () => catEdit(IDX.cat.get(r.dataset.ct)).then((ok) => ok && reload())));
        box.querySelector('#bs-set')?.addEventListener('submit', async (e) => {
          e.preventDefault(); const f = e.target;
          const p = { anomaly_pct: Number(f.anomaly_pct.value), anomaly_months: Number(f.anomaly_months.value), remind_days: Number(f.remind_days.value), renewal_days: Number(f.renewal_days.value), budget_alert_pct: Number(f.budget_alert_pct.value), tracking_from: `${f.tracking_from.value}-01` };
          try { await rpc('cms_bills_settings_save', { p }); C.toast('Settings saved'); reload(); } catch (x) { C.toast(x.message, 'err'); }
        });
      }
      C.fitTables?.();
    };
    draw();
  }
  function premEdit(p0) {
    const C = X(); const p = p0 || { is_centre: true, active: true };
    return C.modal({ title: p.id ? `Premises · ${p.code}` : 'New premises', ok: 'Save',
      body: `<div class="grid-2 tight"><label class="fld"><span>Code</span><input name="code" required value="${esc(p.code || '')}" placeholder="E1, E3+, HQ, HOUSE-1"></label>
        <label class="fld"><span>Name</span><input name="name" required value="${esc(p.name || '')}" placeholder="No 63"></label>
        <label class="fld fld-2"><span>Address</span><input name="address" value="${esc(p.address || '')}"></label>
        <label class="fld"><span>CMS centre</span><select name="site"><option value="">— not linked —</option>${S.sites.map((s) => `<option value="${s.id}" ${p.site_id === s.id ? 'selected' : ''}>${esc(s.name)} (${esc((s.units || []).join(', '))})</option>`).join('')}</select></label>
        <label class="fld"><span>Usual paying company</span><select name="co"><option value=""></option>${S.companies.map((c) => `<option value="${esc(c.code)}" ${p.company_code === c.code ? 'selected' : ''}>${esc(c.name)}</option>`).join('')}</select></label>
        <div class="fld"><label class="chk"><input type="checkbox" name="centre" ${p.is_centre ? 'checked' : ''}> A centre / office unit (untick for staff housing and other places)</label><label class="chk"><input type="checkbox" name="active" ${p.active !== false ? 'checked' : ''}> In use</label></div>
        <label class="fld"><span>Note</span><input name="note" value="${esc(p.note || '')}"></label></div>`,
      onOk: async (f) => { await rpc('cms_bills_premises_save', { p: { id: p.id || null, code: f.code.value, name: f.name.value, address: f.address.value, site_id: f.site.value, company_code: f.co.value, is_centre: f.centre.checked, active: f.active.checked, note: f.note.value } }); } });
  }
  function catEdit(c0) {
    const C = X(); const c = c0 || { kind: 'other', active: true, color: PALETTE[tops().length % PALETTE.length][0] };
    return C.modal({ title: c.id ? `Category · ${c.name}` : 'New category', ok: 'Save',
      body: `<div class="grid-2 tight"><label class="fld fld-2"><span>Name</span><input name="name" required value="${esc(c.name || '')}"></label>
        <label class="fld"><span>Under main category</span><select name="parent"><option value="">— this is a main category —</option>${tops().filter((t) => t.id !== c.id).map((t) => `<option value="${t.id}" ${c.parent_id === t.id ? 'selected' : ''}>${esc(t.name)}</option>`).join('')}</select></label>
        <label class="fld"><span>Type (decides the bill details asked)</span><select name="kind">${KINDS.map(([k, l]) => `<option value="${k}" ${c.kind === k ? 'selected' : ''}>${l}</option>`).join('')}</select></label>
        <label class="fld"><span>Colour in charts</span><select name="color">${PALETTE.map(([h, l]) => `<option value="${h}" ${String(c.color).toLowerCase() === h ? 'selected' : ''}>${l}</option>`).join('')}</select></label>
        <label class="fld"><span>Usage unit (utilities)</span><input name="unit" value="${esc(c.usage_unit || '')}" placeholder="kWh / m³"></label>
        <label class="fld"><span>Order</span><input name="sort" type="number" value="${esc(c.sort_order ?? 100)}"></label>
        <label class="fld"><span>Bills paid in</span><select name="payin"><option value="" ${c.pay_offset == null ? 'selected' : ''}>${c.parent_id ? 'As the main category' : 'The same month as the bill'}</option><option value="0" ${c.pay_offset === 0 ? 'selected' : ''}>The same month as the bill</option><option value="1" ${c.pay_offset === 1 ? 'selected' : ''}>The month after the bill</option></select></label>
        <label class="fld"><span>Billing cycle starts on day (bill issued about then; blank = ${c.parent_id ? 'as the main category' : 'end of the month'})</span><input name="cyc" type="number" min="1" max="31" value="${esc(c.cycle_day ?? '')}"></label>
        <label class="fld"><span>Default due day (1–31, 31 = end of the month; blank = ${c.parent_id ? 'as the main category' : 'no fixed day'})</span><input name="due" type="number" min="1" max="31" value="${esc(c.due_day ?? '')}"></label>
        <label class="fld"><span>Remind this many days before (blank = ${c.parent_id ? 'as the main category' : `the setting, ${esc(set('remind_days', 7))}`})</span><input name="rem" type="number" min="0" max="60" value="${esc(c.remind_days ?? '')}"></label>
        <p class="muted small bl-span" style="margin:0">Bills in this category follow these unless a bill has its own due day or reminder.${c.id ? ` ${S.items.filter((i) => (i.category_id === c.id || IDX.cat.get(i.category_id)?.parent_id === c.id) && (i.due_day != null || i.remind_days != null || i.cycle_day != null || i.pay_offset != null)).length} bill(s) here have their own.` : ''}</p>
        ${c.id ? '<div class="bl-span"><label class="chk"><input type="checkbox" name="apply"> Also make every bill in this category follow these (clears their own due day, billing cycle, paid-in month and reminder)</label></div>' : ''}
        <div class="fld"><span>&nbsp;</span><label class="chk"><input type="checkbox" name="active" ${c.active !== false ? 'checked' : ''}> In use</label></div></div>`,
      onOk: async (f) => {
        const id = await rpc('cms_bills_category_save', { p: { id: c.id || null, name: f.name.value, parent_id: f.parent.value, kind: f.kind.value, color: f.color.value, usage_unit: f.unit.value, sort_order: f.sort.value, active: f.active.checked, due_day: f.due.value, remind_days: f.rem.value, cycle_day: f.cyc.value, pay_offset: f.payin.value } });
        if (f.apply?.checked) { const n = await rpc('cms_bills_category_apply', { p_id: id, p_due: true, p_remind: true }); C.toast(`${n} bill(s) now follow the category`); }
      } });
  }

  // ---------------------------------------------------------------- bell
  let REM = null;
  async function loadReminders() {
    try { if (!X()?.can('bills', 'C')) return; REM = await rpc('cms_bills_reminders'); X().drawBell(); } catch (e) { /* reminders only */ }
  }
  window.CMS_TASKS_EXTRA = (window.CMS_TASKS_EXTRA || []).concat(() => {
    const r = REM; if (!r) return [];
    const t = [];
    if (r.overdue) t.push({ ic: 'wallet', tone: 'rose', title: `${r.overdue} company bill${r.overdue === 1 ? '' : 's'} overdue`, sub: 'Rent, utilities, telco or loans past the due day and not recorded as paid', href: '#/bills' });
    if (r.due_soon) t.push({ ic: 'wallet', tone: 'orange', title: `${r.due_soon} company bill${r.due_soon === 1 ? '' : 's'} due soon`, sub: 'Due within the reminder days', href: '#/bills' });
    if (r.renewals) t.push({ ic: 'calendar', tone: 'violet', title: `${r.renewals} tenancy / contract / loan ending soon`, sub: 'Renew, or plan the last payment', href: '#/bills/reports' });
    (r.lines || []).forEach((l) => {
      const mth = ml(l.period, true); const nm = String(l.cat || '').replace(/^.*\((.*)\)$/, '$1');
      if (l.missing) t.push({ ic: 'file-check', tone: 'orange', title: `${mth} ${nm} bills: ${l.missing} of ${l.of} not updated in the system`, sub: 'Upload the bills or add them by hand', href: '#/bills/upload' });
      if (l.unpaid) t.push({ ic: 'wallet', tone: 'blue', title: `${mth} ${nm} bills: ${l.unpaid} of ${l.of} not paid yet`, sub: 'Bills received, waiting for payment', href: '#/bills' });
    });
    if (r.follow_ups) t.push({ ic: 'list', tone: 'blue', title: `${r.follow_ups} bill follow-up${r.follow_ups === 1 ? '' : 's'} due`, sub: 'Notes with a follow-up date today or earlier', href: '#/bills' });
    return t;
  });
  window.CMS_ON_LOGIN = (window.CMS_ON_LOGIN || []).concat(loadReminders);

  window.CMS_PAGES_EXTRA = Object.assign(window.CMS_PAGES_EXTRA || {}, {
    bills: boardPage, 'bills/calendar': calendarPage, 'bills/reports': reportsPage, 'bills/budget': budgetPage, 'bills/setup': setupPage, 'bills/upload': uploadPage,
  });
  // for tests
  window.CMS_BILLS_TEST = { dueIn, expectedAt, addM, barChart };
})();
