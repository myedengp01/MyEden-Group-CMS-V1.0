// MyEden Group CMS V1.0 · Attendance (PRI-012 C1) · att-push (CLC 29 Dec 2026)
// Phone notifications (web push) for the alarm clock and the clock in / out reminders.
// Deployed as "att-push" (verify JWT off). The push key pair is made here the first time and kept in cms_push_keys (service role only).
//   POST { event: "key" }                          -> the public key, for the browser to subscribe
//   POST { event: "tick" }                         -> pg_cron every minute: send what is due (cms_att_push_due)
//   POST { event: "action", fire, token, action }  -> Snooze / Dismiss / done from the notification (one-time token per alarm)
//   POST { event: "test" } with the person's sign-in -> a test notification to their own phones
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const FN = `${Deno.env.get("SUPABASE_URL")}/functions/v1/att-push`;
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const out = (b: unknown, status = 200) => new Response(JSON.stringify(b), { status, headers: { ...cors, "Content-Type": "application/json" } });

let keys: { public_key: string; private_key: string } | null = null;
async function getKeys() {
  if (keys) return keys;
  let { data } = await admin.from("cms_push_keys").select("public_key, private_key").eq("id", 1).maybeSingle();
  if (!data) {
    const k = webpush.generateVAPIDKeys();
    await admin.from("cms_push_keys").upsert({ id: 1, public_key: k.publicKey, private_key: k.privateKey }, { onConflict: "id", ignoreDuplicates: true });
    ({ data } = await admin.from("cms_push_keys").select("public_key, private_key").eq("id", 1).maybeSingle());
  }
  if (!data) throw new Error("No push key");
  keys = data;
  webpush.setVapidDetails("mailto:claims@myeden.group", data.public_key, data.private_key);
  return keys;
}

type Sub = { id: string; endpoint: string; p256dh: string; auth: string };
async function sendAll(subs: Sub[], payload: unknown, ok: string[], gone: string[], failed: string[]) {
  await getKeys();
  await Promise.all(subs.map(async (s) => {
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, JSON.stringify(payload), { TTL: 600, urgency: "high" });
      ok.push(s.id);
    } catch (e) {
      const code = (e as { statusCode?: number }).statusCode;
      if (code === 404 || code === 410) gone.push(s.id); else failed.push(s.id);
    }
  }));
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  try {
    const b = await req.json().catch(() => ({}));
    if (b.event === "key") return out({ key: (await getKeys()).public_key });
    if (b.event === "tick") {
      const { data: due, error } = await admin.rpc("cms_att_push_due");
      if (error) return out({ error: error.message }, 500);
      const ok: string[] = [], gone: string[] = [], failed: string[] = [];
      for (const n of due || []) {
        await sendAll(n.subs || [], { fire: n.fire, token: n.token, kind: n.kind, title: n.title, body: n.body, vibrate: n.vibrate, can_snooze: n.can_snooze, fn: FN }, ok, gone, failed);
      }
      if (ok.length || gone.length || failed.length) await admin.rpc("cms_att_push_result", { p_ok: ok, p_gone: gone, p_failed: failed });
      return out({ ok: true, alarms: (due || []).length, sent: ok.length, gone: gone.length, failed: failed.length });
    }
    if (b.event === "action") {
      if (!b.fire || !b.token || !["snooze", "dismiss", "done"].includes(b.action)) return out({ error: "Missing" }, 400);
      const { data, error } = await admin.rpc("cms_att_alarm_act_token", { p_fire: b.fire, p_token: b.token, p_action: b.action });
      if (error) return out({ error: error.message }, 500);
      return out(data);
    }
    if (b.event === "test") {
      const jwt = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
      const { data: u } = await admin.auth.getUser(jwt);
      if (!u?.user) return out({ error: "Sign in first" }, 401);
      const { data: subs } = await admin.rpc("cms_att_push_subs_of", { p_user: u.user.id });
      const ok: string[] = [], gone: string[] = [], failed: string[] = [];
      await sendAll(subs || [], { kind: "test", title: "MyEden CMS · test", body: "Notifications work on this phone.", vibrate: true, can_snooze: false, fn: FN }, ok, gone, failed);
      if (ok.length || gone.length || failed.length) await admin.rpc("cms_att_push_result", { p_ok: ok, p_gone: gone, p_failed: failed });
      return out({ ok: true, sent: ok.length, gone: gone.length, failed: failed.length });
    }
    return out({ error: "Unknown event" }, 400);
  } catch (e) {
    return out({ error: String((e as Error).message || e) }, 500);
  }
});
