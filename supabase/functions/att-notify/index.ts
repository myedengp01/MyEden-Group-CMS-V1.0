// MyEden Group CMS V1.0 · Staff attendance (PRI-012 B) · att-notify (CLC 29 Dec 2026)
// Deployed to Supabase as "att-notify" (verify JWT off: it only ever sends what the database says is still unsent, once).
//   POST { event: "request", id }  -> the HOD / PIC (or HR) gets the late / early / absence request
//   POST { event: "decided", id }  -> the staff member hears the answer
//   POST { event: "nightly" }      -> called by pg_cron at 00:25 Malaysia: absence notices to staff, and photos past the keep date removed
// From MyEden Group <noreply@mail.myeden.group>, replies to claims@myeden.group.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const RESEND_API_KEY = Deno.env.get("RESEND_API_KEY")!;
const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const CMS = "https://myedengp01.github.io/MyEden-Group-CMS-V1.0/";
const FROM = "MyEden Group <noreply@mail.myeden.group>";
const REPLY_TO = "claims@myeden.group";
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const out = (b: unknown, status = 200) => new Response(JSON.stringify(b), { status, headers: { ...cors, "Content-Type": "application/json" } });
const esc = (s: unknown) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]!));
const KIND: Record<string, string> = { late_in: "Late clock-in", early_out: "Early clock-out", late_out: "Late clock-out", absent: "No clock-in (absence)", step_out: "Stepped out during working hours (coming back)" };
const day = (d: string) => new Date(d + "T00:00:00Z").toLocaleDateString("en-GB", { weekday: "short", day: "2-digit", month: "short", year: "numeric", timeZone: "UTC" });
const hm = (m: number) => (m >= 60 ? `${Math.floor(m / 60)} h ${m % 60 ? (m % 60) + " min" : ""}`.trim() : `${m} min`);
const foot = `<p style="color:#888;font-size:12px">MyEden Group CMS · <a href="${CMS}">${CMS}</a></p>`;

async function send(to: string[], subject: string, html: string) {
  const res = await fetch("https://api.resend.com/emails", {
    method: "POST",
    headers: { Authorization: `Bearer ${RESEND_API_KEY}`, "Content-Type": "application/json" },
    body: JSON.stringify({ from: FROM, reply_to: REPLY_TO, to, subject, html }),
  });
  if (!res.ok) throw new Error(`Email not sent (${res.status}): ${await res.text()}`);
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  try {
    const { event, id } = await req.json();
    if (event === "request" || event === "decided") {
      if (!id) return out({ error: "Missing id" }, 400);
      const { data: q, error } = await admin.rpc("cms_att_notify_info", { p_id: id, p_event: event });
      if (error) return out({ error: error.message }, 500);
      if (!q) return out({ ok: true, sent: [], note: "Nothing to send" });
      const test = q.is_test ? "[Test] " : "";
      const what = `${KIND[q.kind] || q.kind}${q.minutes ? ` (${hm(q.minutes)})` : ""}`;
      const head = `<p style="color:#555">${esc(q.name)}${q.employee_id ? ` (${esc(q.employee_id)})` : ""} · ${esc(day(q.work_date))} · <b>${esc(what)}</b></p>`;
      let to: string[] = [];
      if (event === "request") {
        to = [...new Set((q.to || []).filter(Boolean))] as string[];
        if (to.length) await send(to, `${test}Attendance request to approve: ${q.name}, ${day(q.work_date)}`,
          `<p>An attendance request is waiting for you.</p>${head}<p>Reason given:</p><blockquote>${esc(q.reason)}</blockquote>` +
          `<p>Open <b>My Attendance › Requests to approve</b> in the MyEden Group CMS to approve or reject it. Approved = excused; rejected = it stands.</p>${foot}`);
      } else {
        to = q.staff_email ? [q.staff_email] : [];
        const ok = q.status === "approved";
        if (to.length) await send(to, `${test}Attendance request ${ok ? "approved" : "not approved"}: ${day(q.work_date)}`,
          `<p>Your attendance request was <b>${ok ? "approved" : "not approved"}</b> by ${esc(q.decided_by_name || q.approver_name)}.</p>${head}` +
          (q.decision_note ? `<p>Note:</p><blockquote>${esc(q.decision_note)}</blockquote>` : "") +
          `<p>${ok ? "It is excused and will not count against you." : "It stands as recorded."}</p>${foot}`);
      }
      await admin.rpc("cms_att_notify_mark", { p_id: id, p_event: event });
      return out({ ok: true, sent: to.length });
    }
    if (event === "nightly") {
      const { data: n, error } = await admin.rpc("cms_att_nightly_info");
      if (error) return out({ error: error.message }, 500);
      const done: string[] = [];
      let mailed = 0;
      for (const a of n.absences || []) {
        try {
          if (a.email) {
            await send([a.email], `No clock-in on ${day(a.work_date)}`,
              `<p>Dear ${esc(a.name)},</p><p>There is no clock-in and no leave recorded for you on <b>${esc(day(a.work_date))}</b>${Number(a.days) === 0.5 ? " (half a day)" : ""}.</p>` +
              `<p>It will be taken as <b>annual leave if you have balance, otherwise unpaid leave</b>, after HR checks it at payroll.</p>` +
              `<p>If this is wrong (for example you were at work, on MC or on duty outside), open <b>My Attendance</b> in the MyEden Group CMS and tap <b>This is wrong</b> to tell your HOD / PIC why.</p>${foot}`);
            mailed++;
          }
          done.push(a.id);
        } catch (_) { /* try again tomorrow night */ }
      }
      const gone: string[] = [];
      const photos = (n.photos || []) as { id: string; path: string }[];
      for (let i = 0; i < photos.length; i += 100) {
        const part = photos.slice(i, i + 100);
        const { error: e2 } = await admin.storage.from("cms-att-photos").remove(part.map((p) => p.path));
        if (!e2) gone.push(...part.map((p) => p.id));
      }
      await admin.rpc("cms_att_nightly_done", { p_absences: done, p_photo_records: gone });
      return out({ ok: true, absences: mailed, photos_removed: gone.length });
    }
    return out({ error: "Unknown event" }, 400);
  } catch (e) {
    return out({ error: String((e as Error).message || e) }, 500);
  }
});
