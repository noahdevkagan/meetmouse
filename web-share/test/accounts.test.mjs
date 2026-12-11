import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import test from "node:test";
import { loadWorker, makeEnv } from "./harness.mjs";
import { normalizeEmail, validReturnURL } from "../src/accounts.js";
import { entitlement } from "../src/entitlement.js";

const worker = await loadWorker();
const b64u = buffer => Buffer.from(buffer).toString("base64url");

function fixture(t, extra = {}) {
  const { db, env } = makeEnv();
  Object.assign(env, { EMAIL_PROVIDER: "test", PUBLIC_BASE_URL: "https://meetmouse.com", ...extra });
  t.after(() => db.close());
  const req = (path, { method = "GET", body, headers = {}, session } = {}) =>
    worker.fetch(new Request("https://meetmouse.com" + path, {
      method,
      headers: {
        ...(session ? { Authorization: "Bearer " + session } : {}),
        ...(body !== undefined && typeof body !== "string" ? { "Content-Type": "application/json" } : {}),
        ...headers,
      },
      body: body === undefined ? undefined : typeof body === "string" ? body : JSON.stringify(body),
      redirect: "manual",
    }), env);
  const lastEmail = () => env.SENT_EMAILS.at(-1);
  const codeFrom = message => message.subject.match(/^(\d{6})/)[1];
  const tokenFrom = message => message.text.match(/\/auth\/link\?t=([A-Za-z0-9_-]{43})/)[1];
  const signIn = async (email = "pat@example.com", device = { app: "meetmouse", name: "Pat's MacBook" }) => {
    assert.equal((await req("/api/auth/start", { method: "POST", body: { email, app: device.app } })).status, 202);
    const reply = await req("/api/auth/verify", { method: "POST", body: { email, code: codeFrom(lastEmail()), device } });
    assert.equal(reply.status, 200);
    return (await reply.json()).session;
  };
  return { db, env, req, lastEmail, codeFrom, tokenFrom, signIn };
}

test("emails and return URLs are validated", () => {
  assert.equal(normalizeEmail("  Pat@Example.COM "), "pat@example.com");
  assert.equal(normalizeEmail("nope"), null);
  assert.equal(normalizeEmail("a@b"), null);
  assert.equal(validReturnURL("meetmouse://auth"), true);
  assert.equal(validReturnURL("rhino://auth/done"), true);
  assert.equal(validReturnURL("https://app.meetmouse.com/settings"), true);
  assert.equal(validReturnURL("https://evil.example/"), false);
  assert.equal(validReturnURL("javascript:alert(1)"), false);
  assert.equal(validReturnURL("https://meetmouse.com.evil.example/"), false);
});

test("start emails a 6-digit code and a link; the code signs in once", async t => {
  const { req, lastEmail, codeFrom, db } = fixture(t);
  const start = await req("/api/auth/start", { method: "POST", body: { email: "Pat@Example.com", app: "rhino" } });
  assert.equal(start.status, 202);
  const message = lastEmail();
  assert.equal(message.to, "pat@example.com");
  assert.match(message.subject, /^\d{6} is your Rhino sign-in code$/);
  assert.match(message.text, /https:\/\/meetmouse\.com\/auth\/link\?t=/);
  const code = codeFrom(message);
  // Nothing secret is stored in the clear.
  const row = db.prepare("SELECT token_hash, code_hash FROM login_tokens").get();
  assert.ok(!message.text.includes(row.token_hash));
  assert.notEqual(row.code_hash, code);

  const device = { app: "rhino", name: "Studio Mac" };
  const ok = await req("/api/auth/verify", { method: "POST", body: { email: "pat@example.com", code, device } });
  assert.equal(ok.status, 200);
  const { session, email } = await ok.json();
  assert.equal(email, "pat@example.com");
  assert.match(session, /^[A-Za-z0-9_-]{43}$/);
  const again = await req("/api/auth/verify", { method: "POST", body: { email: "pat@example.com", code, device } });
  assert.equal(again.status, 401);

  const me = await (await req("/api/me", { session })).json();
  assert.deepEqual(me, {
    email: "pat@example.com", entitled: false, plan: null, status: "none", renews_at: null,
    cancel_at_period_end: false, founder: false, apps: ["rhino"],
  });
});

