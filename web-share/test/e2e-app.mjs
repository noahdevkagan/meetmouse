// Browser check of the Sync web app (/app) in a real Chromium: sign in by
// email code → unlock with the recovery key → meeting list → search → open a
// meeting; then a fresh tab opened from a Mac pairing link (#pair=…).
// The Worker runs behind a local node server (same code as wrangler dev,
// in-memory D1/R2) seeded with made-up meetings sealed under the shared test
// vectors. Not part of `npm test` (needs Playwright):
//   NODE_PATH=~/sloth-main/node_modules node test/e2e-app.mjs
// Screenshots (1440 and 390 wide) go to web-share/screenshots/ (gitignored).
import assert from "node:assert/strict";
import { createCipheriv, createHmac } from "node:crypto";
import { mkdirSync } from "node:fs";
import { createServer } from "node:http";
import { createRequire } from "node:module";
import { loadWorker, makeEnv } from "./harness.mjs";

const require = createRequire(import.meta.url);
const { chromium } = require("playwright");
const shots = new URL("../screenshots/", import.meta.url).pathname;
mkdirSync(shots, { recursive: true });

// Shared vectors (test/sync.test.mjs, tests/sync/main.swift).
const ACCOUNT_KEY = Buffer.from([...Array(32).keys()]);
const ENVELOPE = {
  v: 1, salt: "EBESExQVFhcYGRobHB0eHw", nonce: "oKGio6Slpqeoqaqr",
  ciphertext: "vSQzcLh_zB7RYP9gDZGp6sIu1VSvGQ_oCw_BlxtFMUsDT8GuYMhN2EJv8rTq1mw6",
};
const RECOVERY_TEXT = "CHJP-CSV8-D5N6-PV3D-DSQQ-0WBJ-EDT7-AXKQ";
const ITEMS_KEY = createHmac("sha256", ACCOUNT_KEY).update("meetmouse-sync-items-v1").digest();
const itemID = file => createHmac("sha256", ACCOUNT_KEY).update(`meetmouse-sync-id-v1:meetmouse:${file}`)
  .digest().subarray(0, 16).toString("base64url");
function seal(id, text) {
  const nonce = Buffer.alloc(12, id.length);
  const cipher = createCipheriv("aes-256-gcm", ITEMS_KEY, nonce);
  cipher.setAAD(Buffer.from(`meetmouse-sync-v1:meetmouse:${id}`));
  return Buffer.concat([Buffer.from([1]), nonce, cipher.update(text), cipher.final(), cipher.getAuthTag()]);
}

// Made-up meetings (public repo: no real content or people).
const MEETINGS = [
  ["2026-11-03T09-30_weekly-sync.md", "Weekly product sync", "2026-11-03T09:30:00Z", "41:20", "Pricing page copy", "Alex"],
  ["2026-11-05T14-00_onboarding.md", "Onboarding review with Sam", "2026-11-05T14:00:00Z", "27:05", "Welcome email timing", "Sam"],
  ["2026-11-10T16-15_design-crit.md", "Design critique: settings", "2026-11-10T16:15:00Z", "1:02:40", "Sync tab layout", "Jordan"],
];
function markdown([, title, started, duration, topic, other]) {
  return [
    `# MeetMouse Session — ${started.slice(0, 10)}`,
    `**Title:** ${title}`, `**Duration:** ${duration}`, "**Utterances:** 4", "",
    "## Pre-Call Context", `Agenda: ${topic.toLowerCase()}, open questions.`, "",
    "## Planned Questions", `- [x] What's the plan for ${topic.toLowerCase()}?`, "- [ ] Who owns the follow-up?", "",
    "## Transcript",
    `- [00:04] You: Thanks for making time. Let's start with ${topic.toLowerCase()}.`,
    `- [00:11] ${other}: Sounds good. I have a draft ready to share.`,
    "- [01:30] You: Great, can you walk me through the main change?",
    `- [02:02] ${other}: Sure. The short version is we cut it to one screen.`, "",
    "## Nudges", "- 00:40 Ask an open question", "",
    "## Review", "", "**Summary**",
    `${other} shared a draft for ${topic.toLowerCase()}; we agreed to cut it to one screen.`, "",
    `### ${topic}`, "- Draft is ready for review", `- **One screen** instead of three`, "",
    "**Key Takeaways**", "- Smaller scope ships sooner", "",
    "**Suggested Next Steps**", `- ${other} sends the revised draft by Friday`,
  ].join("\n");
}

