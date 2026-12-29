// Mouse+Rhino Sync accounts: email sign-in (link or 6-digit code), sessions,
// devices, and GET /api/me, the entitlement call both apps make.
//
// Sign-in flow
//   1. POST /api/auth/start {email, app, returnUrl?, challenge?}
//      emails a 6-digit code and a link to /auth/link?t=<token>.
//   2a. The app posts the code: POST /api/auth/verify {email, code, device?}
//       → {session}.
//   2b. Or the person opens the link. GET shows a "Continue" button (mail
//       scanners prefetch GETs and must not burn the single-use token); its
//       POST redeems the token. With an app return URL (meetmouse:// or
//       rhino://) it redirects there with a one-time `grant`, which the app
//       trades for a session: POST /api/auth/exchange {grant, verifier, device?}.
//       `challenge` = base64url(SHA-256(verifier)), PKCE-style, so another app
//       that registered the same URL scheme can't use an intercepted grant.
//       With no return URL (or a web one) the browser gets a cookie, on the
//       web app's own origin only (app.meetmouse.com, APP_BASE_URL): web
//       sign-in links point there, and a web link opened on meetmouse.com is
//       sent there before it is used.
import { sha256Base64URL } from "./core.js";
import { EmailNotConfigured, sendEmail, signInEmail } from "./email.js";
import {
  effectiveSubscription, entitlement, lapsedAt, READ_AFTER_LAPSE_DAYS, syncAccess,
} from "./entitlement.js";

export const LOGIN_TTL_SECONDS = 15 * 60;
export const GRANT_TTL_SECONDS = 5 * 60;
export const SESSION_TTL_SECONDS = 365 * 24 * 60 * 60;
export const MAX_CODE_ATTEMPTS = 5;
// Per address and requester (IP bucket), so one requester can't use up
// someone else's sign-ins; plus a looser per-address cap against mail bombing.
export const MAX_STARTS_PER_REQUESTER_PER_HOUR = 5;
export const MAX_STARTS_PER_EMAIL_PER_HOUR = 30;
export const SESSION_COOKIE = "mm_session";
const APPS = new Set(["meetmouse", "rhino", "web"]);
export const DEFAULT_APP_BASE_URL = "https://app.meetmouse.com";
const LOCAL_HOSTS = new Set(["localhost", "127.0.0.1"]);
const MAX_REQUEST_BYTES = 8 * 1024;

const now = () => Math.floor(Date.now() / 1000);

export function randomToken(bytes = 32) {
  const raw = crypto.getRandomValues(new Uint8Array(bytes));
  let binary = "";
  for (const byte of raw) binary += String.fromCharCode(byte);
  return btoa(binary).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
}

export function randomCode() {
  // Rejection sampling keeps all 10^6 codes equally likely.
  const limit = Math.floor(0x100000000 / 1_000_000) * 1_000_000;
  for (;;) {
    const [value] = crypto.getRandomValues(new Uint32Array(1));
    if (value < limit) return String(value % 1_000_000).padStart(6, "0");
  }
}

export function normalizeEmail(value) {
  if (typeof value !== "string") return null;
  const email = value.trim().toLowerCase();
  if (email.length > 254 || !/^[^\s@<>()",;:]+@[^\s@<>()",;:]+\.[a-z0-9-]{2,}$/.test(email)) return null;
  return email;
}

/// Only our own apps' schemes and our own web origins may receive a grant.
export function validReturnURL(value) {
  if (value === undefined || value === null || value === "") return true;
  if (typeof value !== "string" || value.length > 300) return false;
  if (/^(meetmouse|rhino):\/\/[A-Za-z0-9/_.-]*$/.test(value)) return true;
  try {
    const url = new URL(value);
    return url.protocol === "https:" && ["meetmouse.com", "app.meetmouse.com"].includes(url.hostname)
      && !url.username && !url.password;
  } catch {
    return false;
  }
}

/// The web app's origin. It has a host of its own so script on the share
/// pages (meetmouse.com/p/, /t/) can never reach its session cookie or the
/// items key it keeps in IndexedDB.
export function appOrigin(env) {
  try {
    return new URL(env?.APP_BASE_URL || DEFAULT_APP_BASE_URL).origin;
  } catch {
    return DEFAULT_APP_BASE_URL;
  }
}

