import assert from "node:assert/strict";
import { webcrypto } from "node:crypto";
import test from "node:test";
import { loadWorker, makeEnv } from "./harness.mjs";
import { lapsedAt, syncAccess } from "../src/entitlement.js";
import { syncRoute, validEnvelope } from "../src/sync.js";

const worker = await loadWorker();
const DAY = 24 * 60 * 60;
const now = () => Math.floor(Date.now() / 1000);
const ITEM = "AAAAAAAAAAAAAAAAAAAAAA";
const OTHER = "BBBBBBBBBBBBBBBBBBBBBB";

// A made-up sealed blob: version byte 1, then nonce + ciphertext + tag.
function sealed(fill = 7, length = 64) {
  const bytes = new Uint8Array(length).fill(fill);
  bytes[0] = 1;
  return bytes;
}

function fixture(t) {
  const { db, env } = makeEnv();
  Object.assign(env, { EMAIL_PROVIDER: "test", PUBLIC_BASE_URL: "https://meetmouse.com" });
  t.after(() => db.close());
  const req = (path, { method = "GET", body, headers = {}, session } = {}) =>
    worker.fetch(new Request("https://meetmouse.com" + path, {
      method,
      headers: {
        ...(session ? { Authorization: "Bearer " + session } : {}),
        ...(body !== undefined && !(body instanceof Uint8Array) ? { "Content-Type": "application/json" } : {}),
        ...headers,
      },
      body: body === undefined ? undefined : body instanceof Uint8Array ? body : JSON.stringify(body),
    }), env);
  const signIn = async (email = "sam@example.com") => {
    await req("/api/auth/start", { method: "POST", body: { email, app: "meetmouse" } });
    const code = env.SENT_EMAILS.at(-1).subject.match(/^(\d{6})/)[1];
    const reply = await req("/api/auth/verify", {
      method: "POST", body: { email, code, device: { app: "meetmouse", name: "Test Mac" } },
    });
    const { session } = await reply.json();
    const account = db.prepare("SELECT id FROM accounts WHERE email = ?").get(email);
    return { session, accountID: account.id };
  };
  const subscribe = (accountID, fields = {}) => {
    const row = {
      status: "active", current_period_end: now() + 20 * DAY, past_due_since: null,
      updated_at: now(), ...fields,
    };
    db.prepare(`INSERT OR REPLACE INTO subscriptions
      (account_id, status, current_period_end, past_due_since, updated_at) VALUES (?, ?, ?, ?, ?)`)
      .run(accountID, row.status, row.current_period_end, row.past_due_since, row.updated_at);
  };
  return { db, env, req, signIn, subscribe };
}

test("routes and envelope shape", () => {
  assert.deepEqual(syncRoute(`/api/sync/items/meetmouse/${ITEM}`), { action: "item", app: "meetmouse", itemID: ITEM });
  assert.deepEqual(syncRoute(`/api/sync/items/rhino/${ITEM}`), { action: "item", app: "rhino", itemID: ITEM });
  assert.equal(syncRoute(`/api/sync/items/web/${ITEM}`), null);
  assert.equal(syncRoute("/api/sync/items/meetmouse/short"), null);
  assert.equal(validEnvelope({ v: 1, salt: "EBESExQVFhcYGRobHB0eHw", nonce: "oKGio6Slpqeoqaqr", ciphertext: "x".repeat(64) }), true);
  assert.equal(validEnvelope({ v: 1, salt: "EBESExQVFhcYGRobHB0eHw", nonce: "oKGio6Slpqeoqaqr", ciphertext: "x".repeat(64), key: "plain" }), false);
  assert.equal(validEnvelope({ v: 2, salt: "a", nonce: "b", ciphertext: "c" }), false);
});

test("access: writes need Sync; reads last 30 days after it lapses", () => {
  const t = now();
  assert.deepEqual(syncAccess(null, t, {}), { write: false, read: false });
  assert.deepEqual(syncAccess({ status: "active", current_period_end: t + DAY, updated_at: t }, t, {}),
    { write: true, read: true });
  const canceled = { status: "canceled", current_period_end: t - 10 * DAY, updated_at: t - 10 * DAY };
  assert.equal(lapsedAt(canceled, {}), t - 10 * DAY + 3 * DAY);
  assert.deepEqual(syncAccess(canceled, t, {}), { write: false, read: true });
  const longGone = { status: "canceled", current_period_end: t - 40 * DAY, updated_at: t - 40 * DAY };
  assert.deepEqual(syncAccess(longGone, t, {}), { write: false, read: false });
  // Past due beyond the grace window: no writes, reads still fine.
  const pastDue = { status: "past_due", current_period_end: t + DAY, past_due_since: t - 5 * DAY, updated_at: t - 5 * DAY };
  assert.deepEqual(syncAccess(pastDue, t, {}), { write: false, read: true });
});

