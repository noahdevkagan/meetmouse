// Mouse+Rhino Sync storage: end-to-end encrypted items per account.
//
// The apps seal every item on the Mac with the account key (which never
// reaches this Worker) and upload the sealed bytes. The server stores them
// in R2 and keeps a little metadata in D1 (version, size, dates, deleted)
// so a Mac or the web app can ask "what changed since cursor N".
//
//   PUT    /api/sync/items/<app>/<id>   body: sealed bytes → {version, seq}
//   GET    /api/sync/items/<app>/<id>   → sealed bytes (X-Sync-Version)
//   DELETE /api/sync/items/<app>/<id>   → tombstone, R2 object removed
//   GET    /api/sync/changes?app=&since=&limit= → {items, cursor, more}
//   GET    /api/sync/key                → {envelope}
//   PUT    /api/sync/key {envelope}     → create once (409 if one exists)
//   DELETE /api/sync/key                → start over: envelope and every item
//   POST   /api/sync/pairings {wrapped} → {id, expires_at}: one-time pairing
//   GET    /api/sync/pairings/<id>      → {wrapped}, once, same account, 10 min
//   /api/sync/teams…                    team spaces for Sync accounts (teams.js)
//
// Access: writes need an entitled account; reads (and deletes) stay open
// for READ_AFTER_LAPSE_DAYS after Sync lapses so people can export.
import { accountSubscription, authenticate, randomToken, readJSON } from "./accounts.js";
import { syncAccess } from "./entitlement.js";
import { handleSyncTeam, syncTeamRoute } from "./teams.js";

export const SYNC_APPS = new Set(["meetmouse", "rhino"]);
export const MAX_ITEM_BYTES = 8 * 1024 * 1024;
// Sealed format: 1 version byte + 12-byte nonce + ciphertext + 16-byte tag.
export const MIN_ITEM_BYTES = 1 + 12 + 16 + 1;
export const MAX_ACCOUNT_BYTES = 2 * 1024 * 1024 * 1024;
export const MAX_LIVE_ITEMS = 50_000;
export const CHANGES_PAGE_SIZE = 500;
const MAX_ENVELOPE_CHARS = 4096;
const ID = "[A-Za-z0-9_-]{22}";
// Pairing: nonce(12) ‖ AES-GCM(items key, 32) ‖ tag(16) = 60 bytes.
export const PAIRING_TTL_SECONDS = 10 * 60;
export const MAX_LIVE_PAIRINGS = 10;
const WRAPPED_PAIRING = /^[A-Za-z0-9_-]{80}$/;

const now = () => Math.floor(Date.now() / 1000);

export function syncRoute(pathname) {
  if (pathname === "/api/sync/changes") return { action: "changes" };
  if (pathname === "/api/sync/key") return { action: "key" };
  if (pathname === "/api/sync/pairings") return { action: "pairings" };
  const pairing = pathname.match(new RegExp(`^/api/sync/pairings/(${ID})$`));
  if (pairing) return { action: "pairing", pairingID: pairing[1] };
  const match = pathname.match(new RegExp(`^/api/sync/items/([a-z]+)/(${ID})$`));
  if (match && SYNC_APPS.has(match[1])) return { action: "item", app: match[1], itemID: match[2] };
  return null;
}

// One R2 object per write, named by the write's seq (unique per account),
// so PUTs and DELETEs racing on one item can never leave a live D1 row
// pointing at bytes another request removed or overwrote: D1 decides which
// write is current (conditional on the version read), and a request only
// removes the object of the write it replaced, or its own when it lost.
export function objectKey(accountID, app, itemID, seq) {
  return `sync/${accountID}/${app}/${itemID}/${seq}`;
}

const changed = result => Number(result?.meta?.changes ?? result?.changes ?? 0);

async function access(env, accountID) {
  const time = now();
  const { effective } = await accountSubscription(env, accountID, time);
  return syncAccess(effective, time, env);
}

async function nextSeq(env, accountID) {
  const row = await env.DB.prepare(
    `INSERT INTO sync_cursors (account_id, seq) VALUES (?1, 1)
     ON CONFLICT (account_id) DO UPDATE SET seq = seq + 1
     RETURNING seq`,
  ).bind(accountID).first();
  return Number(row.seq);
}

async function readBody(request, reply) {
  const declared = Number(request.headers.get("content-length") ?? "0");
  if (declared > MAX_ITEM_BYTES) return { failure: reply.error("This item is too large to sync (8 MB limit).", 413) };
  const bytes = new Uint8Array(await request.arrayBuffer());
  if (bytes.byteLength > MAX_ITEM_BYTES) return { failure: reply.error("This item is too large to sync (8 MB limit).", 413) };
  if (bytes.byteLength < MIN_ITEM_BYTES || bytes[0] !== 1) {
    return { failure: reply.error("That isn't a sealed sync item.", 400) };
  }
  return { bytes };
}

