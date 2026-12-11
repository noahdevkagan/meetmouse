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

test("pairing link carries the items key in the fragment", async () => {
  const raw = core.pairingKeyFromHash(`#pair=${ITEMS_KEY}`);
  assert.equal(core.bytesToBase64URL(raw), ITEMS_KEY);
  const key = await core.importItemsKey(raw);
  assert.equal(await core.openItem(core.base64URLToBytes(BLOB), key, "meetmouse", ITEM_ID), '{"hello":"sync"}');
  assert.equal(core.pairingKeyFromHash("#pair=short"), null);
  assert.equal(core.pairingKeyFromHash(`#m/${ITEM_ID}`), null);
});

test("envelope fingerprint matches SyncCrypto.envelopeFingerprint", async () => {
  const { createHash } = await import("node:crypto");
  const expected = createHash("sha256")
    .update(`1|${ENVELOPE.salt}|${ENVELOPE.nonce}|${ENVELOPE.ciphertext}`).digest("hex");
  assert.equal(await core.envelopeFingerprint(ENVELOPE), expected);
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
  const req = (path, { method = "GET", body, headers = {} } = {}) =>
    worker.fetch(new Request(`https://meetmouse.com${path}`, {
      method,
      headers: { ...(body ? { "Content-Type": "application/json" } : {}), ...headers },
      body: body ? JSON.stringify(body) : undefined,
    }), env);
  return { db, env, req };
}

test("the page and its assets are served with a strict CSP", async t => {
  const { req } = fixture(t);
  for (const path of ["/app", "/app/"]) {
    const page = await req(path);
    assert.equal(page.status, 200);
    const csp = page.headers.get("content-security-policy");
    assert.match(csp, /script-src 'self'/);
    assert.match(csp, /connect-src 'self'/);
    assert.doesNotMatch(csp, /unsafe/);
    assert.match(await page.text(), /\/app\/assets\/app-v1\.js/);
  }
  for (const [path, type] of [["/app/assets/app-v1.js", "text/javascript"], ["/app/assets/core-v1.js", "text/javascript"],
    ["/app/assets/app-v1.css", "text/css"]]) {
    const asset = await req(path);
    assert.equal(asset.status, 200, path);
    assert.match(asset.headers.get("content-type"), new RegExp(type));
  }
  assert.equal((await req("/app/other")).status, 404);
});

test("web sign-in by code sets an HttpOnly cookie, only from our own origin", async t => {
  const { env, req } = fixture(t);
  await req("/api/auth/start", { method: "POST", body: { email: "pat@example.com", app: "web" } });
  const mail = env.SENT_EMAILS.at(-1);
  assert.match(mail.text, /Type it on the page, or open this link in the browser/);
  const code = mail.subject.match(/^(\d{6})/)[1];
  const body = { email: "pat@example.com", code, cookie: true, device: { app: "web", name: "Web browser" } };

  const forged = await req("/api/auth/verify", { method: "POST", body, headers: { Origin: "https://evil.example" } });
  assert.equal(forged.status, 403);

  const reply = await req("/api/auth/verify", { method: "POST", body, headers: { Origin: "https://meetmouse.com" } });
  assert.equal(reply.status, 200);
  const json = await reply.json();
  assert.equal(json.session, undefined, "no token in the body for the browser");
  const cookie = reply.headers.get("set-cookie");
  assert.match(cookie, /^mm_session=[A-Za-z0-9_-]{43}; Path=\/; HttpOnly; Secure; SameSite=Lax/);
  const me = await req("/api/me", { headers: { Cookie: cookie.split(";")[0] } });
  assert.equal((await me.json()).email, "pat@example.com");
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