/// `wrangler dev` and the browser tests serve every route on one local origin.
export const isLocalHost = url => LOCAL_HOSTS.has(url.hostname);

/// Requests to the web app's origin: the only place a session cookie is set or honored.
export const isAppHost = (url, env) => url.origin === appOrigin(env) || isLocalHost(url);

/// Where the web app lives, seen from this request.
export const webAppBase = (env, url) => (isLocalHost(url) ? url.origin : appOrigin(env));

const isAppReturn = value => typeof value === "string" && /^(meetmouse|rhino):\/\//.test(value);

function changes(result) {
  return Number(result?.meta?.changes ?? result?.changes ?? 0);
}

export async function readJSON(request, reply, { allowEmpty = false } = {}) {
  const declared = Number(request.headers.get("content-length") ?? "0");
  if (declared > MAX_REQUEST_BYTES) return { failure: reply.error("Request is too large.", 413) };
  const raw = await request.text();
  if (raw.length > MAX_REQUEST_BYTES) return { failure: reply.error("Request is too large.", 413) };
  if (allowEmpty && raw.trim() === "") return { body: {} };
  try {
    const body = JSON.parse(raw);
    if (!body || typeof body !== "object" || Array.isArray(body)) throw new Error();
    return { body };
  } catch {
    return { failure: reply.error("Invalid JSON.", 400) };
  }
}

// IP limiter: the Cloudflare rate-limit binding. The IP is used as the
// limiter key only and never stored.
async function ipLimited(request, env, scope) {
  const limiter = env.AUTH_RATE_LIMITER ?? env.CREATE_RATE_LIMITER;
  const ip = request.headers.get("cf-connecting-ip") ?? "local-development";
  const { success } = await limiter.limit({ key: `${scope}:${ip}` });
  return !success;
}

function validDevice(device) {
  if (device === undefined || device === null) return true;
  return typeof device === "object" && APPS.has(device.app)
    && typeof device.name === "string" && device.name.trim().length > 0 && device.name.length <= 100;
}

async function startSignIn(request, env, url, reply) {
  if (await ipLimited(request, env, "auth-start")) return reply.error("Too many sign-in emails. Try again shortly.", 429);
  const { body, failure } = await readJSON(request, reply);
  if (failure) return failure;
  const email = normalizeEmail(body.email);
  if (!email) return reply.error("Enter a valid email address.", 400);
  const app = body.app ?? "web";
  if (!APPS.has(app)) return reply.error("Unknown app.", 400);
  if (!validReturnURL(body.returnUrl)) return reply.error("Invalid return URL.", 400);
  const challenge = body.challenge ?? null;
  if (challenge !== null && (typeof challenge !== "string" || !/^[A-Za-z0-9_-]{43}$/.test(challenge))) {
    return reply.error("Invalid challenge.", 400);
  }
  if (isAppReturn(body.returnUrl) && !challenge) return reply.error("App sign-in needs a challenge.", 400);

  const time = now();
  const ip = request.headers.get("cf-connecting-ip") ?? "local-development";
  const requester = (await sha256Base64URL(`${ip}|${email}`)).slice(0, 4);
  const recent = await env.DB.prepare(
    `SELECT count(*) AS total, sum(requester = ?3) AS mine
     FROM login_tokens WHERE email = ?1 AND created_at > ?2`,
  ).bind(email, time - 3600, requester).first();
  if (Number(recent?.mine ?? 0) >= MAX_STARTS_PER_REQUESTER_PER_HOUR
      || Number(recent?.total ?? 0) >= MAX_STARTS_PER_EMAIL_PER_HOUR) {
    return reply.error("Too many sign-in emails for this address. Try again in an hour.", 429);
  }

  const id = randomToken(16);
  const token = randomToken();
  const code = randomCode();
  await env.DB.prepare(
    `INSERT INTO login_tokens
     (id, email, token_hash, code_hash, app, return_url, challenge, requester, created_at, expires_at)
     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)`,
  ).bind(id, email, await sha256Base64URL(token), await sha256Base64URL(`${id}:${code}`),
    app, body.returnUrl || null, challenge, requester, time, time + LOGIN_TTL_SECONDS).run();

  // Web sign-ins redeem on the web app's origin, where the cookie belongs.
  const base = isAppReturn(body.returnUrl) || (app !== "web" && !body.returnUrl)
    ? env.PUBLIC_BASE_URL ?? url.origin
    : webAppBase(env, url);
  try {
    await sendEmail(env, signInEmail({ to: email, code, app, link: `${base}/auth/link?t=${token}` }),
      { idempotencyKey: id });
  } catch (cause) {
    await env.DB.prepare("DELETE FROM login_tokens WHERE id = ?1").bind(id).run();
    if (cause instanceof EmailNotConfigured) return reply.error("Sign-in email isn't set up yet.", 503);
    return reply.error("Couldn't send the sign-in email. Try again.", 502);
  }
  return reply.json({ sent: true, expiresIn: LOGIN_TTL_SECONDS }, 202);
}