test("sign-in required, and a fresh account can't write", async t => {
  const { req, signIn } = fixture(t);
  assert.equal((await req(`/api/sync/items/meetmouse/${ITEM}`, { method: "PUT", body: sealed() })).status, 401);
  const { session } = await signIn();
  assert.equal((await req(`/api/sync/items/meetmouse/${ITEM}`, { method: "PUT", body: sealed(), session })).status, 402);
  assert.equal((await req("/api/sync/changes", { session })).status, 402);
});

test("put, get, replace, list changes and delete", async t => {
  const { req, signIn, subscribe, env, db } = fixture(t);
  const { session, accountID } = await signIn();
  subscribe(accountID);

  const first = await req(`/api/sync/items/meetmouse/${ITEM}`, { method: "PUT", body: sealed(7), session });
  assert.equal(first.status, 201);
  assert.deepEqual(await first.json(), { version: 1, seq: 1, size: 64 });
  const second = await req(`/api/sync/items/meetmouse/${OTHER}`, { method: "PUT", body: sealed(8, 100), session });
  assert.equal((await second.json()).seq, 2);

  // Stored as the exact bytes, under the account's prefix.
  assert.deepEqual([...env.SYNC_BUCKET.objects.keys()].sort(),
    [`sync/${accountID}/meetmouse/${ITEM}/1`, `sync/${accountID}/meetmouse/${OTHER}/2`]);
  const got = await req(`/api/sync/items/meetmouse/${ITEM}`, { session });
  assert.equal(got.status, 200);
  assert.equal(got.headers.get("content-type"), "application/octet-stream");
  assert.equal(got.headers.get("x-sync-version"), "1");
  assert.deepEqual(new Uint8Array(await got.arrayBuffer()), sealed(7));

  const replaced = await req(`/api/sync/items/meetmouse/${ITEM}`, { method: "PUT", body: sealed(9), session });
  assert.equal(replaced.status, 200);
  assert.deepEqual(await replaced.json(), { version: 2, seq: 3, size: 64 });
  // The replaced write's object is gone; the new one is under its own seq.
  assert.equal(env.SYNC_BUCKET.objects.has(`sync/${accountID}/meetmouse/${ITEM}/1`), false);
  assert.equal(env.SYNC_BUCKET.objects.has(`sync/${accountID}/meetmouse/${ITEM}/3`), true);

  let changes = await (await req("/api/sync/changes?app=meetmouse&since=0", { session })).json();
  assert.deepEqual(changes.items.map(item => [item.id, item.version, item.deleted]), [[OTHER, 1, false], [ITEM, 2, false]]);
  assert.equal(changes.cursor, 3);
  assert.equal(changes.more, false);
  assert.equal(changes.writable, true);

  // Paging: limit 1 hands out one change at a time.
  const page = await (await req("/api/sync/changes?app=meetmouse&since=0&limit=1", { session })).json();
  assert.equal(page.items.length, 1);
  assert.equal(page.more, true);
  assert.equal(page.cursor, 2);

  assert.equal((await req(`/api/sync/items/meetmouse/${ITEM}`, { method: "DELETE", session })).status, 204);
  assert.equal([...env.SYNC_BUCKET.objects.keys()].some(key => key.includes(ITEM)), false);
  assert.equal((await req(`/api/sync/items/meetmouse/${ITEM}`, { session })).status, 404);
  changes = await (await req("/api/sync/changes?app=meetmouse&since=3", { session })).json();
  assert.deepEqual(changes.items.map(item => [item.id, item.deleted, item.size]), [[ITEM, true, 0]]);
  // Deleting again changes nothing.
  assert.equal((await req(`/api/sync/items/meetmouse/${ITEM}`, { method: "DELETE", session })).status, 204);
  assert.equal(db.prepare("SELECT seq FROM sync_cursors").get().seq, 4);

  // Rhino items are a separate list.
  const rhino = await (await req("/api/sync/changes?app=rhino", { session })).json();
  assert.deepEqual(rhino.items, []);

  // Nothing readable is stored in D1.
  const row = db.prepare("SELECT * FROM sync_items WHERE item_id = ?").get(OTHER);
  assert.deepEqual(Object.keys(row).sort(), ["account_id", "app", "deleted", "item_id", "seq", "size", "updated_at", "version"]);
});

