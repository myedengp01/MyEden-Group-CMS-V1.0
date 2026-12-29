// MyEden Group CMS · service worker: makes the CMS installable as an app.
// Nothing is cached, so every page and every update always comes straight from the server;
// when there is no connection, opening the app shows a short "you are offline" page instead of a browser error.
// PRI-012 C1 (v2026.12.29): phone notifications for the alarm clock and the clock in / out reminders (Snooze / Clock in / Dismiss).
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (e) => e.waitUntil(self.clients.claim()));
self.addEventListener('fetch', (e) => {
  if (e.request.mode !== 'navigate') return;
  e.respondWith(fetch(e.request).catch(() => new Response(
    '<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>MyEden Group CMS · offline</title>' +
    '<body style="margin:0;min-height:100vh;display:grid;place-items:center;font-family:system-ui,sans-serif;background:#f2f5fb;color:#0f1d36;text-align:center">' +
    '<div><img src="../assets/icons/icon-192.png" width="96" height="96" alt=""><h1 style="font-size:20px">You are offline</h1>' +
    '<p style="color:#5c6a82">MyEden Group CMS needs an internet connection. Reconnect and try again.</p>' +
    '<button onclick="location.reload()" style="padding:10px 18px;border-radius:10px;border:0;background:#0072bc;color:#fff;font:inherit">Try again</button></div>',
    { headers: { 'Content-Type': 'text/html; charset=utf-8' } })));
});

const VIBRATE = [800, 400, 800, 400, 800, 400, 800, 400, 800];
self.addEventListener('push', (e) => {
  let d = {}; try { d = e.data ? e.data.json() : {}; } catch (x) { d = { title: 'MyEden CMS', body: e.data ? e.data.text() : '' }; }
  e.waitUntil((async () => {
    // the CMS is open in front of the person: ring inside it (sound, vibration, Snooze) instead of a notification
    const wins = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    const front = wins.find((w) => w.visibilityState === 'visible' && w.focused);
    if (front) { front.postMessage({ type: 'att-alarm', alarm: d }); return; }
    const isRem = d.kind === 'remind_in' || d.kind === 'remind_out';
    const actions = [];
    if (d.can_snooze) actions.push({ action: 'snooze', title: 'Snooze' });
    actions.push({ action: 'open', title: isRem ? (d.kind === 'remind_in' ? 'Clock in' : 'Clock out') : 'Open' });
    if (!d.can_snooze) actions.push({ action: 'dismiss', title: 'Dismiss' });
    await self.registration.showNotification(d.title || 'MyEden CMS', {
      body: d.body || '', tag: `att-${d.fire || d.kind || 'msg'}`, renotify: true, requireInteraction: d.kind !== 'test',
      vibrate: d.vibrate ? VIBRATE : undefined, silent: false, icon: '../assets/icons/icon-192.png', badge: '../assets/icons/icon-192.png',
      actions, data: d, timestamp: Date.now(),
    });
  })());
});
const act = (d, action) => (d && d.fire && d.token && d.fn
  ? fetch(d.fn, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ event: 'action', fire: d.fire, token: d.token, action }) }).catch(() => {})
  : Promise.resolve());
self.addEventListener('notificationclick', (e) => {
  const d = e.notification.data || {}; e.notification.close();
  e.waitUntil((async () => {
    if (e.action === 'snooze') return act(d, 'snooze');
    if (e.action === 'dismiss') return act(d, 'dismiss');
    await act(d, d.kind === 'alarm' || d.kind === 'test' ? 'dismiss' : 'done');
    const url = new URL('./#/me/attendance', self.registration.scope).href;
    const wins = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    const w = wins.find((x) => x.url.startsWith(self.registration.scope));
    if (w) { await w.focus(); try { await w.navigate(url); } catch (x) { w.postMessage({ type: 'att-open' }); } return; }
    await self.clients.openWindow(url);
  })());
});
// swiped away = dismissed
self.addEventListener('notificationclose', (e) => { const d = e.notification.data || {}; if (d.kind === 'alarm') e.waitUntil(act(d, 'dismiss')); });
