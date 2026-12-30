// Mouse+Rhino Sync billing: Stripe Checkout, the Billing Portal, and the
// webhook that keeps `subscriptions` current. Stripe is the source of truth;
// D1 holds the last state a signed webhook told us.
//
// Config (see README "Sync accounts"): STRIPE_SECRET_KEY, STRIPE_WEBHOOK_SECRET,
// STRIPE_PRICE_MONTHLY, STRIPE_PRICE_ANNUAL, optional STRIPE_FOUNDER_PROMO_ID.
// Live keys (sk_live_/rk_live_) are refused unless STRIPE_LIVE = "true".
import { authenticate, page, readJSON, webAppBase } from "./accounts.js";
import { entitlement, LIVE_STATUSES, nextLapsedAt } from "./entitlement.js";

export const TRIAL_DAYS = 30;
export const SIGNATURE_TOLERANCE_SECONDS = 300;
const STRIPE_API = "https://api.stripe.com/v1";

const now = () => Math.floor(Date.now() / 1000);

export class StripeNotConfigured extends Error {}

function stripeKey(env) {
  const key = env.STRIPE_SECRET_KEY ?? "";
  if (!key) throw new StripeNotConfigured("STRIPE_SECRET_KEY is not set");
  if (/^(sk|rk)_live_/.test(key) && env.STRIPE_LIVE !== "true") {
    throw new StripeNotConfigured("Live Stripe key refused (set STRIPE_LIVE=true to allow)");
  }
  return key;
}

export async function stripe(env, method, path, params, { idempotencyKey } = {}) {
  const key = stripeKey(env);
  const encoded = params ? new URLSearchParams(params).toString() : "";
  const body = method === "GET" || !encoded ? undefined : encoded;
  const query = method === "GET" && encoded ? `?${encoded}` : "";
  const reply = await fetch(`${STRIPE_API}${path}${query}`, {
    method,
    headers: {
      Authorization: `Bearer ${key}`,
      ...(body ? { "Content-Type": "application/x-www-form-urlencoded" } : {}),
      ...(idempotencyKey ? { "Idempotency-Key": idempotencyKey } : {}),
    },
    body,
  });
  const data = await reply.json().catch(() => ({}));
  if (!reply.ok) throw new Error(`Stripe ${method} ${path} failed: ${reply.status} ${data?.error?.code ?? ""}`);
  return data;
}

// ---- Webhook signature ------------------------------------------------------

function hex(bytes) {
  return [...new Uint8Array(bytes)].map(byte => byte.toString(16).padStart(2, "0")).join("");
}

export async function stripeSignature(secret, timestamp, payload) {
  const key = await crypto.subtle.importKey(
    "raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"],
  );
  return hex(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(`${timestamp}.${payload}`)));
}

function constantTimeEqual(left, right) {
  if (left.length !== right.length) return false;
  let difference = 0;
  for (let index = 0; index < left.length; index += 1) difference |= left.charCodeAt(index) ^ right.charCodeAt(index);
  return difference === 0;
}

/// Stripe-Signature: "t=<unix>,v1=<hex>[,v1=...]". True when any v1 matches
/// and the timestamp is within the tolerance.
export async function verifyStripeSignature(payload, header, secret, time = now()) {
  if (!header || !secret) return false;
  let timestamp = null;
  const signatures = [];
  for (const part of header.split(",")) {
    const [name, value] = part.split("=", 2);
    if (name === "t") timestamp = value;
    if (name === "v1" && value) signatures.push(value);
  }
  if (!timestamp || !/^\d+$/.test(timestamp) || signatures.length === 0) return false;
  if (Math.abs(time - Number(timestamp)) > SIGNATURE_TOLERANCE_SECONDS) return false;
  const expected = await stripeSignature(secret, timestamp, payload);
  return signatures.some(signature => constantTimeEqual(signature, expected));
}

// ---- Subscription state -----------------------------------------------------

function planFor(env, subscription) {
  const price = subscription.items?.data?.[0]?.price;
  if (price?.id && price.id === env.STRIPE_PRICE_MONTHLY) return "monthly";
  if (price?.id && price.id === env.STRIPE_PRICE_ANNUAL) return "annual";
  if (price?.recurring?.interval === "year") return "annual";
  if (price?.recurring?.interval === "month") return "monthly";
  return null;
}

function periodEnd(subscription) {
  // Newer API versions moved current_period_end onto the subscription item.
  return subscription.current_period_end ?? subscription.items?.data?.[0]?.current_period_end ?? null;
}

// Statuses where a new Checkout would make a second subscription: send the
// person to the Portal instead. "incomplete" is a first payment still in
// progress (e.g. 3-D Secure), which becomes active or expires on its own.
const BLOCKS_CHECKOUT = new Set([...LIVE_STATUSES, "incomplete"]);
const idOf = value => (typeof value === "string" ? value : value?.id ?? null);

