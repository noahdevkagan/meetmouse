// Browser check of the sign-in link page: in a real Chromium, pressing
// Continue must reach the app's meetmouse:// URL. Chrome applies the page's
// CSP form-action to every redirect hop of a form POST, so a policy of only
// 'self' silently blocks the 303 to the app. Not part of `npm test` (needs
// Playwright):   node test/e2e-signin.mjs
// LEGACY_POLICY=1 swaps in the old form-action 'self' to show the check fails.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createServer } from "node:http";
import { createRequire } from "node:module";
import { loadWorker, makeEnv } from "./harness.mjs";

const require = createRequire(import.meta.url);
const { chromium } = require("playwright");
const legacy = process.env.LEGACY_POLICY === "1";

const worker = await loadWorker();
const linkReplies = [];
const { db, env } = makeEnv();
Object.assign(env, { EMAIL_PROVIDER: "test" });
const server = createServer(async (incoming, outgoing) => {
  const chunks = [];
  for await (const chunk of incoming) chunks.push(chunk);
  const response = await worker.fetch(new Request(`http://${incoming.headers.host}${incoming.url}`, {
    method: incoming.method,
    headers: incoming.headers,
    body: chunks.length ? Buffer.concat(chunks) : undefined,
    redirect: "manual",
  }), env);
  const headers = Object.fromEntries(response.headers);
  if (legacy && headers["content-security-policy"]) {
    headers["content-security-policy"] = headers["content-security-policy"].replace(/form-action [^;]+/, "form-action 'self'");
  }
  if (incoming.method === "POST" && incoming.url === "/auth/link") linkReplies.push(response);
  outgoing.writeHead(response.status, headers);
  outgoing.end(Buffer.from(await response.arrayBuffer()));
});
await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
const origin = `http://127.0.0.1:${server.address().port}`;

const challenge = createHash("sha256").update("v".repeat(43)).digest("base64url");
const start = await fetch(`${origin}/api/auth/start`, {
  method: "POST", headers: { "Content-Type": "application/json" },
  body: JSON.stringify({ email: "pat@example.com", app: "meetmouse", returnUrl: "meetmouse://auth", challenge }),
});
assert.equal(start.status, 202);
const token = env.SENT_EMAILS.at(-1).text.match(/\/auth\/link\?t=([A-Za-z0-9_-]{43})/)[1];

const browser = await chromium.launch();
const page = await browser.newPage();
const errors = [];
page.on("console", message => { if (message.type() === "error") errors.push(message.text()); });
await page.goto(`${origin}/auth/link?t=${token}`);
await page.click("button[type=submit]", { noWaitAfter: true });
await page.waitForTimeout(1500);
await browser.close();
server.close();

assert.equal(linkReplies.length, 1);
assert.equal(linkReplies[0].status, 303, "the link POST was refused (Origin check?)");
assert.match(linkReplies[0].headers.get("location"), /^meetmouse:\/\/auth\?grant=/);
const blocked = errors.filter(text => /form-action|Refused to send form data/.test(text));
console.log(blocked.length ? `Blocked by CSP:\n${blocked.join("\n")}` : "No CSP violation: the redirect to meetmouse:// was allowed.");
assert.equal(db.prepare("SELECT count(*) AS n FROM login_tokens WHERE grant_hash IS NOT NULL").get().n, 1);
assert.equal(blocked.length, 0, "form-action blocked the redirect to the app");