async function putItem(request, env, account, route, reply) {
  const { write } = await access(env, account.accountID);
  if (!write) return reply.error("Sync isn't active on this account.", 402);
  const { bytes, failure } = await readBody(request, reply);
  if (failure) return failure;

  const existing = await env.DB.prepare(
    "SELECT version, size, deleted, seq FROM sync_items WHERE account_id = ?1 AND app = ?2 AND item_id = ?3",
  ).bind(account.accountID, route.app, route.itemID).first();
  const usage = await env.DB.prepare(
    "SELECT count(*) AS items, coalesce(sum(size), 0) AS bytes FROM sync_items WHERE account_id = ?1 AND deleted = 0",
  ).bind(account.accountID).first();
  const replacing = existing && !existing.deleted ? Number(existing.size) : 0;
  if (!replacing && Number(usage.items) >= MAX_LIVE_ITEMS) {
    return reply.error("This account has reached the sync item limit.", 507);
  }
  if (Number(usage.bytes) - replacing + bytes.byteLength > MAX_ACCOUNT_BYTES) {
    return reply.error("This account has reached its sync storage limit.", 507);
  }

  const version = existing ? Number(existing.version) + 1 : 1;
  const seq = await nextSeq(env, account.accountID);
  const key = objectKey(account.accountID, route.app, route.itemID, seq);
  await env.SYNC_BUCKET.put(key, bytes);
  const time = now();
  const result = existing
    ? await env.DB.prepare(
      `UPDATE sync_items SET version = ?4, size = ?5, updated_at = ?6, deleted = 0, seq = ?7
       WHERE account_id = ?1 AND app = ?2 AND item_id = ?3 AND version = ?8`,
    ).bind(account.accountID, route.app, route.itemID, version, bytes.byteLength, time, seq,
      Number(existing.version)).run()
    : await env.DB.prepare(
      `INSERT OR IGNORE INTO sync_items (account_id, app, item_id, version, size, updated_at, deleted, seq)
       VALUES (?1, ?2, ?3, ?4, ?5, ?6, 0, ?7)`,
    ).bind(account.accountID, route.app, route.itemID, version, bytes.byteLength, time, seq).run();
  if (changed(result) !== 1) {
    // Another device wrote or deleted this item in the meantime: nothing
    // points at the bytes just stored.
    await env.SYNC_BUCKET.delete(key);
    return reply.error("This meeting changed on another device at the same moment. It will retry.", 409);
  }
  if (existing && !existing.deleted) {
    await env.SYNC_BUCKET.delete(objectKey(account.accountID, route.app, route.itemID, Number(existing.seq)));
  }
  return reply.json({ version, seq, size: bytes.byteLength }, existing ? 200 : 201);
}

async function getItem(env, account, route, reply) {
  const { read } = await access(env, account.accountID);
  if (!read) return reply.error("Sync isn't active on this account.", 402);
  // Twice: a PUT landing between the row read and the object read removes
  // the object the first read pointed at.
  for (let attempt = 0; attempt < 2; attempt++) {
    const row = await env.DB.prepare(
      "SELECT version, deleted, seq FROM sync_items WHERE account_id = ?1 AND app = ?2 AND item_id = ?3",
    ).bind(account.accountID, route.app, route.itemID).first();
    if (!row || row.deleted) break;
    const object = await env.SYNC_BUCKET.get(objectKey(account.accountID, route.app, route.itemID, Number(row.seq)));
    if (object) return reply.bytes(await object.arrayBuffer(), { "X-Sync-Version": String(row.version) });
  }
  return reply.error("Not found.", 404);
}

async function deleteItem(env, account, route, reply) {
  const { read } = await access(env, account.accountID);
  if (!read) return reply.error("Sync isn't active on this account.", 402);
  const row = await env.DB.prepare(
    "SELECT version, deleted, seq FROM sync_items WHERE account_id = ?1 AND app = ?2 AND item_id = ?3",
  ).bind(account.accountID, route.app, route.itemID).first();
  if (!row || row.deleted) return reply.empty();
  const seq = await nextSeq(env, account.accountID);
  const result = await env.DB.prepare(
    `UPDATE sync_items SET deleted = 1, size = 0, version = version + 1, updated_at = ?4, seq = ?5
     WHERE account_id = ?1 AND app = ?2 AND item_id = ?3 AND version = ?6`,
  ).bind(account.accountID, route.app, route.itemID, now(), seq, Number(row.version)).run();
  if (changed(result) !== 1) {
    return reply.error("This meeting changed on another device at the same moment. It will retry.", 409);
  }
  await env.SYNC_BUCKET.delete(objectKey(account.accountID, route.app, route.itemID, Number(row.seq)));
  return reply.empty();
}

