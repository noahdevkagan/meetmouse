// Sync web app: the browser-side format code (src/app-core.js.txt) against
// the vectors the Mac pins in tests/sync, and the Worker bits the page needs.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { loadWorker, makeEnv } from "./harness.mjs";

const core = await import("data:text/javascript;base64,"
  + Buffer.from(readFileSync(new URL("../src/app-core.js.txt", import.meta.url))).toString("base64"));
const worker = await loadWorker();
const DAY = 24 * 60 * 60;
const now = () => Math.floor(Date.now() / 1000);

// Same as test/sync.test.mjs and tests/sync/main.swift.
const ENVELOPE = {
  v: 1, salt: "EBESExQVFhcYGRobHB0eHw", nonce: "oKGio6Slpqeoqaqr",
  ciphertext: "vSQzcLh_zB7RYP9gDZGp6sIu1VSvGQ_oCw_BlxtFMUsDT8GuYMhN2EJv8rTq1mw6",
};
// RecoveryKey.format(bytes 100...119) and the items key for account key 0...31.
const RECOVERY_TEXT = "CHJP-CSV8-D5N6-PV3D-DSQQ-0WBJ-EDT7-AXKQ";
const ITEMS_KEY = "7aH-bMMP_JwPySR1KUpMoMtE2rNNGxQpdZUtXd8h4zE";
const ITEM_ID = "5Xvq7xibLB8LR49xYwt24A";
const BLOB = "AaChoqOkpaanqKmqqw4WOW6HbKpOHjUv7qF8xUlZdnZu6NktcvHWkZyubQvc";
// SyncCrypto.sealPairing(items key, secret 0x40...0x5f, nonce 0xa0...0xab).
const PAIR_SECRET = "QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZXWFlaW1xdXl8";
const PAIR_WRAPPED = "oKGio6SlpqeoqaqrtI9N3DNo2gUqMVLu_3-QptCQGG0z6s2GXIqzV0uYTyN2Hz3fSeQwweNpzWQTtrOn";
const APP_ORIGIN = "https://app.meetmouse.com";

test("recovery key text parses like the Mac's", () => {
  const expected = new Uint8Array(20).map((_, i) => 100 + i);
  assert.deepEqual(core.parseRecoveryKey(RECOVERY_TEXT), expected);
  assert.deepEqual(core.parseRecoveryKey(RECOVERY_TEXT.toLowerCase().replaceAll("-", " ")), expected);
  assert.deepEqual(core.parseRecoveryKey(RECOVERY_TEXT.replaceAll("0", "O")), expected);
  assert.equal(core.parseRecoveryKey(RECOVERY_TEXT.slice(0, -1)), null);
  assert.equal(core.parseRecoveryKey(`${RECOVERY_TEXT}U`), null);
});

test("recovery key → items key → opens a sealed item (shared vectors)", async () => {
  const recovery = core.parseRecoveryKey(RECOVERY_TEXT);
  const key = await core.itemsKeyFromRecovery(recovery, ENVELOPE, { extractable: true });
  const raw = new Uint8Array(await crypto.subtle.exportKey("raw", key));
  assert.equal(core.bytesToBase64URL(raw), ITEMS_KEY);
  assert.equal(await core.openItem(core.base64URLToBytes(BLOB), key, "meetmouse", ITEM_ID), '{"hello":"sync"}');
  // The AAD binds each blob to its item and app.
  await assert.rejects(core.openItem(core.base64URLToBytes(BLOB), key, "meetmouse", "AAAAAAAAAAAAAAAAAAAAAA"));
  await assert.rejects(core.openItem(core.base64URLToBytes(BLOB), key, "rhino", ITEM_ID));
  // The browser's copy can't be read back out.
  const locked = await core.itemsKeyFromRecovery(recovery, ENVELOPE);
  assert.equal(locked.extractable, false);
  await assert.rejects(crypto.subtle.exportKey("raw", locked));
});

test("a wrong recovery key is refused as such", async () => {
  const wrong = core.parseRecoveryKey(RECOVERY_TEXT);
  wrong[0] ^= 1;
  await assert.rejects(core.itemsKeyFromRecovery(wrong, ENVELOPE), core.WrongRecoveryKey);
});