test("wrong codes are capped at 5 attempts, then even the right code fails", async t => {
  const { req, lastEmail, codeFrom } = fixture(t);
  await req("/api/auth/start", { method: "POST", body: { email: "pat@example.com", app: "meetmouse" } });
  const code = codeFrom(lastEmail());
  const wrong = code === "000000" ? "111111" : "000000";
  for (let attempt = 0; attempt < 5; attempt += 1) {
    const reply = await req("/api/auth/verify", { method: "POST", body: { email: "pat@example.com", code: wrong } });
    assert.equal(reply.status, 401);
  }
  const right = await req("/api/auth/verify", { method: "POST", body: { email: "pat@example.com", code } });
  assert.equal(right.status, 401);
});

test("codes expire after 15 minutes", async t => {
  const { req, lastEmail, codeFrom, db } = fixture(t);
  await req("/api/auth/start", { method: "POST", body: { email: "pat@example.com", app: "meetmouse" } });
  db.prepare("UPDATE login_tokens SET expires_at = expires_at - 901").run();
  const reply = await req("/api/auth/verify", {
    method: "POST", body: { email: "pat@example.com", code: codeFrom(lastEmail()) },
  });
  assert.equal(reply.status, 401);
});

test("sign-in emails are rate-limited per address and per IP", async t => {
  const { req } = fixture(t);
  for (let index = 0; index < 5; index += 1) {
    assert.equal((await req("/api/auth/start", { method: "POST", body: { email: "pat@example.com" } })).status, 202);
  }
  assert.equal((await req("/api/auth/start", { method: "POST", body: { email: "pat@example.com" } })).status, 429);
  assert.equal((await req("/api/auth/start", { method: "POST", body: { email: "sam@example.com" } })).status, 202);

  const limited = fixture(t);
  const keys = [];
  limited.env.AUTH_RATE_LIMITER = { limit: async ({ key }) => { keys.push(key); return { success: false }; } };
  const reply = await limited.req("/api/auth/start", {
    method: "POST", body: { email: "pat@example.com" }, headers: { "cf-connecting-ip": "203.0.113.9" },
  });
  assert.equal(reply.status, 429);
  assert.deepEqual(keys, ["auth-start:203.0.113.9"]);
});

test("sign-in fails closed when no email provider is configured", async t => {
  const { req, db } = fixture(t, { EMAIL_PROVIDER: undefined });
  const reply = await req("/api/auth/start", { method: "POST", body: { email: "pat@example.com" } });
  assert.equal(reply.status, 503);
  assert.equal(db.prepare("SELECT count(*) AS n FROM login_tokens").get().n, 0);
});

test("the link page needs a click (POST) and gives the browser a session cookie", async t => {
  const { req, lastEmail, tokenFrom } = fixture(t);
  await req("/api/auth/start", { method: "POST", body: { email: "pat@example.com", app: "web" } });
  const token = tokenFrom(lastEmail());
  const getPage = await req(`/auth/link?t=${token}`);
  assert.equal(getPage.status, 200);
  assert.match(await getPage.text(), /method="post"/);
  // Prefetching the GET (mail scanners) did not use the token.
  const post = await req("/auth/link", {
    method: "POST", body: `t=${token}`, headers: { "Content-Type": "application/x-www-form-urlencoded" },
  });
  assert.equal(post.status, 200);
  const cookie = post.headers.get("set-cookie");
  assert.match(cookie, /^mm_session=[A-Za-z0-9_-]{43}; Path=\/; HttpOnly; Secure; SameSite=Lax/);
  const session = cookie.match(/mm_session=([^;]+)/)[1];
  const me = await req("/api/me", { headers: { Cookie: `mm_session=${session}` } });
  assert.equal((await me.json()).email, "pat@example.com");
  const reuse = await req("/auth/link", {
    method: "POST", body: `t=${token}`, headers: { "Content-Type": "application/x-www-form-urlencoded" },
  });
  assert.equal(reuse.status, 410);
});