async function accountForSubscription(env, subscription) {
  const fromMetadata = subscription.metadata?.account_id;
  if (fromMetadata) {
    const account = await env.DB.prepare("SELECT id FROM accounts WHERE id = ?1").bind(fromMetadata).first();
    if (account) return account.id;
  }
  const row = await env.DB.prepare(
    "SELECT account_id FROM subscriptions WHERE stripe_subscription_id = ?1 OR stripe_customer_id = ?2",
  ).bind(subscription.id, idOf(subscription.customer)).first();
  return row?.account_id ?? null;
}

export async function applySubscription(env, subscription, eventCreated, { fresh = false } = {}) {
  const accountID = await accountForSubscription(env, subscription);
  if (!accountID) return "unknown-account";
  const existing = await env.DB.prepare(
    "SELECT stripe_subscription_id, status, past_due_since, lapsed_at, event_created_at FROM subscriptions WHERE account_id = ?1",
  ).bind(accountID).first();
  // Events can arrive out of order, and several can share one `created`
  // second, so the guard alone can't order them. Callers pass the state
  // re-fetched from Stripe (fresh = true), which is current whatever the
  // order; the guard only stops an older event's payload from winning.
  if (!fresh && existing?.stripe_subscription_id === subscription.id
      && Number(existing.event_created_at) >= eventCreated) {
    return "stale";
  }
  const storedEventAt = Math.max(eventCreated,
    existing?.stripe_subscription_id === subscription.id ? Number(existing.event_created_at ?? 0) : 0);
  // A late event about an old, ended subscription must not replace a live one.
  if (existing?.stripe_subscription_id && existing.stripe_subscription_id !== subscription.id
      && LIVE_STATUSES.has(existing.status) && !LIVE_STATUSES.has(subscription.status)) {
    return "superseded";
  }
  const pastDueSince = subscription.status === "past_due"
    ? (existing?.stripe_subscription_id === subscription.id && existing.past_due_since !== null
      ? Number(existing.past_due_since) : eventCreated)
    : null;
  const lapsed = nextLapsedAt(existing, subscription.status, eventCreated, env);
  await env.DB.prepare(
    `INSERT INTO subscriptions (account_id, stripe_customer_id, stripe_subscription_id, plan, status,
       current_period_end, cancel_at_period_end, past_due_since, founder, event_created_at, updated_at, lapsed_at)
     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)
     ON CONFLICT (account_id) DO UPDATE SET
       stripe_customer_id = excluded.stripe_customer_id,
       stripe_subscription_id = excluded.stripe_subscription_id,
       plan = excluded.plan, status = excluded.status,
       current_period_end = excluded.current_period_end,
       cancel_at_period_end = excluded.cancel_at_period_end,
       past_due_since = excluded.past_due_since, founder = excluded.founder,
       event_created_at = excluded.event_created_at, updated_at = excluded.updated_at,
       lapsed_at = excluded.lapsed_at`,
  ).bind(accountID, idOf(subscription.customer), subscription.id, planFor(env, subscription),
    subscription.status, periodEnd(subscription), subscription.cancel_at_period_end ? 1 : 0,
    pastDueSince, subscription.metadata?.founder === "1" ? 1 : 0, storedEventAt, now(), lapsed).run();
  return "applied";
}

async function checkoutCompleted(env, session, eventCreated) {
  if (session.mode !== "subscription" || !session.subscription) return "ignored";
  const accountID = session.client_reference_id ?? session.metadata?.account_id;
  const account = accountID
    ? await env.DB.prepare("SELECT id FROM accounts WHERE id = ?1").bind(accountID).first() : null;
  if (!account) return "unknown-account";
  // Link the Stripe customer first so later events find the account even
  // without metadata, then pull the subscription's current state.
  await env.DB.prepare(
    `INSERT INTO subscriptions (account_id, stripe_customer_id, status, updated_at)
     VALUES (?1, ?2, 'incomplete', ?3)
     ON CONFLICT (account_id) DO UPDATE SET stripe_customer_id = excluded.stripe_customer_id`,
  ).bind(account.id, idOf(session.customer), now()).run();
  const subscription = await fetchSubscription(env, idOf(session.subscription));
  subscription.metadata = { account_id: account.id, ...subscription.metadata };
  const result = await applySubscription(env, subscription, eventCreated, { fresh: true });
  if (result === "applied") await cancelOtherSubscriptions(env, idOf(session.customer), subscription.id);
  return result;
}

const fetchSubscription = (env, id) => stripe(env, "GET", `/subscriptions/${encodeURIComponent(id)}`);