const worker = await loadWorker();
const { db, env } = makeEnv();
Object.assign(env, { EMAIL_PROVIDER: "test" });
const server = createServer(async (incoming, outgoing) => {
  const chunks = [];
  for await (const chunk of incoming) chunks.push(chunk);
  const response = await worker.fetch(new Request(`http://${incoming.headers.host}${incoming.url}`, {
    method: incoming.method, headers: incoming.headers,
    body: chunks.length ? Buffer.concat(chunks) : undefined, redirect: "manual",
  }), env);
  outgoing.writeHead(response.status, Object.fromEntries(response.headers));
  outgoing.end(Buffer.from(await response.arrayBuffer()));
});
// "localhost" so Chromium keeps the Secure session cookie over plain http.
await new Promise(resolve => server.listen(0, "localhost", resolve));
const origin = `http://localhost:${server.address().port}`;
const api = (path, { method = "GET", body, token, raw } = {}) => fetch(`${origin}${path}`, {
  method,
  headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(body ? { "Content-Type": "application/json" } : {}) },
  body: raw ?? (body ? JSON.stringify(body) : undefined),
});
const lastCode = () => env.SENT_EMAILS.at(-1).subject.match(/^(\d{6})/)[1];

// Seed like a Mac would: sign in, subscribe, upload the envelope and items.
const EMAIL = "pat@example.com";
await api("/api/auth/start", { method: "POST", body: { email: EMAIL, app: "meetmouse" } });
const { session: mac } = await (await api("/api/auth/verify", { method: "POST", body: { email: EMAIL, code: lastCode() } })).json();
const { id: accountID } = db.prepare("SELECT id FROM accounts WHERE email = ?").get(EMAIL);
db.prepare(`INSERT INTO subscriptions (account_id, status, current_period_end, updated_at) VALUES (?, 'active', ?, ?)`)
  .run(accountID, Math.floor(Date.now() / 1000) + 20 * 86400, Math.floor(Date.now() / 1000));
assert.equal((await api("/api/sync/key", { method: "PUT", token: mac, body: { envelope: ENVELOPE } })).status, 201);
for (const meeting of MEETINGS) {
  const id = itemID(meeting[0]);
  const payload = JSON.stringify({ schemaVersion: 1, kind: "meeting", fileName: meeting[0], markdown: markdown(meeting), startedAt: meeting[2] });
  const put = await api(`/api/sync/items/meetmouse/${id}`, { method: "PUT", token: mac, raw: seal(id, payload) });
  assert.ok(put.status === 201, `seed ${meeting[0]}: ${put.status}`);
}