async function findOrCreateAccount(env, email) {
  await env.DB.prepare(
    "INSERT OR IGNORE INTO accounts (id, email, created_at) VALUES (?1, ?2, ?3)",
  ).bind(randomToken(16), email, now()).run();
  return env.DB.prepare("SELECT id, email, created_at FROM accounts WHERE email = ?1").bind(email).first();
}

async function createSession(env, accountID, device) {
  const time = now();
  let deviceID = null;
  if (device) {
    deviceID = randomToken(16);
    await env.DB.prepare(
      `INSERT INTO devices (id, account_id, app, name, created_at, last_seen)
       VALUES (?1, ?2, ?3, ?4, ?5, ?5)`,
    ).bind(deviceID, accountID, device.app, device.name.trim(), time).run();
  }
  const token = randomToken();
  await env.DB.prepare(
    `INSERT INTO sessions (token_hash, account_id, device_id, created_at, expires_at, last_used_at)
     VALUES (?1, ?2, ?3, ?4, ?5, ?4)`,
  ).bind(await sha256Base64URL(token), accountID, deviceID, time, time + SESSION_TTL_SECONDS).run();
  return { token, expiresAt: time + SESSION_TTL_SECONDS, deviceID };
}

async function verifyCode(request, env, url, reply) {
  if (await ipLimited(request, env, "auth-verify")) return reply.error("Too many attempts. Try again shortly.", 429);
  const { body, failure } = await readJSON(request, reply);
  if (failure) return failure;
  // The web app asks for an HttpOnly cookie instead of a token in the body.
  // Only from our own pages: otherwise a site could post the attacker's
  // own code and sign the visitor's browser into the attacker's account.
  const wantsCookie = body.cookie === true;
  if (wantsCookie && (request.headers.get("origin") !== url.origin || !isAppHost(url, env))) {
    return reply.error("Sign in from MeetMouse's own page.", 403);
  }
  const email = normalizeEmail(body.email);
  const code = typeof body.code === "string" ? body.code.replace(/\s/g, "") : "";
  if (!email || !/^\d{6}$/.test(code)) return reply.error("Enter the 6-digit code from the email.", 400);
  if (!validDevice(body.device)) return reply.error("Invalid device.", 400);

  const time = now();
  // Any live code for the address works, so someone asking for more codes
  // can't invalidate the one already in the person's inbox. Every guess
  // counts against all live codes for the address (5 each).
  const live = await env.DB.prepare(
    `SELECT id, code_hash FROM login_tokens
     WHERE email = ?1 AND used_at IS NULL AND expires_at > ?2 AND attempts < ?3`,
  ).bind(email, time, MAX_CODE_ATTEMPTS).all();
  const rows = live.results ?? [];
  const invalid = () => reply.error("That code is wrong or expired. Ask for a new one.", 401);
  if (rows.length === 0) return invalid();
  await env.DB.prepare(
    "UPDATE login_tokens SET attempts = attempts + 1 WHERE email = ?1 AND used_at IS NULL AND expires_at > ?2",
  ).bind(email, time).run();
  let match = null;
  for (const row of rows) {
    if (await sha256Base64URL(`${row.id}:${code}`) === row.code_hash) match = row;
  }
  if (!match) return invalid();
  const used = await env.DB.prepare(
    "UPDATE login_tokens SET used_at = ?2 WHERE id = ?1 AND used_at IS NULL AND attempts <= ?3",
  ).bind(match.id, time, MAX_CODE_ATTEMPTS).run();
  if (changes(used) !== 1) return invalid();

  const account = await findOrCreateAccount(env, email);
  const session = await createSession(env, account.id, body.device);
  if (wantsCookie) {
    return reply.json({ expiresAt: session.expiresAt, email: account.email }, 200,
      { "Set-Cookie": sessionCookie(session.token) });
  }
  return reply.json({ session: session.token, expiresAt: session.expiresAt, email: account.email });
}