async function changes(env, account, url, reply) {
  const { read, write } = await access(env, account.accountID);
  if (!read) return reply.error("Sync isn't active on this account.", 402);
  const app = url.searchParams.get("app") ?? "meetmouse";
  if (!SYNC_APPS.has(app)) return reply.error("Unknown app.", 400);
  const since = Number(url.searchParams.get("since") ?? "0");
  if (!Number.isInteger(since) || since < 0) return reply.error("Invalid cursor.", 400);
  const requested = Number(url.searchParams.get("limit") ?? CHANGES_PAGE_SIZE);
  const limit = Number.isInteger(requested) && requested > 0 ? Math.min(requested, CHANGES_PAGE_SIZE) : CHANGES_PAGE_SIZE;
  const rows = await env.DB.prepare(
    `SELECT item_id, version, size, updated_at, deleted, seq FROM sync_items
     WHERE account_id = ?1 AND app = ?2 AND seq > ?3 ORDER BY seq LIMIT ?4`,
  ).bind(account.accountID, app, since, limit + 1).all();
  const all = rows.results ?? [];
  const page = all.slice(0, limit);
  return reply.json({
    items: page.map(row => ({
      id: row.item_id,
      version: Number(row.version),
      size: Number(row.size),
      updated_at: Number(row.updated_at),
      deleted: Boolean(row.deleted),
      seq: Number(row.seq),
    })),
    cursor: page.length ? Number(page.at(-1).seq) : since,
    more: all.length > limit,
    writable: write,
  });
}

// The envelope is the app's JSON, checked for shape only: it must be a
// small object of short base64url/number fields, nothing else.
export function validEnvelope(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) return false;
  if (value.v !== 1) return false;
  for (const field of ["salt", "nonce", "ciphertext"]) {
    if (typeof value[field] !== "string" || !/^[A-Za-z0-9_-]{16,200}$/.test(value[field])) return false;
  }
  return Object.keys(value).every(key => ["v", "salt", "nonce", "ciphertext"].includes(key));
}

async function getKey(env, account, reply) {
  const { read } = await access(env, account.accountID);
  if (!read) return reply.error("Sync isn't active on this account.", 402);
  const row = await env.DB.prepare("SELECT envelope, created_at FROM sync_key_envelopes WHERE account_id = ?1")
    .bind(account.accountID).first();
  if (!row) return reply.error("No sync key yet.", 404);
  return reply.json({ envelope: JSON.parse(row.envelope), created_at: Number(row.created_at) });
}

async function putKey(request, env, account, reply) {
  const { write } = await access(env, account.accountID);
  if (!write) return reply.error("Sync isn't active on this account.", 402);
  const { body, failure } = await readJSON(request, reply);
  if (failure) return failure;
  if (!validEnvelope(body.envelope)) return reply.error("Invalid key envelope.", 400);
  const text = JSON.stringify(body.envelope);
  if (text.length > MAX_ENVELOPE_CHARS) return reply.error("Invalid key envelope.", 400);
  const time = now();
  // Create-only: a second Mac must never replace the key the first one
  // sealed everything with. Starting over is DELETE, which wipes the items.
  const result = await env.DB.prepare(
    `INSERT OR IGNORE INTO sync_key_envelopes (account_id, envelope, created_at, updated_at)
     VALUES (?1, ?2, ?3, ?3)`,
  ).bind(account.accountID, text, time).run();
  if (changed(result) !== 1) {
    return reply.error("This account already has a sync key. Enter its recovery key instead.", 409);
  }
  return reply.json({ created_at: time }, 201);
}

/// Start over: the envelope, every item's metadata and every R2 object.
async function deleteKey(env, account, reply) {
  const prefix = `sync/${account.accountID}/`;
  // Always list from the start: each pass deletes what it saw, so a
  // cursor from before the delete would skip keys. Capped so one request
  // can't spin forever (an account holds at most MAX_LIVE_ITEMS objects).
  for (let pass = 0; pass < 200; pass++) {
    const listed = await env.SYNC_BUCKET.list({ prefix });
    const keys = listed.objects.map(object => object.key);
    if (!keys.length) break;
    await env.SYNC_BUCKET.delete(keys);
    if (!listed.truncated) break;
  }
  await env.DB.prepare("DELETE FROM sync_items WHERE account_id = ?1").bind(account.accountID).run();
  await env.DB.prepare("DELETE FROM sync_key_envelopes WHERE account_id = ?1").bind(account.accountID).run();
  // The cursor stays: a Mac holding an old cursor must not miss new items.
  return reply.empty();
}