test("pairing link carries only a pairing id and a one-time secret (shared vector)", async () => {
  const id = "AAAAAAAAAAAAAAAAAAAAAA";
  const pair = core.pairingFromHash(`#pair=${id}.${PAIR_SECRET}`);
  assert.equal(pair.id, id);
  assert.equal(core.bytesToBase64URL(pair.secret), PAIR_SECRET);
  const key = await core.itemsKeyFromPairing(PAIR_WRAPPED, pair.secret, { extractable: true });
  assert.equal(core.bytesToBase64URL(new Uint8Array(await crypto.subtle.exportKey("raw", key))), ITEMS_KEY);
  assert.equal(await core.openItem(core.base64URLToBytes(BLOB), key, "meetmouse", ITEM_ID), '{"hello":"sync"}');
  // The browser's copy is non-extractable; the wrong secret opens nothing.
  assert.equal((await core.itemsKeyFromPairing(PAIR_WRAPPED, pair.secret)).extractable, false);
  const wrong = pair.secret.slice();
  wrong[0] ^= 1;
  await assert.rejects(core.itemsKeyFromPairing(PAIR_WRAPPED, wrong));
  // The old format (the items key itself in the fragment) is not accepted.
  assert.equal(core.pairingFromHash(`#pair=${ITEMS_KEY}`), null);
  assert.equal(core.pairingFromHash("#pair=short"), null);
  assert.equal(core.pairingFromHash(`#m/${ITEM_ID}`), null);
});

test("envelope fingerprint matches SyncCrypto.envelopeFingerprint", async () => {
  const { createHash } = await import("node:crypto");
  const expected = createHash("sha256")
    .update(`1|${ENVELOPE.salt}|${ENVELOPE.nonce}|${ENVELOPE.ciphertext}`).digest("hex");
  assert.equal(await core.envelopeFingerprint(ENVELOPE), expected);
});

test("team item and team notes open like the Mac and the /t/ page (shared vectors)", async () => {
  const { accessToken, noteID, notePayload, seal } = await import("./team-client.mjs");
  // tests/sync/main.swift: the same payload, sorted keys, item id from "team:<id>".
  const json = '{"apiBaseURL":"https:\\/\\/meetmouse.com\\/api\\/teams","kind":"team","memberID":"member-pat","memberName":"Pat","pageBaseURL":"https:\\/\\/meetmouse.com\\/t","schemaVersion":1,"secret":"KioqKioqKioqKioqKioqKioqKioqKioqKioqKioqKio","teamID":"EXAMPLEteamSpace000001","teamName":"Example Co"}';
  const synced = core.syncedFromPayload("t1tOfWgEBF4roNFJXtblog", json);
  assert.equal(synced.kind, "team");
  assert.equal(synced.team.name, "Example Co");
  const secret = Buffer.alloc(32, 42);
  assert.equal(core.teamInviteLink(synced.team),
    `https://meetmouse.com/t/EXAMPLEteamSpace000001#${secret.toString("base64url")}`);
  // A page base that isn't ours never makes it into an invite link.
  const odd = core.syncedFromPayload("x", json.replace("meetmouse.com\\/t", "evil.example\\/t"));
  assert.equal(odd.team.pageBaseURL, "https://meetmouse.com/t");
  assert.throws(() => core.syncedFromPayload("x", json.replace("KioqKioqKioqKioqKioqKioqKioqKioqKioqKioqKio", "short")));
  assert.equal(core.syncedFromPayload("m", JSON.stringify({ kind: "meeting", markdown: "# x", fileName: "a.md" })).kind, "meeting");

  // Keys match tests/team (test/teams.test.mjs vectors use secret 0x07…).
  const keys = await core.teamKeys(Buffer.alloc(32, 7).toString("base64url"));
  assert.equal(keys.token, "-yp-K4zAAXg4RfCUqqpRMp9ER9x3QCfdNjam1w7Fk3U");
  assert.equal(keys.token, accessToken(Buffer.alloc(32, 7)));
  const teamID = "EXAMPLEteamSpace000001";
  const id = noteID(secret, "member-pat", "session_2026-12-01_10-00.md");
  const sealed = seal(secret, teamID, id, notePayload("Pat", "Launch planning", "2026-12-01T10:00:00Z"));
  const teamKeys = await core.teamKeys(secret.toString("base64url"));
  const note = core.teamNoteFromPayload(id, await core.openTeamSealed(teamKeys.notesKey, teamID, id, sealed.nonce, sealed.ciphertext));
  assert.equal(note.title, "Launch planning");
  assert.equal(note.author, "Pat");
  assert.equal(note.durationMin, 30);
  assert.deepEqual(note.sections, [{ heading: "Decisions", bullets: ["Launch planning: ship on Friday"] }]);
  assert.match(core.teamNoteMarkdown(note), /- \[ \] Send the deck/);
  // Sealed for another note id (AAD), it doesn't open.
  await assert.rejects(core.openTeamSealed(teamKeys.notesKey, teamID, "other", sealed.nonce, sealed.ciphertext));
});

