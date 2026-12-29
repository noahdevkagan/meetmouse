// Browser check of the Sync web app (app.meetmouse.com; here localhost) in a
// real Chromium: sign in by email code → unlock with the recovery key →
// meeting list → search → open a meeting; a row opened mid-load; Lock
// mid-load; the Team tab (a team space synced as a sealed "team" item,
// its notes opened with the team key); then a fresh tab opened from a Mac's one-time pairing link
// (#pair=<id>.<secret>), the same link again, and a second pairing in an
// already-unlocked tab; and the paywall with and without a trial.
// The Worker runs behind a local node server (same code as wrangler dev,
// in-memory D1/R2) seeded with made-up meetings sealed under the shared test
// vectors. Not part of `npm test` (needs Playwright):
//   NODE_PATH=~/sloth-main/node_modules node test/e2e-app.mjs
// Screenshots (1440 and 390 wide) go to web-share/screenshots/ (gitignored).
import assert from "node:assert/strict";
import { createCipheriv, createHmac, hkdfSync, randomBytes } from "node:crypto";
import { mkdirSync } from "node:fs";
import { createServer } from "node:http";
import { createRequire } from "node:module";
import { loadWorker, makeEnv } from "./harness.mjs";
import { accessToken, createBody, noteID, seal as teamSeal } from "./team-client.mjs";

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
const itemID = (file, app = "meetmouse") => createHmac("sha256", ACCOUNT_KEY).update(`meetmouse-sync-id-v1:${app}:${file}`)
  .digest().subarray(0, 16).toString("base64url");
function seal(id, text, app = "meetmouse") {
  const nonce = Buffer.alloc(12, id.length);
  const cipher = createCipheriv("aes-256-gcm", ITEMS_KEY, nonce);
  cipher.setAAD(Buffer.from(`meetmouse-sync-v1:${app}:${id}`));
  return Buffer.concat([Buffer.from([1]), nonce, cipher.update(text), cipher.final(), cipher.getAuthTag()]);
}