// ---- One-time pairing (Mac → browser) ----------------------------------------
//
// The pairing link used to carry the items key itself in its fragment, where
// it stayed in browser history (and history sync) for good. Now the Mac seals
// the items key under a random one-time secret, parks the sealed bytes here,
// and the link carries only the pairing id and that secret. The bytes are
// handed out once, to the same account, within 10 minutes; after that the
// secret in anyone's history opens nothing.

async function createPairing(request, env, account, reply) {
  const { read } = await access(env, account.accountID);
  if (!read) return reply.error("Sync isn't active on this account.", 402);
  const { body, failure } = await readJSON(request, reply);
  if (failure) return failure;
  if (typeof body.wrapped !== "string" || !WRAPPED_PAIRING.test(body.wrapped)) {
    return reply.error("Invalid pairing.", 400);
  }
  const time = now();
  await env.DB.prepare("DELETE FROM sync_pairings WHERE account_id = ?1 AND expires_at <= ?2")
    .bind(account.accountID, time).run();
  const live = await env.DB.prepare("SELECT count(*) AS total FROM sync_pairings WHERE account_id = ?1")
    .bind(account.accountID).first();
  if (Number(live?.total ?? 0) >= MAX_LIVE_PAIRINGS) {
    return reply.error("Too many open pairing links. Wait a few minutes and try again.", 429);
  }
  const id = randomToken(16);
  const expiresAt = time + PAIRING_TTL_SECONDS;
  await env.DB.prepare(
    "INSERT INTO sync_pairings (id, account_id, wrapped, created_at, expires_at) VALUES (?1, ?2, ?3, ?4, ?5)",
  ).bind(id, account.accountID, body.wrapped, time, expiresAt).run();
  return reply.json({ id, expires_at: expiresAt }, 201);
}

async function takePairing(env, account, route, reply) {
  const { read } = await access(env, account.accountID);
  if (!read) return reply.error("Sync isn't active on this account.", 402);
  const row = await env.DB.prepare(
    "SELECT wrapped, expires_at FROM sync_pairings WHERE id = ?1 AND account_id = ?2",
  ).bind(route.pairingID, account.accountID).first();
  const gone = () => reply.error("That link or QR code expired or was already used. Make a new one on your Mac.", 410);
  if (!row) return gone();
  // Single use: whoever deletes the row gets the bytes.
  const taken = await env.DB.prepare("DELETE FROM sync_pairings WHERE id = ?1 AND account_id = ?2")
    .bind(route.pairingID, account.accountID).run();
  if (changed(taken) !== 1 || Number(row.expires_at) <= now()) return gone();
  return reply.json({ wrapped: row.wrapped });
}

/// Daily: drop pairings nobody used.
export async function sweepExpiredPairings(env, time) {
  await env.DB.prepare("DELETE FROM sync_pairings WHERE expires_at <= ?1").bind(time).run();
}

/// Returns a Response for a sync route, or null.
export async function handleSync(request, env, url, reply) {
  const teamRoute = syncTeamRoute(url.pathname);
  const route = teamRoute ? null : syncRoute(url.pathname);
  if (!route && !teamRoute) return null;
  const account = await authenticate(request, env, url);
  if (!account) return reply.error("Sign in required.", 401);
  if (teamRoute) {
    // Team spaces live in D1, not the Sync bucket (teams.js).
    const time = now();
    const { effective } = await accountSubscription(env, account.accountID, time);
    return handleSyncTeam(teamRoute, request, env, url, account, effective, reply, time);
  }
  if (!env.SYNC_BUCKET) return reply.error("Sync storage isn't set up yet.", 503);
  const method = request.method;
  if (route.action === "item") {
    if (method === "PUT") return putItem(request, env, account, route, reply);
    if (method === "GET") return getItem(env, account, route, reply);
    if (method === "DELETE") return deleteItem(env, account, route, reply);
  }
  if (route.action === "changes" && method === "GET") return changes(env, account, url, reply);
  if (route.action === "key") {
    if (method === "GET") return getKey(env, account, reply);
    if (method === "PUT") return putKey(request, env, account, reply);
    if (method === "DELETE") return deleteKey(env, account, reply);
  }
  if (route.action === "pairings" && method === "POST") return createPairing(request, env, account, reply);
  if (route.action === "pairing" && method === "GET") return takePairing(env, account, route, reply);
  return reply.error("Method not allowed.", 405);
}