test("meeting payload → list fields and sections", () => {
  const markdown = [
    "# MeetMouse Session — 2026-01-02_10-00",
    "**Title:** Demo planning",
    "**Duration:** 32:10",
    "",
    "## Planned Questions",
    "- [x] What ships first?",
    "## Transcript",
    "- [00:01] You: Hello there.",
    "- [00:05] Alex: Hi, ready when you are.",
    "",
    "## Review",
    "",
    "**Summary**",
    "We picked the launch order.",
    "",
    "### Launch",
    "- **Web app** first",
  ].join("\n");
  const meeting = core.meetingFromPayload(ITEM_ID, JSON.stringify({
    schemaVersion: 1, kind: "meeting", fileName: "2026-01-02T10-00_demo.md", markdown,
    startedAt: "2026-01-02T10:00:00Z",
  }));
  assert.equal(meeting.title, "Demo planning");
  assert.equal(Math.round(meeting.durationMin), 32);
  assert.equal(meeting.startedAt.toISOString(), "2026-01-02T10:00:00.000Z");
  assert.deepEqual(meeting.sections.map(section => section.name), ["Planned Questions", "Transcript", "Review"]);
  const transcript = core.parseTranscript(meeting.sections[1].body);
  assert.deepEqual(transcript[1], { time: "00:05", speaker: "Alex", text: "Hi, ready when you are." });
  const blocks = core.markdownBlocks(meeting.sections[2].body);
  assert.deepEqual(blocks.map(block => block.type), ["heading", "paragraph", "heading", "list"]);
  assert.equal(blocks[3].items[0].text, "Web app first");
  assert.equal(core.markdownBlocks(meeting.sections[0].body)[0].items[0].checked, true);
  assert.equal(core.matches(meeting, "launch ORDER"), true);
  assert.equal(core.matches(meeting, "launch nowhere"), false);
  assert.equal(core.formatDuration(95), "1 h 35 min");
  assert.throws(() => core.meetingFromPayload(ITEM_ID, JSON.stringify({ kind: "dictation", markdown: "" })));
});

function fixture(t) {
  const { db, env } = makeEnv();
  Object.assign(env, { EMAIL_PROVIDER: "test", PUBLIC_BASE_URL: "https://meetmouse.com" });
  t.after(() => db.close());
  const req = (path, { method = "GET", body, headers = {}, host = "https://meetmouse.com" } = {}) =>
    worker.fetch(new Request(`${host}${path}`, {
      method,
      headers: { ...(body ? { "Content-Type": "application/json" } : {}), ...headers },
      body: body ? JSON.stringify(body) : undefined,
      redirect: "manual",
    }), env);
  const signIn = async email => {
    await req("/api/auth/start", { method: "POST", body: { email, app: "meetmouse" } });
    const code = env.SENT_EMAILS.at(-1).subject.match(/^(\d{6})/)[1];
    const { session } = await (await req("/api/auth/verify", { method: "POST", body: { email, code } })).json();
    const { id } = db.prepare("SELECT id FROM accounts WHERE email = ?").get(email);
    return { session, id, auth: { Authorization: `Bearer ${session}` } };
  };
  const subscribe = (id, status = "active") => db.prepare(
    `INSERT INTO subscriptions (account_id, stripe_subscription_id, status, current_period_end, updated_at)
     VALUES (?, ?, ?, ?, ?)`).run(id, `sub_${id.slice(0, 8)}`, status, now() + 20 * DAY, now());
  return { db, env, req, signIn, subscribe };
}