const browser = await chromium.launch();
const errors = [];
const watch = page => page.on("console", message => { if (message.type() === "error") errors.push(message.text()); });
try {
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const page = await context.newPage();
  watch(page);
  await page.goto(`${origin}/app`);
  await page.fill("#emailInput", EMAIL);
  await page.click("#emailForm button[type=submit]");
  await page.waitForSelector("#codeForm:not([hidden])");
  await page.fill("#codeInput", lastCode());
  await page.click("#codeForm button[type=submit]");
  await page.waitForSelector("#unlock:not([hidden])");
  const cookies = await context.cookies();
  assert.ok(cookies.some(cookie => cookie.name === "mm_session" && cookie.httpOnly), "HttpOnly session cookie");

  await page.fill("#recoveryInput", RECOVERY_TEXT.replace("CHJP", "CHJX"));
  await page.click("#recoveryForm button[type=submit]");
  await page.waitForFunction(() => document.querySelector("#unlockStatus").textContent.length > 0);
  assert.match(await page.textContent("#unlockStatus"), /recovery key/i);
  await page.fill("#recoveryInput", RECOVERY_TEXT.toLowerCase());
  await page.click("#recoveryForm button[type=submit]");
  await page.waitForSelector("#meetings li:nth-child(3)");
  const titles = await page.$$eval("#meetings .meeting-title", nodes => nodes.map(node => node.textContent));
  assert.deepEqual(titles, ["Design critique: settings", "Onboarding review with Sam", "Weekly product sync"]);
  assert.match(await page.textContent("#meetings li:first-child .meeting-meta"), /1 h 3 min/);
  await page.screenshot({ path: `${shots}list-1440.png`, fullPage: true });

  await page.fill("#searchInput", "welcome timing");
  await page.waitForFunction(() => document.querySelectorAll("#meetings li").length === 1);
  await page.fill("#searchInput", "");
  await page.waitForFunction(() => document.querySelectorAll("#meetings li").length === 3);

  await page.click("#meetings li:nth-child(2) a");
  await page.waitForSelector("#meeting:not([hidden])");
  assert.equal(await page.textContent("#meetingTitle"), "Onboarding review with Sam");
  const sections = await page.$$eval("#meetingSections h2", nodes => nodes.map(node => node.textContent));
  assert.deepEqual(sections.slice(0, 2), ["Notes", "Transcript"]);
  assert.match(await page.textContent("#meetingSections"), /Sam sends the revised draft by Friday/);
  await page.screenshot({ path: `${shots}meeting-1440.png`, fullPage: true });
  const download = page.waitForEvent("download");
  await page.click("#downloadButton");
  assert.equal((await download).suggestedFilename(), MEETINGS[1][0]);

  // Reload: the key survives in IndexedDB, no recovery key needed.
  await page.reload();
  await page.waitForSelector("#meeting:not([hidden])");
  // Lock drops the key.
  await page.click("#backLink");
  await page.waitForSelector("#list:not([hidden])");
  await page.click("#lockButton");
  await page.waitForSelector("#unlock:not([hidden])");
  await context.close();

  // Phone: a fresh browser, signed in, opened from the Mac's QR (#pair=…).
  const phone = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true, deviceScaleFactor: 2 });
  const mobile = await phone.newPage();
  watch(mobile);
  await mobile.goto(`${origin}/app`);
  await mobile.fill("#emailInput", EMAIL);
  await mobile.click("#emailForm button[type=submit]");
  await mobile.waitForSelector("#codeForm:not([hidden])");
  await mobile.fill("#codeInput", lastCode());
  await mobile.click("#codeForm button[type=submit]");
  await mobile.waitForSelector("#unlock:not([hidden])");
  await mobile.screenshot({ path: `${shots}unlock-390.png`, fullPage: true });
  await mobile.goto(`${origin}/app#pair=${ITEMS_KEY.toString("base64url")}`);
  await mobile.waitForSelector("#meetings li:nth-child(3)");
  assert.equal(new URL(mobile.url()).hash, "", "the key leaves the address bar");
  const overflow = await mobile.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  assert.ok(overflow <= 0, `no sideways scroll at 390 (${overflow}px)`);
  await mobile.screenshot({ path: `${shots}list-390.png`, fullPage: true });
  await mobile.click("#meetings li:first-child a");
  await mobile.waitForSelector("#meeting:not([hidden])");
  assert.ok(await mobile.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth));
  await mobile.screenshot({ path: `${shots}meeting-390.png`, fullPage: true });
  await phone.close();
} finally {
  await browser.close();
  server.close();
  db.close();
}
const real = errors.filter(text => !/Failed to load resource: the server responded with a status of (401|404)/.test(text));
assert.deepEqual(real, [], "console errors");
console.log(`Web app e2e passed. Screenshots in ${shots}`);
