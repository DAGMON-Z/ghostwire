// Ghostwire access service (Cloudflare Worker).
//
// Apps call it once, silently, on first launch: no sign-up, no sign-in. It hands
// each device its own login from a pool of accounts that the servers created in
// advance, so access works instantly. Servers check in every few seconds (outbound
// only) to refill the pool and learn about revoked accounts.
//
//   POST /v1/access        {device}                       -> {access}   (the apps)
//   GET  /v1/profile/DEVICE                               -> sing-box profile (phones, Macs: the website)
//   POST /v1/server/sync   {server, info, accounts}       -> {pool, revoked} (servers, token)
//   POST /v1/admin/revoke  {device | id}                  -> {ok}       (you, token)
//   GET  /v1/admin/stats                                  -> counts     (you, token)

import { mobileProfile } from "./profile.js";

// The download website runs on another address, so browsers need CORS on the public endpoints.
const CORS = {
  "access-control-allow-origin": "*",
  "access-control-allow-methods": "GET, POST, OPTIONS",
  "access-control-allow-headers": "content-type",
  "access-control-max-age": "86400",
};
const json = (body, status = 200, extra = {}) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", ...extra } });
const now = () => Math.floor(Date.now() / 1000);

async function sha256(text) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function authorized(req, env) {
  const got = req.headers.get("authorization") || "";
  const want = `Bearer ${env.SYNC_TOKEN}`;
  if (!env.SYNC_TOKEN || got.length !== want.length) return false;
  let diff = 0; // constant-time compare
  for (let i = 0; i < want.length; i++) diff |= got.charCodeAt(i) ^ want.charCodeAt(i);
  return diff === 0;
}

async function body(req) {
  try { return await req.json(); } catch { return {}; }
}

// ---- apps ---------------------------------------------------------------------------
// This device's access record, or a Response explaining why not.
async function assign(req, env, device) {
  if (typeof device !== "string" || !/^[0-9a-f]{32}$/.test(device)) {
    return json({ error: "bad device id" }, 400, CORS);
  }
  const db = env.DB;

  // Same device again (reinstall, second launch): same login back.
  let acct = await db.prepare("SELECT * FROM accounts WHERE device = ? AND revoked = 0").bind(device).first();

  if (!acct) {
    const banned = await db.prepare("SELECT 1 FROM accounts WHERE device = ? AND revoked = 1").bind(device).first();
    if (banned) return json({ error: "Access for this device was turned off." }, 403, CORS);
  }

  if (!acct) {
    // Gentle limit per network per day, so nobody can drain the pool. Mobile networks
    // put many people behind one IP, so it isn't tiny.
    const ip = req.headers.get("cf-connecting-ip") || "unknown";
    const day = new Date().toISOString().slice(0, 10);
    const key = (await sha256(ip + env.SYNC_TOKEN)) + day;
    const limit = Number(env.MAX_PER_IP_PER_DAY || 30);
    const row = await db
      .prepare("INSERT INTO ratelimit (key, day, n) VALUES (?, ?, 1) ON CONFLICT(key) DO UPDATE SET n = n + 1 RETURNING n")
      .bind(key, day).first();
    if (row.n > limit) return json({ error: "Too many new devices from this network today. Try tomorrow." }, 429, CORS);

    // Take one ready account from the pool (atomic: two devices can't get the same one).
    for (let attempt = 0; attempt < 3 && !acct; attempt++) {
      try {
        acct = await db.prepare(
          `UPDATE accounts SET device = ?, assigned = ?
           WHERE id = (SELECT a.id FROM accounts a JOIN servers s ON s.id = a.server
                       WHERE a.device IS NULL AND a.revoked = 0 AND s.seen > ?
                       ORDER BY a.created LIMIT 1)
           RETURNING *`).bind(device, now(), now() - 300).first();
      } catch {
        // UNIQUE(device) race: this device was just served by a parallel request.
        acct = await db.prepare("SELECT * FROM accounts WHERE device = ? AND revoked = 0").bind(device).first();
      }
    }
    if (!acct) return json({ error: "Ghostwire is full right now. Try again in a minute." }, 503, CORS);
  }

  const server = await db.prepare("SELECT info FROM servers WHERE id = ?").bind(acct.server).first();
  if (!server) return json({ error: "Ghostwire is full right now. Try again in a minute." }, 503, CORS);
  return { ...JSON.parse(server.info), uuid: acct.uuid, hp: acct.hp };
}