// Two Checkouts finished close together (two Macs, two tabs) would bill the
// customer twice. The one just completed wins; any other live subscription
// on the same customer is canceled now, prorated.
async function cancelOtherSubscriptions(env, customerID, keepID) {
  if (!customerID) return;
  const list = await stripe(env, "GET", "/subscriptions", { customer: customerID, status: "all", limit: "20" });
  for (const other of list.data ?? []) {
    if (other.id === keepID || !BLOCKS_CHECKOUT.has(other.status)) continue;
    await stripe(env, "DELETE", `/subscriptions/${encodeURIComponent(other.id)}`, { prorate: "true" },
      { idempotencyKey: `cancel-duplicate-${other.id}` });
  }
}

// Subscription and invoice events: apply Stripe's current state, not the
// event payload, so out-of-order and same-second events can't regress it.
async function refreshSubscription(env, subscriptionID, eventCreated) {
  if (!subscriptionID) return "ignored";
  return applySubscription(env, await fetchSubscription(env, subscriptionID), eventCreated, { fresh: true });
}

export async function handleStripeEvent(env, event) {
  const object = event.data?.object ?? {};
  const created = Number(event.created ?? now());
  switch (event.type) {
    case "checkout.session.completed": return checkoutCompleted(env, object, created);
    case "customer.subscription.created":
    case "customer.subscription.updated":
    case "customer.subscription.deleted": return refreshSubscription(env, object.id, created);
    case "invoice.payment_failed":
      return refreshSubscription(env, idOf(object.subscription)
        ?? idOf(object.parent?.subscription_details?.subscription), created);
    default: return "ignored";
  }
}

async function webhook(request, env, reply) {
  if (!env.STRIPE_WEBHOOK_SECRET) return reply.error("Billing isn't set up yet.", 503);
  const payload = await request.text();
  if (payload.length > 512 * 1024) return reply.error("Request is too large.", 413);
  if (!await verifyStripeSignature(payload, request.headers.get("stripe-signature"), env.STRIPE_WEBHOOK_SECRET)) {
    return reply.error("Invalid signature.", 400);
  }
  let event;
  try {
    event = JSON.parse(payload);
  } catch {
    return reply.error("Invalid JSON.", 400);
  }
  if (typeof event?.id !== "string" || typeof event.type !== "string") return reply.error("Invalid event.", 400);
  const seen = await env.DB.prepare("SELECT id FROM stripe_events WHERE id = ?1").bind(event.id).first();
  if (seen) return reply.json({ received: true, duplicate: true });
  // Record the event only after it applied, so a failure (500) is retried by Stripe.
  const result = await handleStripeEvent(env, event);
  await env.DB.prepare("INSERT OR IGNORE INTO stripe_events (id, type, received_at) VALUES (?1, ?2, ?3)")
    .bind(event.id, event.type, now()).run();
  return reply.json({ received: true, result });
}

// ---- Checkout and portal ----------------------------------------------------

// TODO(founder proof): the $3/mo founders' price is for people who bought the
// $20 unlock or an AppSumo code. Nothing server-side can check that today
// (unlocks are verified on the Mac). Until a proof exists (e.g. the app sends
// its signed unlock receipt, or AppSumo codes move to this Worker), only
// addresses in the FOUNDER_EMAILS secret (comma-separated; `wrangler secret
// put FOUNDER_EMAILS`, never a [vars] entry: this repo is public) qualify.
export function founderEligible(env, email) {
  const list = (env.FOUNDER_EMAILS ?? "").split(",").map(value => value.trim().toLowerCase()).filter(Boolean);
  return list.includes(email.toLowerCase());
}

function baseURL(env, url) {
  return env.PUBLIC_BASE_URL ?? url.origin;
}

/// Where Stripe sends the person back: the web app comes back to itself
/// (app.meetmouse.com; `?checkout=done` makes it wait for the webhook), the
/// Macs get a "go back to the app" page and poll /api/me.
function returnURLs(env, url, returnTo) {
  if (returnTo === "web") {
    const app = webAppBase(env, url);
    return { success: `${app}/?checkout=done`, cancel: `${app}/`, portal: `${app}/` };
  }
  const base = baseURL(env, url);
  return { success: `${base}/billing/done`, cancel: `${base}/billing/canceled`, portal: `${base}/billing/done` };
}