const sessionCookie = token =>
  `${SESSION_COOKIE}=${token}; Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=${SESSION_TTL_SECONDS}`;

async function exchangeGrant(request, env, reply) {
  if (await ipLimited(request, env, "auth-verify")) return reply.error("Too many attempts. Try again shortly.", 429);
  const { body, failure } = await readJSON(request, reply);
  if (failure) return failure;
  if (typeof body.grant !== "string" || typeof body.verifier !== "string"
      || body.grant.length > 100 || body.verifier.length < 43 || body.verifier.length > 128) {
    return reply.error("Invalid sign-in grant.", 400);
  }
  if (!validDevice(body.device)) return reply.error("Invalid device.", 400);
  const time = now();
  const row = await env.DB.prepare(
    `SELECT id, email, challenge, grant_expires_at, grant_used_at FROM login_tokens
     WHERE grant_hash = ?1`,
  ).bind(await sha256Base64URL(body.grant)).first();
  const invalid = () => reply.error("That sign-in link expired. Sign in again.", 401);
  if (!row || row.grant_used_at !== null || Number(row.grant_expires_at) <= time) return invalid();
  if (!row.challenge || await sha256Base64URL(body.verifier) !== row.challenge) return invalid();
  const used = await env.DB.prepare(
    "UPDATE login_tokens SET grant_used_at = ?2 WHERE id = ?1 AND grant_used_at IS NULL",
  ).bind(row.id, time).run();
  if (changes(used) !== 1) return invalid();
  const account = await findOrCreateAccount(env, row.email);
  const session = await createSession(env, account.id, body.device);
  return reply.json({ session: session.token, expiresAt: session.expiresAt, email: account.email });
}

const pageStyle = "body{font-family:-apple-system,system-ui,sans-serif;color:#1d1d1f;max-width:420px;"
  + "margin:15vh auto;padding:0 24px;text-align:center}button{font:inherit;font-weight:600;padding:12px 28px;"
  + "border-radius:10px;border:0;background:#1d1d1f;color:#fff;cursor:pointer}p{color:#6e6e73}"
  + "@media(prefers-color-scheme:dark){body{background:#1c1c1e;color:#f5f5f7}button{background:#f5f5f7;color:#1c1c1e}}";

export function page(title, inner) {
  return `<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex">
<title>${title}</title><style>${pageStyle}</style></head><body>${inner}</body></html>`;
}

function linkPage(token) {
  const safe = /^[A-Za-z0-9_-]{43}$/.test(token ?? "") ? token : "";
  if (!safe) return page("Sign-in link", "<h1>This sign-in link isn't valid</h1><p>Ask the app for a new one.</p>");
  return page("Sign in", `<h1>Sign in to MeetMouse + Rhino</h1>
<form method="post" action="/auth/link"><input type="hidden" name="t" value="${safe}">
<button type="submit">Continue</button></form>
<p>Links work once and expire in 15 minutes.</p>`);
}

// The POST must come from our own link page. Without this, a site could
// post the attacker's own fresh link token and sign the victim's browser
// (or app) into the attacker's account (login CSRF).
function sameOrigin(request, url) {
  const origin = request.headers.get("origin");
  if (origin) return origin === url.origin;
  const referer = request.headers.get("referer");
  return typeof referer === "string" && (referer === url.origin || referer.startsWith(`${url.origin}/`));
}