async function access(req, env) {
  const { device } = await body(req);
  const a = await assign(req, env, device);
  return a instanceof Response ? a : json({ access: a }, 200, CORS);
}

// A ready profile for the sing-box apps. The apps re-download it every hour, so a
// device keeps working if server details ever change; same device, same login.
async function profile(req, env, device) {
  const a = await assign(req, env, device.replace(/\.json$/, ""));
  if (a instanceof Response) return a;
  return json(mobileProfile(a), 200, { ...CORS, "cache-control": "no-store" });
}

// ---- servers ------------------------------------------------------------------------
async function sync(req, env) {
  if (!authorized(req, env)) return json({ error: "unauthorized" }, 401);
  const { server, info, accounts = [] } = await body(req);
  if (typeof server !== "string" || !info || typeof info !== "object") return json({ error: "bad request" }, 400);
  const db = env.DB;
  const t = now();
  const stmts = [
    db.prepare("INSERT INTO servers (id, info, seen) VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET info = excluded.info, seen = excluded.seen")
      .bind(server, JSON.stringify(info), t),
  ];
  for (const a of accounts.slice(0, 500)) {
    if (typeof a.id === "string" && typeof a.uuid === "string" && typeof a.hp === "string") {
      stmts.push(db.prepare("INSERT OR IGNORE INTO accounts (id, server, uuid, hp, created) VALUES (?, ?, ?, ?, ?)")
        .bind(a.id, server, a.uuid, a.hp, t));
    }
  }
  stmts.push(db.prepare("DELETE FROM ratelimit WHERE day < ?").bind(new Date(Date.now() - 2 * 864e5).toISOString().slice(0, 10)));
  await db.batch(stmts);

  const pool = await db.prepare("SELECT COUNT(*) AS n FROM accounts WHERE server = ? AND device IS NULL AND revoked = 0").bind(server).first();
  const revoked = await db.prepare("SELECT id FROM accounts WHERE server = ? AND revoked = 1").bind(server).all();
  return json({ pool: pool.n, revoked: revoked.results.map((r) => r.id) });
}

// ---- you ----------------------------------------------------------------------------
async function revoke(req, env) {
  if (!authorized(req, env)) return json({ error: "unauthorized" }, 401);
  const { device, id } = await body(req);
  const res = device
    ? await env.DB.prepare("UPDATE accounts SET revoked = 1 WHERE device = ?").bind(device).run()
    : await env.DB.prepare("UPDATE accounts SET revoked = 1 WHERE id = ?").bind(id || "").run();
  return json({ ok: res.meta.changes > 0 });
}

async function stats(req, env) {
  if (!authorized(req, env)) return json({ error: "unauthorized" }, 401);
  const rows = await env.DB.prepare(
    `SELECT server, SUM(device IS NOT NULL AND revoked = 0) AS users, SUM(device IS NULL AND revoked = 0) AS pool,
            SUM(revoked) AS revoked FROM accounts GROUP BY server`).all();
  return json({ servers: rows.results });
}

export default {
  async fetch(req, env) {
    const { pathname } = new URL(req.url);
    try {
      if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
      if (req.method === "POST" && pathname === "/v1/access") return await access(req, env);
      if (req.method === "GET" && pathname.startsWith("/v1/profile/")) return await profile(req, env, pathname.slice(12));
      if (req.method === "POST" && pathname === "/v1/server/sync") return await sync(req, env);
      if (req.method === "POST" && pathname === "/v1/admin/revoke") return await revoke(req, env);
      if (req.method === "GET" && pathname === "/v1/admin/stats") return await stats(req, env);
      if (pathname === "/") return new Response("ok");
      return json({ error: "not found" }, 404);
    } catch (err) {
      return json({ error: "internal error" }, 500);
    }
  },
};