test("a PUT and a DELETE racing on one item never leave a live row without bytes", async t => {
  const { req, signIn, subscribe, env, db } = fixture(t);
  const { session, accountID } = await signIn();
  subscribe(accountID);
  await req(`/api/sync/items/meetmouse/${ITEM}`, { method: "PUT", body: sealed(1), session });

  // A DELETE lands after the PUT has read the row and stored its bytes,
  // before it writes D1: the PUT loses with 409 and cleans up after itself.
  const put = env.SYNC_BUCKET.put.bind(env.SYNC_BUCKET);
  let raced = false;
  env.SYNC_BUCKET.put = async (key, bytes) => {
    const stored = await put(key, bytes);
    if (!raced) {
      raced = true;
      assert.equal((await req(`/api/sync/items/meetmouse/${ITEM}`, { method: "DELETE", session })).status, 204);
    }
    return stored;
  };
  const late = await req(`/api/sync/items/meetmouse/${ITEM}`, { method: "PUT", body: sealed(2), session });
  assert.equal(late.status, 409);
  assert.equal(db.prepare("SELECT deleted FROM sync_items WHERE item_id = ?").get(ITEM).deleted, 1);
  assert.equal(env.SYNC_BUCKET.objects.size, 0);

  // The retry resurrects it, readable.
  const retry = await req(`/api/sync/items/meetmouse/${ITEM}`, { method: "PUT", body: sealed(3), session });
  assert.equal(retry.status, 200);
  const got = await req(`/api/sync/items/meetmouse/${ITEM}`, { session });
  assert.deepEqual(new Uint8Array(await got.arrayBuffer()), sealed(3));

  // Two PUTs racing: the second to reach D1 loses, and the winner's bytes stay.
  raced = false;
  env.SYNC_BUCKET.put = async (key, bytes) => {
    const stored = await put(key, bytes);
    if (!raced) {
      raced = true;
      assert.equal((await req(`/api/sync/items/meetmouse/${ITEM}`, { method: "PUT", body: sealed(4), session })).status, 200);
    }
    return stored;
  };
  assert.equal((await req(`/api/sync/items/meetmouse/${ITEM}`, { method: "PUT", body: sealed(5), session })).status, 409);
  const after = await req(`/api/sync/items/meetmouse/${ITEM}`, { session });
  assert.deepEqual(new Uint8Array(await after.arrayBuffer()), sealed(4));
  assert.equal(env.SYNC_BUCKET.objects.size, 1);
});

test("accounts can't see each other's items", async t => {
  const { req, signIn, subscribe } = fixture(t);
  const sam = await signIn("sam@example.com");
  const lee = await signIn("lee@example.com");
  subscribe(sam.accountID);
  subscribe(lee.accountID);
  await req(`/api/sync/items/meetmouse/${ITEM}`, { method: "PUT", body: sealed(), session: sam.session });
  assert.equal((await req(`/api/sync/items/meetmouse/${ITEM}`, { session: lee.session })).status, 404);
  const changes = await (await req("/api/sync/changes", { session: lee.session })).json();
  assert.deepEqual(changes.items, []);
});

test("rejects unsealed or oversized bodies", async t => {
  const { req, signIn, subscribe } = fixture(t);
  const { session, accountID } = await signIn();
  subscribe(accountID);
  const plain = new TextEncoder().encode("plain text that is long enough to pass the size check");
  assert.equal((await req(`/api/sync/items/meetmouse/${ITEM}`, { method: "PUT", body: plain, session })).status, 400);
  assert.equal((await req(`/api/sync/items/meetmouse/${ITEM}`, { method: "PUT", body: sealed(1, 10), session })).status, 400);
  const big = await req(`/api/sync/items/meetmouse/${ITEM}`, {
    method: "PUT", body: sealed(), session, headers: { "Content-Length": String(9 * 1024 * 1024) },
  });
  assert.equal(big.status, 413);
});

test("a lapsed account can read for 30 days but not write", async t => {
  const { req, signIn, subscribe } = fixture(t);
  const { session, accountID } = await signIn();
  subscribe(accountID);
  await req(`/api/sync/items/meetmouse/${ITEM}`, { method: "PUT", body: sealed(), session });
  subscribe(accountID, { status: "canceled", current_period_end: now() - 5 * DAY, updated_at: now() - 5 * DAY });
  assert.equal((await req(`/api/sync/items/meetmouse/${ITEM}`, { session })).status, 200);
  const changes = await (await req("/api/sync/changes", { session })).json();
  assert.equal(changes.writable, false);
  assert.equal(changes.items.length, 1);
  assert.equal((await req(`/api/sync/items/meetmouse/${OTHER}`, { method: "PUT", body: sealed(), session })).status, 402);
  subscribe(accountID, { status: "canceled", current_period_end: now() - 40 * DAY, updated_at: now() - 40 * DAY });
  assert.equal((await req(`/api/sync/items/meetmouse/${ITEM}`, { session })).status, 402);
});