async function redeemLink(request, env, url, reply) {
  if (!sameOrigin(request, url)) {
    return reply.html(page("Sign in", "<h1>Open the link from your email again</h1><p>This sign-in didn't come from our page.</p>"), 403);
  }
  if (await ipLimited(request, env, "auth-verify")) return reply.html(page("Slow down", "<h1>Too many attempts</h1><p>Try again shortly.</p>"), 429);
  const form = await request.formData().catch(() => null);
  const token = form?.get("t");
  const expired = () => reply.html(page("Link expired",
    "<h1>This sign-in link expired or was already used</h1><p>Ask the app for a new one, or type the 6-digit code from the email.</p>"), 410);
  if (typeof token !== "string" || !/^[A-Za-z0-9_-]{43}$/.test(token)) return expired();
  const time = now();
  const row = await env.DB.prepare(
    "SELECT id, email, return_url, challenge, expires_at, used_at FROM login_tokens WHERE token_hash = ?1",
  ).bind(await sha256Base64URL(token)).first();
  if (!row || row.used_at !== null || Number(row.expires_at) <= time) return expired();
  // A browser sign-in only means something on the web app's origin (the
  // cookie is host-only there). Send it there, unspent, to click again.
  if (!isAppReturn(row.return_url) && !isAppHost(url, env)) {
    return reply.redirect(`${appOrigin(env)}/auth/link?t=${token}`, 303);
  }
  const used = await env.DB.prepare(
    "UPDATE login_tokens SET used_at = ?2 WHERE id = ?1 AND used_at IS NULL",
  ).bind(row.id, time).run();
  if (changes(used) !== 1) return expired();

  if (isAppReturn(row.return_url)) {
    const grant = randomToken();
    await env.DB.prepare(
      "UPDATE login_tokens SET grant_hash = ?2, grant_expires_at = ?3 WHERE id = ?1",
    ).bind(row.id, await sha256Base64URL(grant), time + GRANT_TTL_SECONDS).run();
    const target = `${row.return_url}${row.return_url.includes("?") ? "&" : "?"}grant=${grant}`;
    return reply.redirect(target, 303);
  }
  const account = await findOrCreateAccount(env, row.email);
  const session = await createSession(env, account.id, null);
  const cookie = sessionCookie(session.token);
  return reply.redirect(row.return_url || `${webAppBase(env, url)}/`, 303, { "Set-Cookie": cookie });
}

function sessionToken(request, env, url) {
  const authorization = request.headers.get("authorization") ?? "";
  if (authorization.startsWith("Bearer ")) return { token: authorization.slice(7), viaCookie: false };
  const cookie = request.headers.get("cookie") ?? "";
  const match = cookie.match(new RegExp(`(?:^|;\\s*)${SESSION_COOKIE}=([A-Za-z0-9_-]{43})`));
  // Only the web app's origin uses cookies; elsewhere (meetmouse.com, where
  // the share pages live) a stray one is ignored.
  if (!match || !isAppHost(url, env)) return null;
  // A cookie rides along on cross-site requests; only same-origin writes count.
  if (request.method !== "GET" && request.headers.get("origin") !== url.origin) return null;
  return { token: match[1], viaCookie: true };
}

/// The signed-in account for this request, or null.
export async function authenticate(request, env, url) {
  const found = sessionToken(request, env, url);
  if (!found || !/^[A-Za-z0-9_-]{43}$/.test(found.token)) return null;
  const tokenHash = await sha256Base64URL(found.token);
  const time = now();
  const row = await env.DB.prepare(
    `SELECT s.token_hash, s.account_id, s.device_id, s.expires_at, s.last_used_at, a.email
     FROM sessions s JOIN accounts a ON a.id = s.account_id WHERE s.token_hash = ?1`,
  ).bind(tokenHash).first();
  if (!row || Number(row.expires_at) <= time) return null;
  // Touch at most hourly to keep D1 writes off the hot path.
  if (time - Number(row.last_used_at) > 3600) {
    await env.DB.prepare("UPDATE sessions SET last_used_at = ?2 WHERE token_hash = ?1").bind(tokenHash, time).run();
    if (row.device_id) {
      await env.DB.prepare("UPDATE devices SET last_seen = ?2 WHERE id = ?1").bind(row.device_id, time).run();
    }
  }
  return { accountID: row.account_id, email: row.email, tokenHash, deviceID: row.device_id };
}