async function checkout(request, env, url, reply) {
  const account = await authenticate(request, env, url);
  if (!account) return reply.error("Sign in required.", 401);
  const { body, failure } = await readJSON(request, reply, { allowEmpty: true });
  if (failure) return failure;
  const plan = body.plan ?? "monthly";
  const price = plan === "annual" ? env.STRIPE_PRICE_ANNUAL : plan === "monthly" ? env.STRIPE_PRICE_MONTHLY : null;
  if (plan !== "monthly" && plan !== "annual") return reply.error("Plan must be monthly or annual.", 400);
  if (!price) return reply.error("Billing isn't set up yet.", 503);
  const back = returnURLs(env, url, body.returnTo);

  const existing = await env.DB.prepare(
    "SELECT stripe_customer_id, stripe_subscription_id, status, current_period_end, past_due_since FROM subscriptions WHERE account_id = ?1",
  ).bind(account.accountID).first();
  // Any subscription Stripe may still bill (or is about to) means a second
  // Checkout would double-charge: hand back the Portal instead.
  if ((existing?.stripe_subscription_id && BLOCKS_CHECKOUT.has(existing.status))
      || entitlement(existing, now(), env).entitled) {
    if (!existing?.stripe_customer_id) return reply.error("You already have Sync.", 409);
    const portalSession = await stripe(env, "POST", "/billing_portal/sessions", {
      customer: existing.stripe_customer_id, return_url: back.portal,
    });
    return reply.json({ url: portalSession.url, portal: true, error: "You already have Sync. Manage it here." }, 409);
  }
  const founder = body.founder === true;
  if (founder && !founderEligible(env, account.email)) {
    return reply.error("The founders' price is for people who bought MeetMouse or Rhino before Sync.", 403);
  }
  if (founder && !env.STRIPE_FOUNDER_PROMO_ID) return reply.error("The founders' price isn't set up yet.", 503);

  const params = {
    mode: "subscription",
    "line_items[0][price]": price,
    "line_items[0][quantity]": "1",
    // No card to start a trial. Without a trial something is due today, so
    // Stripe still asks for one.
    payment_method_collection: "if_required",
    client_reference_id: account.accountID,
    "metadata[account_id]": account.accountID,
    "subscription_data[metadata][account_id]": account.accountID,
    success_url: back.success,
    cancel_url: back.cancel,
  };
  // One free trial per account: someone who already had a subscription pays from day one.
  // A trial that ends with no card on file is canceled, never billed: the
  // webhook then stops uploads and starts the 30-day read window.
  if (!existing?.stripe_subscription_id) {
    params["subscription_data[trial_period_days]"] = String(TRIAL_DAYS);
    params["subscription_data[trial_settings][end_behavior][missing_payment_method]"] = "cancel";
  }
  if (existing?.stripe_customer_id) params.customer = existing.stripe_customer_id;
  else params.customer_email = account.email;
  if (founder) {
    params["discounts[0][promotion_code]"] = env.STRIPE_FOUNDER_PROMO_ID;
    params["metadata[founder]"] = "1";
    params["subscription_data[metadata][founder]"] = "1";
  }
  // Same account + same request within 10 minutes = same Checkout Session, so
  // a double click or a retry from two Macs can't open two subscriptions.
  const bucket = Math.floor(now() / 600);
  const session = await stripe(env, "POST", "/checkout/sessions", params,
    { idempotencyKey: `checkout-${account.accountID}-${plan}-${founder ? "f" : "s"}-${bucket}` });
  return reply.json({ url: session.url });
}

async function portal(request, env, url, reply) {
  const account = await authenticate(request, env, url);
  if (!account) return reply.error("Sign in required.", 401);
  const row = await env.DB.prepare("SELECT stripe_customer_id FROM subscriptions WHERE account_id = ?1")
    .bind(account.accountID).first();
  if (!row?.stripe_customer_id) return reply.error("No billing account yet. Start Sync first.", 404);
  const { body, failure } = await readJSON(request, reply, { allowEmpty: true });
  if (failure) return failure;
  const session = await stripe(env, "POST", "/billing_portal/sessions", {
    customer: row.stripe_customer_id,
    return_url: returnURLs(env, url, body.returnTo).portal,
  });
  return reply.json({ url: session.url });
}

/// Returns a Response for a billing route, or null.
export async function handleBilling(request, env, url, reply) {
  const { pathname } = url;
  const method = request.method;
  try {
    if (pathname === "/api/stripe/webhook" && method === "POST") return await webhook(request, env, reply);
    if (pathname === "/api/billing/checkout" && method === "POST") return await checkout(request, env, url, reply);
    if (pathname === "/api/billing/portal" && method === "POST") return await portal(request, env, url, reply);
  } catch (cause) {
    if (cause instanceof StripeNotConfigured) return reply.error("Billing isn't set up yet.", 503);
    throw cause;
  }
  if (pathname === "/billing/done" && method === "GET") {
    return reply.html(page("Sync", "<h1>You're all set</h1><p>Go back to MeetMouse or Rhino. Sync turns on in a few seconds.</p>"));
  }
  if (pathname === "/billing/canceled" && method === "GET") {
    return reply.html(page("Sync", "<h1>No charge made</h1><p>You can start Sync any time from the app's Sync tab.</p>"));
  }
  return null;
}