const ENVELOPE = {
  v: 1, salt: "EBESExQVFhcYGRobHB0eHw", nonce: "oKGio6Slpqeoqaqr",
  ciphertext: "vSQzcLh_zB7RYP9gDZGp6sIu1VSvGQ_oCw_BlxtFMUsDT8GuYMhN2EJv8rTq1mw6",
};

test("key envelope: create once, read back, start over wipes everything", async t => {
  const { req, signIn, subscribe, env, db } = fixture(t);
  const { session, accountID } = await signIn();
  subscribe(accountID);
  assert.equal((await req("/api/sync/key", { session })).status, 404);
  assert.equal((await req("/api/sync/key", { method: "PUT", body: { envelope: ENVELOPE }, session })).status, 201);
  const conflict = await req("/api/sync/key", { method: "PUT", body: { envelope: { ...ENVELOPE, salt: "AAAAAAAAAAAAAAAAAAAAAA" } }, session });
  assert.equal(conflict.status, 409);
  assert.deepEqual((await (await req("/api/sync/key", { session })).json()).envelope, ENVELOPE);
  assert.equal((await req("/api/sync/key", { method: "PUT", body: { envelope: { v: 1, key: "x" } }, session })).status, 400);

  for (const id of [ITEM, OTHER, "CCCCCCCCCCCCCCCCCCCCCC"]) {
    await req(`/api/sync/items/meetmouse/${id}`, { method: "PUT", body: sealed(), session });
  }
  assert.equal(env.SYNC_BUCKET.objects.size, 3);
  assert.equal((await req("/api/sync/key", { method: "DELETE", session })).status, 204);
  assert.equal(env.SYNC_BUCKET.objects.size, 0);
  assert.equal(db.prepare("SELECT count(*) AS n FROM sync_items").get().n, 0);
  assert.equal((await req("/api/sync/key", { session })).status, 404);
  // The cursor keeps counting after a start over.
  const next = await (await req(`/api/sync/items/meetmouse/${ITEM}`, { method: "PUT", body: sealed(), session })).json();
  assert.equal(next.seq, 4);
});

// The Mac (tests/sync) seals with these exact rules; the web app (PR 3)
// opens with WebCrypto. Same vectors on both sides pin the format.
test("sealing format opens with WebCrypto (shared vectors with tests/sync)", async () => {
  const subtle = webcrypto.subtle;
  const enc = new TextEncoder();
  const from = text => new Uint8Array(Buffer.from(text, "base64url"));
  const accountKey = new Uint8Array(32).map((_, i) => i);
  const recovery = new Uint8Array(20).map((_, i) => 100 + i);

  const wrapBase = await subtle.importKey("raw", recovery, "HKDF", false, ["deriveKey"]);
  const wrapKey = await subtle.deriveKey(
    { name: "HKDF", hash: "SHA-256", salt: from(ENVELOPE.salt), info: enc.encode("meetmouse-sync-recovery-v1") },
    wrapBase, { name: "AES-GCM", length: 256 }, false, ["decrypt"]);
  const opened = new Uint8Array(await subtle.decrypt(
    { name: "AES-GCM", iv: from(ENVELOPE.nonce), additionalData: enc.encode("meetmouse-sync-envelope-v1") },
    wrapKey, from(ENVELOPE.ciphertext)));
  assert.deepEqual(opened, accountKey);

  const hmac = await subtle.importKey("raw", accountKey, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mac = async label => new Uint8Array(await subtle.sign("HMAC", hmac, enc.encode(label)));
  const itemID = Buffer.from((await mac("meetmouse-sync-id-v1:meetmouse:2026-01-02T10-00_demo.md")).slice(0, 16)).toString("base64url");
  assert.equal(itemID, "5Xvq7xibLB8LR49xYwt24A");
  const itemsKey = await subtle.importKey("raw", await mac("meetmouse-sync-items-v1"), "AES-GCM", false, ["decrypt"]);
  const blob = from("AaChoqOkpaanqKmqqw4WOW6HbKpOHjUv7qF8xUlZdnZu6NktcvHWkZyubQvc");
  assert.equal(blob[0], 1);
  const plain = await subtle.decrypt(
    { name: "AES-GCM", iv: blob.slice(1, 13), additionalData: enc.encode(`meetmouse-sync-v1:meetmouse:${itemID}`) },
    itemsKey, blob.slice(13));
  assert.equal(new TextDecoder().decode(plain), '{"hello":"sync"}');
});