/// Like SyncCrypto.sealPairing: what a Mac parks at POST /api/sync/pairings.
function sealPairing(itemsKey, secret) {
  const key = Buffer.from(hkdfSync("sha256", secret, Buffer.alloc(0), "meetmouse-sync-pairing-v1", 32));
  const nonce = randomBytes(12);
  const cipher = createCipheriv("aes-256-gcm", key, nonce);
  cipher.setAAD(Buffer.from("meetmouse-sync-pairing-v1"));
  return Buffer.concat([nonce, cipher.update(itemsKey), cipher.final(), cipher.getAuthTag()]).toString("base64url");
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

// A Granola import: its notes are "## Imported Notes", with no Review.
const IMPORTED = ["2026-11-12T11-00_granola-import.md", [
  "# MeetMouse Session — 2026-11-12", "**Title:** Imported: roadmap chat", "**Duration:** 18:00", "",
  "## Imported Notes", "### Roadmap", "- Ship the web app before the holidays", "",
  "## Action Items", "- [ ] Jordan drafts the launch post", "",
  "## Transcript", "- [00:02] Jordan: Shall we start with the roadmap?",
].join("\n"), "2026-11-12T11:00:00Z"];

const worker = await loadWorker();
const { db, env } = makeEnv();
Object.assign(env, { EMAIL_PROVIDER: "test" });
let slowItems = 0;   // ms added to each sealed-item download
let changeFetches = 0;
const server = createServer(async (incoming, outgoing) => {
  const chunks = [];
  for await (const chunk of incoming) chunks.push(chunk);
  if (incoming.url.startsWith("/api/sync/changes") && !incoming.headers.authorization) changeFetches += 1;
  if (slowItems && incoming.url.startsWith("/api/sync/items/") && incoming.method === "GET") {
    await new Promise(resolve => setTimeout(resolve, slowItems));
  }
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
{
  const id = itemID(IMPORTED[0]);
  const payload = JSON.stringify({ schemaVersion: 1, kind: "meeting", fileName: IMPORTED[0], markdown: IMPORTED[1], startedAt: IMPORTED[2] });
  assert.equal((await api(`/api/sync/items/meetmouse/${id}`, { method: "PUT", token: mac, raw: seal(id, payload) })).status, 201);
}
// Rhino dictations on the same account, sealed with the same key.
const DICTATIONS = [
  ["11111111-0000-0000-0000-000000000001", "Send the draft to Alex on Friday.", "2026-11-20T09:00:00Z", "Mail"],
  ["11111111-0000-0000-0000-000000000002", "Remember to water the plants.", "2026-11-21T09:00:00Z", "Notes"],
  ["11111111-0000-0000-0000-000000000003", `Long note. ${"This sentence repeats to fill the row. ".repeat(20)}`, "2026-11-22T09:00:00Z", null],
];
async function seedDictations(token) {
  for (const [uuid, text, startedAt, app] of DICTATIONS) {
    const id = itemID(uuid, "rhino");
    const payload = JSON.stringify({ schemaVersion: 1, kind: "dictation", id: uuid, text, startedAt, durationSec: 5,
      ...(app ? { app } : {}), wordCount: 1, model: "parakeet" });
    assert.equal((await api(`/api/sync/items/rhino/${id}`, { method: "PUT", token, raw: seal(id, payload, "rhino") })).status, 201);
  }
}
await seedDictations(mac);
// A team space made from this Sync account, with notes teammates shared
// (made-up), and the membership synced as a "team" item like the Mac does.
const TEAM_ID = "EXAMPLEteamSpace000001";
const TEAM_SECRET = Buffer.alloc(32, 42);
assert.equal((await api("/api/sync/teams", { method: "POST", token: mac, body: createBody(TEAM_SECRET, TEAM_ID, "Example Co") })).status, 201);
const TEAM_NOTES = [
  ["Alex", "Launch planning", "2026-11-18T15:00:00Z", 45, "Pick the launch week and owners.",
    [["Timeline", ["Launch the week of Dec 7", "Freeze copy on Dec 1"]], ["Owners", ["Alex runs the checklist", "Jordan writes the post"]]],
    [["Draft the launch post", false], ["Book the demo slot", true]]],
  ["Sam", "Customer call: onboarding", "2026-11-20T17:30:00Z", 30, "A customer found the setup steps too long.",
    [["Feedback", ["Wants fewer steps before the first meeting", "Liked the weekly digest"]]],
    [["Cut setup to two screens", false]]],
  ["Jordan", "Design review: team tab", "2026-11-24T10:00:00Z", 25, "Agreed on a simple list with search.",
    [["Decisions", ["Newest first", "Invite link next to the team name"]]], []],
];
for (const [author, title, date, minutes, summary, sections, steps] of TEAM_NOTES) {
  const id = noteID(TEAM_SECRET, author, `${title}.md`);
  const payload = { schemaVersion: 1, author, note: {
    schemaVersion: 1, title, meetingDate: date, durationMinutes: minutes, summary,
    sections: sections.map(([heading, bullets]) => ({ heading, bullets })),
    nextSteps: steps.map(([text, isDone]) => ({ text, isDone })),
  } };
  const put = await fetch(`${origin}/api/teams/${TEAM_ID}/notes/${id}`, {
    method: "PUT", headers: { Authorization: `Bearer ${accessToken(TEAM_SECRET)}`, "Content-Type": "application/json" },
    body: JSON.stringify(teamSeal(TEAM_SECRET, TEAM_ID, id, payload)),
  });
  assert.equal(put.status, 201, `team note ${title}`);
}
{
  const id = itemID(`team:${TEAM_ID}`);
  const payload = JSON.stringify({
    schemaVersion: 1, kind: "team", teamID: TEAM_ID, secret: TEAM_SECRET.toString("base64url"),
    teamName: "Example Co", memberName: "Pat", memberID: "member-pat", pageBaseURL: "https://meetmouse.com/t",
    apiBaseURL: "https://meetmouse.com/api/teams",
  });
  assert.equal((await api(`/api/sync/items/meetmouse/${id}`, { method: "PUT", token: mac, raw: seal(id, payload) })).status, 201);
}

/// A fresh one-time pairing link, made the way the Mac makes it.
async function pairingLink(itemsKey = ITEMS_KEY) {
  const secret = randomBytes(32);
  const reply = await api("/api/sync/pairings", { method: "POST", token: mac, body: { wrapped: sealPairing(itemsKey, secret) } });
  assert.equal(reply.status, 201);
  const { id } = await reply.json();
  return `${origin}/#pair=${id}.${secret.toString("base64url")}`;
}
async function signInPage(page, email) {
  await page.goto(`${origin}/`);
  await page.fill("#emailInput", email);
  await page.click("#emailForm button[type=submit]");
  await page.waitForSelector("#codeForm:not([hidden])");
  await page.fill("#codeInput", lastCode());
  await page.click("#codeForm button[type=submit]");
}
const sealedCount = page => page.evaluate(() => new Promise((resolve, reject) => {
  const open = indexedDB.open("meetmouse-sync", 1);
  open.onerror = () => reject(open.error);
  open.onsuccess = () => {
    const request = open.result.transaction("sealed").objectStore("sealed").count();
    request.onsuccess = () => { resolve(request.result); open.result.close(); };
  };
}));

const browser = await chromium.launch();
const errors = [];
const watch = page => page.on("console", message => { if (message.type() === "error") errors.push(message.text()); });
try {
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const page = await context.newPage();
  watch(page);
  // The old address redirects to the app (here, on one origin, to "/").
  const moved = await fetch(`${origin}/app`, { redirect: "manual" });
  assert.equal(moved.status, 301);
  await signInPage(page, EMAIL);
  await page.waitForSelector("#unlock:not([hidden])");
  assert.equal(await page.isVisible("#recoveryForm"), true);
  const cookies = await context.cookies();
  assert.ok(cookies.some(cookie => cookie.name === "mm_session" && cookie.httpOnly), "HttpOnly session cookie");

  await page.fill("#recoveryInput", RECOVERY_TEXT.replace("CHJP", "CHJX"));
  await page.click("#recoveryForm button[type=submit]");
  await page.waitForFunction(() => document.querySelector("#unlockStatus").textContent.length > 0);
  assert.match(await page.textContent("#unlockStatus"), /recovery key/i);
  // Open a meeting while the first load is still running: one load, no reset.
  slowItems = 250;
  changeFetches = 0;
  await page.fill("#recoveryInput", RECOVERY_TEXT.toLowerCase());
  await page.click("#recoveryForm button[type=submit]");
  await page.waitForFunction(() => document.querySelector("#listStatus").textContent.includes("Decrypting"));
  const onboardingID = itemID(MEETINGS[1][0]);
  await page.evaluate(id => { location.hash = `#m/${id}`; }, onboardingID);
  await page.waitForSelector("#meeting:not([hidden])");
  assert.equal(await page.textContent("#meetingTitle"), "Onboarding review with Sam");
  assert.equal(new URL(page.url()).hash, `#m/${onboardingID}`);
  assert.equal(changeFetches, 1, "one load, not two");
  slowItems = 0;
  await page.click("#backLink");
  await page.waitForSelector("#meetings li:nth-child(4)");
  const titles = await page.$$eval("#meetings .meeting-title", nodes => nodes.map(node => node.textContent));
  assert.deepEqual(titles, ["Imported: roadmap chat", "Design critique: settings", "Onboarding review with Sam", "Weekly product sync"]);
  assert.match(await page.textContent("#meetings li:nth-child(2) .meeting-meta"), /1 h 3 min/);
  await page.screenshot({ path: `${shots}list-1440.png`, fullPage: true });

  // Team tab: the synced team item opens the team's notes.
  assert.equal(await page.isVisible("#tabs"), true);
  await page.click("#tabTeam");
  await page.waitForSelector("#teamNotes li:nth-child(3)");
  assert.equal(new URL(page.url()).hash, "#team");
  assert.equal(await page.textContent("#teamName"), "Example Co");
  const teamTitles = await page.$$eval("#teamNotes .meeting-title", nodes => nodes.map(node => node.textContent));
  assert.deepEqual(teamTitles, ["Design review: team tab", "Customer call: onboarding", "Launch planning"]);
  assert.match(await page.textContent("#teamNotes li:nth-child(2) .meeting-meta"), /^Sam · .*30 min$/);
  assert.equal(await page.isVisible("#teamEmpty"), false);
  await page.screenshot({ path: `${shots}team-1440.png`, fullPage: true });
  await page.fill("#teamSearch", "checklist");
  await page.waitForFunction(() => document.querySelectorAll("#teamNotes li").length === 1);
  await page.fill("#teamSearch", "");
  await page.click("#teamNotes li:nth-child(3) a");
  await page.waitForSelector("#teamNote:not([hidden])");
  assert.equal(await page.textContent("#teamNoteTitle"), "Launch planning");
  assert.deepEqual(await page.$$eval("#teamNoteSections h2", nodes => nodes.map(node => node.textContent)),
    ["Summary", "Notes", "Next steps"]);
  assert.match(await page.textContent("#teamNoteSections"), /Jordan writes the post/);
  await page.screenshot({ path: `${shots}team-note-1440.png`, fullPage: true });
  await context.grantPermissions(["clipboard-read", "clipboard-write"]);
  await page.click("#teamBack");
  await page.waitForSelector("#team:not([hidden])");
  await page.click("#inviteButton");
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()),
    `https://meetmouse.com/t/${TEAM_ID}#${TEAM_SECRET.toString("base64url")}`);
  // Dictations tab: Rhino's items open with the same key, newest first.
  await page.click("#tabDictations");
  await page.waitForSelector("#dictationRows li:nth-child(3)");
  const said = await page.$$eval("#dictationRows .dictation-text", nodes => nodes.map(node => node.textContent));
  assert.deepEqual(said, DICTATIONS.map(entry => entry[1].trim()).reverse());
  assert.match(await page.textContent("#dictationRows li:nth-child(2) .meeting-meta"), /· Notes · 5 words$/);
  await page.screenshot({ path: `${shots}dictations-1440.png`, fullPage: true });
  await page.click("#dictationRows li:nth-child(1) .link-button");
  assert.equal(await page.$eval("#dictationRows li:nth-child(1) .dictation-text", node => node.scrollHeight > node.clientHeight + 1), false);
  await page.click("#dictationRows li:nth-child(2) .ghost");
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()), "Remember to water the plants.");
  await page.fill("#dictationSearch", "alex mail");
  await page.waitForFunction(() => document.querySelectorAll("#dictationRows li").length === 1);
  await page.fill("#dictationSearch", "");

  await page.click("#tabMeetings");
  await page.waitForSelector("#list:not([hidden])");

  await page.fill("#searchInput", "welcome timing");
  await page.waitForFunction(() => document.querySelectorAll("#meetings li").length === 1);
  await page.fill("#searchInput", "");
  await page.waitForFunction(() => document.querySelectorAll("#meetings li").length === 4);

  // The Granola import shows its notes, and unknown sections by name.
  await page.click("#meetings li:nth-child(1) a");
  await page.waitForSelector("#meeting:not([hidden])");
  const imported = await page.$$eval("#meetingSections h2", nodes => nodes.map(node => node.textContent));
  assert.deepEqual(imported, ["Imported notes", "Transcript", "Action Items"]);
  assert.doesNotMatch(await page.textContent("#meetingSections"), /No AI notes/);
  assert.match(await page.textContent("#meetingSections"), /Ship the web app before the holidays/);
  await page.click("#backLink");
  await page.click("#meetings li:nth-child(3) a");
  await page.waitForSelector("#meeting:not([hidden])");
  assert.equal(await page.textContent("#meetingTitle"), "Onboarding review with Sam");
  const sections = await page.$$eval("#meetingSections h2", nodes => nodes.map(node => node.textContent));
  assert.deepEqual(sections, ["Notes", "Transcript", "Before the call", "Planned questions"], "Nudges stay hidden");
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
  assert.equal(await page.isVisible("#lockButton"), false);
  assert.equal(await page.isVisible("#recoveryForm"), true);
  assert.equal(await sealedCount(page), 0);

  // Lock in the middle of a load: nothing from it is shown or written back.
  slowItems = 400;
  await page.fill("#recoveryInput", RECOVERY_TEXT);
  await page.click("#recoveryForm button[type=submit]");
  await page.waitForFunction(() => document.querySelector("#listStatus").textContent.includes("Decrypting"));
  await page.click("#lockButton");
  await page.waitForSelector("#unlock:not([hidden])");
  await page.waitForTimeout(1200);
  slowItems = 0;
  assert.equal(await page.isVisible("#unlock"), true, "still locked");
  assert.equal(await page.isVisible("#list"), false);
  assert.equal(await sealedCount(page), 0, "no sealed items written after Lock");
  await context.close();

  // Phone: a fresh browser, signed in, opened from the Mac's QR (#pair=…).
  const phone = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true, deviceScaleFactor: 2 });
  const mobile = await phone.newPage();
  watch(mobile);
  await signInPage(mobile, EMAIL);
  await mobile.waitForSelector("#unlock:not([hidden])");
  await mobile.screenshot({ path: `${shots}unlock-390.png`, fullPage: true });
  const link = await pairingLink();
  await mobile.goto(link);
  await mobile.waitForSelector("#meetings li:nth-child(4)");
  assert.equal(new URL(mobile.url()).hash, "", "the secret leaves the address bar");
  const overflow = await mobile.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  assert.ok(overflow <= 0, `no sideways scroll at 390 (${overflow}px)`);
  await mobile.screenshot({ path: `${shots}list-390.png`, fullPage: true });
  await mobile.click("#tabDictations");
  await mobile.waitForSelector("#dictationRows li:nth-child(3)");
  assert.ok(await mobile.evaluate(() => document.documentElement.scrollWidth - window.innerWidth) <= 0, "no sideways scroll on dictations");
  await mobile.screenshot({ path: `${shots}dictations-390.png`, fullPage: true });
  await mobile.click("#tabMeetings");
  await mobile.waitForSelector("#list:not([hidden])");
  await mobile.click("#meetings li:first-child a");
  await mobile.waitForSelector("#meeting:not([hidden])");
  assert.ok(await mobile.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth));
  await mobile.screenshot({ path: `${shots}meeting-390.png`, fullPage: true });
  await mobile.evaluate(() => { location.hash = "#team"; });
  await mobile.waitForSelector("#teamNotes li:nth-child(3)");
  assert.ok(await mobile.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth), "team at 390");
  await mobile.screenshot({ path: `${shots}team-390.png`, fullPage: true });
  await mobile.click("#teamNotes li:nth-child(1) a");
  await mobile.waitForSelector("#teamNote:not([hidden])");
  assert.ok(await mobile.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth), "team note at 390");
  await mobile.screenshot({ path: `${shots}team-note-390.png`, fullPage: true });

  // A pairing link for a different key, opened in this already-unlocked tab:
  // the old key is dropped and the new one is checked (and refused).
  await mobile.evaluate(href => { location.hash = new URL(href).hash; }, await pairingLink(randomBytes(32)));
  await mobile.waitForSelector("#unlock:not([hidden])");
  assert.match(await mobile.textContent("#unlockStatus"), /different account or an old key/);
  assert.equal(await mobile.isVisible("#lockButton"), false);

  // The first link again (browser history): used up, opens nothing.
  await mobile.goto(link);
  await mobile.waitForSelector("#unlock:not([hidden])");
  assert.match(await mobile.textContent("#unlockStatus"), /expired or was already used/);
  assert.equal(await mobile.isVisible("#recoveryForm"), true);
  await phone.close();

  // Rhino only: no meetings, so the app opens on the dictations; the
  // Meetings tab still works and says it's empty.
  await api("/api/auth/start", { method: "POST", body: { email: "rae@example.com", app: "rhino" } });
  const { session: rhinoMac } = await (await api("/api/auth/verify", { method: "POST", body: { email: "rae@example.com", code: lastCode() } })).json();
  db.prepare(`INSERT INTO subscriptions (account_id, status, current_period_end, updated_at) VALUES (?, 'active', ?, ?)`)
    .run(db.prepare("SELECT id FROM accounts WHERE email = ?").get("rae@example.com").id, Math.floor(Date.now() / 1000) + 86400, Math.floor(Date.now() / 1000));
  assert.equal((await api("/api/sync/key", { method: "PUT", token: rhinoMac, body: { envelope: ENVELOPE } })).status, 201);
  await seedDictations(rhinoMac);
  const rhinoOnly = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const rhinoPage = await rhinoOnly.newPage();
  watch(rhinoPage);
  await signInPage(rhinoPage, "rae@example.com");
  await rhinoPage.waitForSelector("#unlock:not([hidden])");
  await rhinoPage.fill("#recoveryInput", RECOVERY_TEXT);
  await rhinoPage.click("#recoveryForm button[type=submit]");
  await rhinoPage.waitForSelector("#dictations:not([hidden]) #dictationRows li:nth-child(3)");
  await rhinoPage.click("#tabMeetings");
  await rhinoPage.waitForSelector("#list:not([hidden])");
  assert.match(await rhinoPage.textContent("#listStatus"), /No synced meetings yet/);
  await rhinoOnly.close();

  // Paywall: a new account gets the trial; one that had Sync before doesn't.
  const fresh = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const freshPage = await fresh.newPage();
  watch(freshPage);
  await signInPage(freshPage, "sam@example.com");
  await freshPage.waitForSelector("#paywall:not([hidden])");
  assert.equal(await freshPage.textContent("#checkoutMonthly"), "Start 30 days free");
  assert.match(await freshPage.textContent("#paywallPrice"), /30 days free\. No card needed/);
  await freshPage.screenshot({ path: `${shots}paywall-1440.png`, fullPage: true });
  await fresh.close();
  await api("/api/auth/start", { method: "POST", body: { email: "lee@example.com", app: "meetmouse" } });
  await api("/api/auth/verify", { method: "POST", body: { email: "lee@example.com", code: lastCode() } });
  const lee = db.prepare("SELECT id FROM accounts WHERE email = ?").get("lee@example.com").id;
  db.prepare(`INSERT INTO subscriptions (account_id, stripe_subscription_id, status, current_period_end, updated_at)
    VALUES (?, 'sub_old', 'canceled', ?, ?)`).run(lee, 1_700_000_000, 1_700_000_000);
  const returning = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const returningPage = await returning.newPage();
  watch(returningPage);
  await signInPage(returningPage, "lee@example.com");
  await returningPage.waitForSelector("#paywall:not([hidden])");
  assert.equal(await returningPage.textContent("#checkoutMonthly"), "Start Sync");
  assert.doesNotMatch(await returningPage.textContent("#paywall"), /trial|free|no card/i);
  // A trial in its last week says so; one with weeks left doesn't.
  for (const [days, shown] of [[5, true], [20, false]]) {
    db.prepare("UPDATE subscriptions SET status = 'trialing', current_period_end = ? WHERE account_id = ?")
      .run(Math.floor(Date.now() / 1000) + days * 86400, lee);
    await returningPage.reload();
    await returningPage.waitForSelector("#unlock:not([hidden])");
    assert.equal(await returningPage.isVisible("#banner"), shown, `${days} days left`);
    if (shown) assert.match(await returningPage.textContent("#banner"), /free trial ends .*card on file/);
  }
  await returning.close();
} finally {
  await browser.close();
  server.close();
  db.close();
}
const real = errors.filter(text => !/Failed to load resource: the server responded with a status of (401|404|410)/.test(text));
assert.deepEqual(real, [], "console errors");
console.log(`Web app e2e passed. Screenshots in ${shots}`);