test("the app lives on its own origin with a strict CSP; meetmouse.com/app redirects there", async t => {
  const { req } = fixture(t);
  const page = await req("/", { host: APP_ORIGIN });
  assert.equal(page.status, 200);
  const csp = page.headers.get("content-security-policy");
  assert.match(csp, /script-src 'self'/);
  assert.match(csp, /connect-src 'self'/);
  assert.doesNotMatch(csp, /unsafe/);
  assert.match(await page.text(), /"\/assets\/app-v1\.js"/);
  for (const [path, type] of [["/assets/app-v1.js", "text/javascript"], ["/assets/core-v1.js", "text/javascript"],
    ["/assets/app-v1.css", "text/css"]]) {
    const asset = await req(path, { host: APP_ORIGIN });
    assert.equal(asset.status, 200, path);
    assert.match(asset.headers.get("content-type"), new RegExp(type));
  }
  // Nothing else runs on the app's origin: no share pages, no viewer script.
  for (const path of ["/p/AAAAAAAAAAAAAAAAAAAAAA", "/t/AAAAAAAAAAAAAAAAAAAAAA", "/p/assets/viewer-v4.js", "/get", "/app"]) {
    assert.equal((await req(path, { host: APP_ORIGIN })).status, 404, path);
  }
  // The account and sync API answer there.
  assert.equal((await req("/api/me", { host: APP_ORIGIN })).status, 401);
  // The old address redirects (the browser keeps the #fragment).
  for (const path of ["/app", "/app/", "/app/assets/app-v1.js"]) {
    const moved = await req(path);
    assert.equal(moved.status, 301, path);
    assert.equal(moved.headers.get("location"), `${APP_ORIGIN}/`);
  }
  for (const path of ["/app", "/app/"]) {
    const rhino = await req(path, { host: "https://rhinovoice.app" });
    assert.equal(rhino.status, 301, `rhinovoice.app${path}`);
    assert.equal(rhino.headers.get("location"), `${APP_ORIGIN}/`);
  }
  // And the app page is not served on meetmouse.com.
  assert.notEqual((await req("/assets/app-v1.js")).status, 200);
});

test("web sign-in by code sets an HttpOnly cookie, only from our own origin", async t => {
  const { env, req } = fixture(t);
  await req("/api/auth/start", { method: "POST", body: { email: "pat@example.com", app: "web" }, host: APP_ORIGIN });
  const mail = env.SENT_EMAILS.at(-1);
  assert.match(mail.text, /Type it on the page, or open this link in the browser/);
  const code = mail.subject.match(/^(\d{6})/)[1];
  const body = { email: "pat@example.com", code, cookie: true, device: { app: "web", name: "Web browser" } };

  const forged = await req("/api/auth/verify", { method: "POST", body, headers: { Origin: "https://evil.example" }, host: APP_ORIGIN });
  assert.equal(forged.status, 403);
  // Not on meetmouse.com either: the cookie belongs to the app's origin only.
  const shareOrigin = await req("/api/auth/verify", { method: "POST", body, headers: { Origin: "https://meetmouse.com" } });
  assert.equal(shareOrigin.status, 403);

  const reply = await req("/api/auth/verify", { method: "POST", body, headers: { Origin: APP_ORIGIN }, host: APP_ORIGIN });
  assert.equal(reply.status, 200);
  const json = await reply.json();
  assert.equal(json.session, undefined, "no token in the body for the browser");
  const cookie = reply.headers.get("set-cookie");
  assert.match(cookie, /^mm_session=[A-Za-z0-9_-]{43}; Path=\/; HttpOnly; Secure; SameSite=Lax/);
  assert.doesNotMatch(cookie, /Domain=/i);
  const me = await req("/api/me", { headers: { Cookie: cookie.split(";")[0] }, host: APP_ORIGIN });
  assert.equal((await me.json()).email, "pat@example.com");
});

