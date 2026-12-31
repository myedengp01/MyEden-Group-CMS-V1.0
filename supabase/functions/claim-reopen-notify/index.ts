// MyEden Group CMS V1.0 · claim-reopen-notify (CLC 31 Dec 2026)
// Deployed to Supabase as "claim-reopen-notify" (verify JWT on: called by the signed-in CMS right after a reopen).
//   POST { id }  (a cms_claim_reopens id) -> emails the claimant and the person who had approved it, once.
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
const FORM: Record<string, string> = { otcf: "Overtime Claim (OTCF)", scf: "Staff Claim (SCF)", mtcf: "Mileage Claim (MTCF)" };
const when = (d: string) => (d ? new Date(d).toLocaleString("en-GB", { day: "2-digit", month: "short", year: "numeric", hour: "2-digit", minute: "2-digit", timeZone: "Asia/Kuala_Lumpur" }) : "");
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
    const { id } = await req.json();
    if (!id) return out({ error: "Missing id" }, 400);
    const { data: x, error } = await admin.rpc("cms_claim_reopen_notify_info", { p_id: id });
    if (error) return out({ error: error.message }, 500);
    if (!x) return out({ ok: true, sent: 0, note: "Nothing to send" });
    const form = FORM[x.form] || String(x.form).toUpperCase();
    const waiting = x.mode === "waiting";
    const what = waiting ? "back to <b>waiting for approval</b>" : "<b>returned to the claimant for changes</b>";
    const head = `<p style="color:#555">${esc(form)} · <b>${esc(x.serial_no)}</b> · ${esc(x.claimant_name)}</p>` +
      `<p>Approved by ${esc(x.approver_name || "—")} on ${esc(when(x.approved_at))}; reopened by ${esc(x.by)} on ${esc(when(x.at))}.</p>` +
      `<p>Reason:</p><blockquote>${esc(x.reason)}</blockquote>`;
    let sent = 0;
    if (x.claimant_email) {
      await send([x.claimant_email], `Your claim ${x.serial_no}: approval reopened`,
        `<p>The approval of your claim has been reopened and the claim is ${what}.</p>${head}` +
        `<p>${waiting ? "It will be decided again; you do not need to do anything." : "Open <b>My Claims</b> in the MyEden Group CMS, correct the claim as asked and send it again."}</p>${foot}`);
      sent++;
    }
    if (x.approver_email && x.approver_email !== x.claimant_email) {
      await send([x.approver_email], `Approval reopened: ${x.serial_no} (${x.claimant_name})`,
        `<p>Your approval of this claim has been reopened. The claim is ${what}.</p>${head}${waiting ? "<p>It is back in the list of claims to approve.</p>" : ""}${foot}`);
      sent++;
    }
    await admin.rpc("cms_claim_reopen_notify_mark", { p_id: id });
    return out({ ok: true, sent });
  } catch (e) {
    return out({ error: String((e as Error)?.message || e) }, 500);
  }
});
