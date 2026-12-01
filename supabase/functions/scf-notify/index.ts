// MyEden Group CMS V1.0 · PRI-010 F1 · scf-notify (CLC 7 Nov 2026)
// Deployed to Supabase as "scf-notify" (verify JWT on). This file is the copy kept with the CMS.
// POST { event: "submitted" | "approved" | "disapproved" | "returned" | "paid", submission_id } from the CMS (signed in).
//   submitted   -> "claim received" to the claimant, "SCF claim to approve" to the CMS approvers (Finance / Admin / Director; a Director
//                  when an Admin made the claim)   (v2026.12.01: SCF needs approval again)
//   approved / disapproved (with reason) / returned (what to change) -> to the claimant
//   paid        -> "claim paid" to the claimant
// Only sends when the claim really is in that state. From MyEden Group <noreply@mail.myeden.group>, replies to claims@myeden.group.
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
const rm = (n: unknown) => "RM " + Number(n || 0).toLocaleString("en-MY", { minimumFractionDigits: 2, maximumFractionDigits: 2 });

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
    const { event, submission_id } = await req.json();
    if (!["submitted", "approved", "disapproved", "returned", "paid"].includes(event) || !submission_id) return out({ error: "Missing or unknown event" }, 400);
    const { data: c, error } = await admin.rpc("cms_scf_notify_info", { p_id: submission_id });
    if (error || !c) return out({ error: "Claim not found" }, 404);
    const head = `<p style="color:#555">Staff Claim (SCF) <b>${esc(c.serial_no)}</b> · ${esc(c.claimed_by)} · ${esc(c.period)} · <b>${rm(c.total)}</b></p>`;
    const foot = `<p style="color:#888;font-size:12px">MyEden Group CMS · <a href="${CMS}">${CMS}</a></p>`;
    const sent: string[] = [];
    const link = (path: string, label: string) => `<p><a href="${CMS}#/${path}" style="display:inline-block;background:#1c3d6e;color:#fff;padding:9px 16px;border-radius:6px;text-decoration:none">${label}</a></p>`;
    const hello = `<p>Hello ${esc(c.claimed_by)},</p>`;
    if (event === "submitted") {
      if (c.status !== "submitted") return out({ warning: "Claim is not submitted" });
      if (c.claimant_email) {
        await send([c.claimant_email], `Claim received: ${c.serial_no}`, `${hello}<p>Your staff claim has been received and is waiting for approval.</p>${head}${link("me/claims", "Follow it in My Claims")}${foot}`);
        sent.push("claimant");
      }
      const appr = (c.approvers || []).filter((e: string) => e && e !== c.claimant_email);
      if (appr.length) {
        await send(appr, `Staff claim (SCF) to approve: ${c.serial_no} (${c.claimed_by})`, `<p>You have a staff claim from ${esc(c.claimed_by)} to approve.</p>${head}${link(`approvals?claim=scf:${submission_id}`, "Open the claim in the CMS")}${foot}`);
        sent.push(`approvers:${appr.length}`);
      }
    } else if (event === "paid") {
      if (!c.paid) return out({ warning: "Claim is not marked as paid" });
      if (c.claimant_email) {
        await send([c.claimant_email], `Claim paid: ${c.serial_no}`, `${hello}<p>Your staff claim has been paid.</p>${head}${foot}`);
        sent.push("claimant");
      }
    } else {
      if (!c.claimant_email) return out({ warning: "Claimant email not found — not sent" });
      if (event === "approved") {
        if (c.status !== "approved") return out({ warning: "Claim is not approved" });
        await send([c.claimant_email], `Your staff claim has been approved: ${c.serial_no}`, `${hello}<p>Your staff claim has been approved by ${esc(c.approved_by || "your approver")} and is with Payroll / Accounts for processing.</p>${head}${link("me/claims", "See it in My Claims")}${foot}`);
      } else if (event === "disapproved") {
        if (c.status !== "disapproved") return out({ warning: "Claim is not disapproved" });
        await send([c.claimant_email], `Your staff claim was disapproved: ${c.serial_no}`, `${hello}<p>Your staff claim has been disapproved by ${esc(c.disapproved_by || "your approver")}.</p><p><b>Reason:</b> ${esc(c.disapproval_reason || "")}</p>${head}${link("me/claims", "Review it in My Claims")}${foot}`);
      } else {
        if (!c.returned) return out({ warning: "Claim is not returned for changes" });
        await send([c.claimant_email], `Your staff claim was returned for changes: ${c.serial_no}`, `${hello}<p>Your staff claim was returned for changes by ${esc(c.returned_by || "your approver")}.</p><p><b>What to change:</b> ${esc(c.revision_reason || "")}</p>${head}${link("me/claims", "Change it and send it again")}${foot}`);
      }
      sent.push("claimant");
    }
    return out({ ok: true, sent });
  } catch (e) {
    return out({ error: String((e as Error).message || e) }, 500);
  }
});