test("app links redirect to meetmouse:// with a grant that needs the PKCE verifier", async t => {
  const { req, lastEmail, tokenFrom } = fixture(t);
  const verifier = b64u(Buffer.alloc(32, 5));
  const challenge = b64u(createHash("sha256").update(verifier).digest());
  assert.equal((await req("/api/auth/start", {
    method: "POST", body: { email: "pat@example.com", app: "meetmouse", returnUrl: "meetmouse://auth" },
  })).status, 400, "app return URLs need a challenge");
  await req("/api/auth/start", {
    method: "POST", body: { email: "pat@example.com", app: "meetmouse", returnUrl: "meetmouse://auth", challenge },
  });
  const post = await req("/auth/link", {
    method: "POST", body: `t=${tokenFrom(lastEmail())}`, headers: { "Content-Type": "application/x-www-form-urlencoded" },
  });
  assert.equal(post.status, 303);
  const location = post.headers.get("location");
  assert.match(location, /^meetmouse:\/\/auth\?grant=[A-Za-z0-9_-]{43}$/);
  const grant = location.split("grant=")[1];

  const stolen = await req("/api/auth/exchange", {
    method: "POST", body: { grant, verifier: b64u(Buffer.alloc(32, 6)) },
  });
  assert.equal(stolen.status, 401);
  const device = { app: "meetmouse", name: "Work Mac" };
  const ok = await req("/api/auth/exchange", { method: "POST", body: { grant, verifier, device } });
  assert.equal(ok.status, 200);
  const { session } = await ok.json();
  assert.equal((await (await req("/api/me", { session })).json()).apps[0], "meetmouse");
  const replay = await req("/api/auth/exchange", { method: "POST", body: { grant, verifier } });
  assert.equal(replay.status, 401);
});

test("one account across both apps; logout ends only that session", async t => {
  const { req, signIn, db } = fixture(t);
  const mouse = await signIn("pat@example.com", { app: "meetmouse", name: "Mac A" });
  const rhino = await signIn("pat@example.com", { app: "rhino", name: "Mac B" });
  assert.equal(db.prepare("SELECT count(*) AS n FROM accounts").get().n, 1);
  assert.deepEqual((await (await req("/api/me", { session: rhino })).json()).apps, ["meetmouse", "rhino"]);
  assert.equal((await req("/api/auth/logout", { method: "POST", session: rhino })).status, 204);
  assert.equal((await req("/api/me", { session: rhino })).status, 401);
  assert.equal((await req("/api/me", { session: mouse })).status, 200);
});

test("/api/me needs a valid session; cookie writes need same origin", async t => {
  const { req, signIn } = fixture(t);
  assert.equal((await req("/api/me")).status, 401);
  assert.equal((await req("/api/me", { session: "x".repeat(43) })).status, 401);
  const session = await signIn();
  const crossSite = await req("/api/auth/logout", {
    method: "POST", headers: { Cookie: `mm_session=${session}`, Origin: "https://evil.example" },
  });
  assert.equal(crossSite.status, 204);
  assert.equal((await req("/api/me", { session })).status, 200, "a cross-site POST didn't log the user out");
});

test("entitlement: active and trialing yes, past_due only within grace, canceled no", () => {
  const time = 1_800_000_000;
  const day = 86400;
  const sub = (status, extra = {}) => ({ status, current_period_end: time + 10 * day, past_due_since: null, ...extra });
  assert.equal(entitlement(null, time).entitled, false);
  assert.equal(entitlement(sub("trialing"), time).entitled, true);
  assert.equal(entitlement(sub("active"), time).entitled, true);
  assert.equal(entitlement(sub("past_due", { past_due_since: time - 2 * day }), time).entitled, true);
  assert.equal(entitlement(sub("past_due", { past_due_since: time - 4 * day }), time).entitled, false);
  assert.equal(entitlement(sub("past_due", { past_due_since: time - 4 * day }), time, { SYNC_GRACE_DAYS: "7" }).entitled, true);
  assert.equal(entitlement(sub("canceled"), time).entitled, false);
  assert.equal(entitlement(sub("incomplete"), time).entitled, false);
  assert.equal(entitlement(sub("unpaid"), time).entitled, false);
  // A missed renewal webhook doesn't keep access forever.
  assert.equal(entitlement(sub("active", { current_period_end: time - 4 * day }), time).entitled, false);
  assert.equal(entitlement(sub("active", { current_period_end: time - 1 * day }), time).entitled, true);
});