test("one-time pairing: same account, once, within 10 minutes", async t => {
  const { db, req, signIn, subscribe } = fixture(t);
  const pat = await signIn("pat@example.com");
  const sam = await signIn("sam@example.com");
  const create = (who, wrapped = PAIR_WRAPPED) =>
    req("/api/sync/pairings", { method: "POST", body: { wrapped }, headers: who.auth });
  // Needs Sync.
  assert.equal((await create(pat)).status, 402);
  subscribe(pat.id);
  subscribe(sam.id);
  assert.equal((await create(pat, "too-short")).status, 400);
  assert.equal((await create(pat, ITEMS_KEY)).status, 400, "a bare items key is not a sealed pairing");
  const made = await create(pat);
  assert.equal(made.status, 201);
  const { id, expires_at: expiresAt } = await made.json();
  assert.match(id, /^[A-Za-z0-9_-]{22}$/);
  assert.ok(Math.abs(expiresAt - (now() + 600)) <= 2);
  // Another account can't take it (and doesn't use it up).
  assert.equal((await req(`/api/sync/pairings/${id}`, { headers: sam.auth })).status, 410);
  assert.equal((await req(`/api/sync/pairings/${id}`)).status, 401);
  const taken = await req(`/api/sync/pairings/${id}`, { headers: pat.auth });
  assert.equal(taken.status, 200);
  assert.deepEqual(await taken.json(), { wrapped: PAIR_WRAPPED });
  // Single use.
  assert.equal((await req(`/api/sync/pairings/${id}`, { headers: pat.auth })).status, 410);
  assert.equal(db.prepare("SELECT count(*) AS n FROM sync_pairings").get().n, 0);
  // Expired: refused and gone.
  const late = await (await create(pat)).json();
  db.prepare("UPDATE sync_pairings SET expires_at = ? WHERE id = ?").run(now() - 1, late.id);
  assert.equal((await req(`/api/sync/pairings/${late.id}`, { headers: pat.auth })).status, 410);
  // At most 10 open at once per account.
  for (let index = 0; index < 10; index += 1) assert.equal((await create(pat)).status, 201);
  assert.equal((await create(pat)).status, 429);
  assert.equal((await create(sam)).status, 201);
});

test("/api/me offers a trial only to accounts that never had a subscription", async t => {
  const { req, signIn, subscribe, db } = fixture(t);
  const pat = await signIn("pat@example.com");
  assert.equal((await (await req("/api/me", { headers: pat.auth })).json()).trial_available, true);
  subscribe(pat.id, "canceled");
  db.prepare("UPDATE subscriptions SET current_period_end = ? WHERE account_id = ?").run(now() - 90 * DAY, pat.id);
  const me = await (await req("/api/me", { headers: pat.auth })).json();
  assert.equal(me.trial_available, false);
  assert.equal(me.sync.read, false);
});

test("/api/me says how long a lapsed account can still read", async t => {
  const { db, env, req } = fixture(t);
  await req("/api/auth/start", { method: "POST", body: { email: "lee@example.com", app: "meetmouse" } });
  const code = env.SENT_EMAILS.at(-1).subject.match(/^(\d{6})/)[1];
  const { session } = await (await req("/api/auth/verify", { method: "POST", body: { email: "lee@example.com", code } })).json();
  const { id } = db.prepare("SELECT id FROM accounts WHERE email = ?").get("lee@example.com");
  const ended = now() - 10 * DAY;
  db.prepare(`INSERT INTO subscriptions (account_id, status, current_period_end, updated_at) VALUES (?, 'canceled', ?, ?)`)
    .run(id, ended, ended);
  const me = await (await req("/api/me", { headers: { Authorization: `Bearer ${session}` } })).json();
  assert.equal(me.entitled, false);
  assert.equal(me.sync.read, true);
  assert.equal(me.sync.write, false);
  assert.equal(me.sync.read_until, ended + 3 * DAY + 30 * DAY);
});

test("Rhino dictation payloads: text only, wrong kinds refused", () => {
  // The JSON RhinoDictationPayload.encoded() writes (sorted keys, ISO dates).
  const json = '{"app":"Notes","durationSec":4.2,"id":"A1","kind":"dictation","model":"parakeet","schemaVersion":1,'
    + '"startedAt":"2026-12-01T10:00:00Z","text":"Send the draft\\nto Alex on Friday","wordCount":7}';
  const dictation = core.dictationFromPayload("item", json);
  assert.equal(dictation.text, "Send the draft\nto Alex on Friday");
  assert.equal(dictation.app, "Notes");
  assert.equal(dictation.wordCount, 7);
  assert.equal(dictation.startedAt.toISOString(), "2026-12-01T10:00:00.000Z");
  assert.equal(core.dictationMatches(dictation, "friday NOTES"), true);
  assert.equal(core.dictationMatches(dictation, "friday monday"), false);
  assert.equal(core.dictationFromPayload("x", '{"kind":"dictation","text":"hi","startedAt":"nope"}').startedAt, null);
  assert.throws(() => core.dictationFromPayload("x", '{"kind":"meeting","text":"hi"}'));
  assert.throws(() => core.dictationFromPayload("x", '{"kind":"dictation","text":"  "}'));
});