/// The subscription row Sync is judged by: the Stripe one, or a free year
/// for a member of a team from before Sync (entitlement.js).
export async function accountSubscription(env, accountID, time = now()) {
  const subscription = await env.DB.prepare(
    `SELECT stripe_subscription_id, plan, status, current_period_end, cancel_at_period_end,
       past_due_since, founder, lapsed_at
     FROM subscriptions WHERE account_id = ?1`,
  ).bind(accountID).first();
  const grant = await env.DB.prepare("SELECT until FROM sync_grants WHERE account_id = ?1")
    .bind(accountID).first();
  return { subscription, grant, effective: effectiveSubscription(subscription, grant, time, env) };
}

async function me(request, env, url, reply) {
  const account = await authenticate(request, env, url);
  if (!account) return reply.error("Sign in required.", 401);
  const time = now();
  const { subscription: stripeRow, grant, effective: subscription } = await accountSubscription(env, account.accountID, time);
  const apps = await env.DB.prepare(
    "SELECT DISTINCT app FROM devices WHERE account_id = ?1 AND app != 'web' ORDER BY app",
  ).bind(account.accountID).all();
  const state = entitlement(subscription, time, env);
  const access = syncAccess(subscription, time, env);
  const lapsed = state.entitled ? null : lapsedAt(subscription, env);
  return reply.json({
    email: account.email,
    entitled: state.entitled,
    plan: subscription?.plan ?? null,
    status: subscription?.status ?? "none",
    renews_at: state.renewsAt,
    cancel_at_period_end: Boolean(subscription?.cancel_at_period_end),
    founder: Boolean(subscription?.founder),
    apps: (apps.results ?? []).map(row => row.app),
    // One free trial per account (billing.js checkout): the paywall only
    // promises one when Checkout will give it.
    trial_available: !stripeRow?.stripe_subscription_id,
    // A free year of Sync for a member of a team from before Sync.
    comp_until: grant ? Number(grant.until) : null,
    // Synced items stay readable for 30 days after Sync lapses (web app).
    sync: {
      read: access.read,
      write: access.write,
      read_until: access.read && lapsed !== null ? lapsed + READ_AFTER_LAPSE_DAYS * 24 * 60 * 60 : null,
    },
  });
}

async function logout(request, env, url, reply) {
  const account = await authenticate(request, env, url);
  if (account) {
    await env.DB.prepare("DELETE FROM sessions WHERE token_hash = ?1").bind(account.tokenHash).run();
    if (account.deviceID) await env.DB.prepare("DELETE FROM devices WHERE id = ?1").bind(account.deviceID).run();
  }
  return reply.empty({ "Set-Cookie": `${SESSION_COOKIE}=; Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=0` });
}

/// Returns a Response for an account route, or null.
export async function handleAccounts(request, env, url, reply) {
  const { pathname } = url;
  const method = request.method;
  if (pathname === "/api/auth/start" && method === "POST") return startSignIn(request, env, url, reply);
  if (pathname === "/api/auth/verify" && method === "POST") return verifyCode(request, env, url, reply);
  if (pathname === "/api/auth/exchange" && method === "POST") return exchangeGrant(request, env, reply);
  if (pathname === "/api/auth/logout" && method === "POST") return logout(request, env, url, reply);
  if (pathname === "/api/me" && method === "GET") return me(request, env, url, reply);
  if (pathname === "/auth/link" && method === "GET") return reply.html(linkPage(url.searchParams.get("t")));
  if (pathname === "/auth/link" && method === "POST") return redeemLink(request, env, url, reply);
  return null;
}

/// Daily: drop expired sign-in rows and sessions.
export async function sweepExpiredAuth(env, time) {
  await env.DB.prepare("DELETE FROM login_tokens WHERE expires_at <= ?1 AND (grant_expires_at IS NULL OR grant_expires_at <= ?1)")
    .bind(time - 24 * 3600).run();
  await env.DB.prepare("DELETE FROM sessions WHERE expires_at <= ?1").bind(time).run();
}
