import assert from "node:assert/strict";
import { createHmac } from "node:crypto";
import test from "node:test";
import { loadWorker, makeEnv } from "./harness.mjs";
import { verifyStripeSignature } from "../src/billing.js";

const worker = await loadWorker();
const WEBHOOK_SECRET = "whsec_test_fixture_secret";
const DAY = 86400;

// Signed exactly the way Stripe does: HMAC-SHA256("<t>.<payload>") in hex.
function sign(payload, timestamp = Math.floor(Date.now() / 1000), secret = WEBHOOK_SECRET) {
  const v1 = createHmac("sha256", secret).update(`${timestamp}.${payload}`).digest("hex");
  return `t=${timestamp},v1=${v1}`;
}

let eventCounter = 0;
function event(type, object, created = Math.floor(Date.now() / 1000)) {
  eventCounter += 1;
  return { id: `evt_test_${eventCounter}`, object: "event", type, created, data: { object } };
}

function subscription(accountID, overrides = {}) {
  const periodEnd = Math.floor(Date.now() / 1000) + 14 * DAY;
  return {
    id: "sub_test_1",
    object: "subscription",
    customer: "cus_test_1",
    status: "trialing",
    cancel_at_period_end: false,
    metadata: { account_id: accountID },
    items: { data: [{ current_period_end: periodEnd, price: { id: "price_test_monthly", recurring: { interval: "month" } } }] },
    ...overrides,
  };
}

function fixture(t, extra = {}) {
  const { db, env } = makeEnv();
  Object.assign(env, {
    EMAIL_PROVIDER: "test",
    PUBLIC_BASE_URL: "https://meetmouse.com",
    STRIPE_SECRET_KEY: "sk_test_fixture",
    STRIPE_WEBHOOK_SECRET: WEBHOOK_SECRET,
    STRIPE_PRICE_MONTHLY: "price_test_monthly",
    STRIPE_PRICE_ANNUAL: "price_test_annual",
    ...extra,
  });
  t.after(() => db.close());

  // Stub the Stripe API; record every call.
  const stripeCalls = [];
  const stripeObjects = {};
  const realFetch = globalThis.fetch;
  globalThis.fetch = async (input, init = {}) => {
    const url = String(input);
    assert.ok(url.startsWith("https://api.stripe.com/v1/"), `unexpected fetch ${url}`);
    const path = url.slice("https://api.stripe.com/v1".length);
    const params = Object.fromEntries(new URLSearchParams(init.body ?? ""));
    stripeCalls.push({ method: init.method, path, params, auth: init.headers.Authorization });
    let body;
    if (path === "/checkout/sessions") body = { id: "cs_test_1", url: "https://checkout.stripe.com/c/pay/cs_test_1" };
    else if (path === "/billing_portal/sessions") body = { id: "bps_test_1", url: "https://billing.stripe.com/p/session/test_1" };
    else if (stripeObjects[path]) body = stripeObjects[path];
    else return new Response(JSON.stringify({ error: { code: "resource_missing" } }), { status: 404 });
    return new Response(JSON.stringify(body), { status: 200 });
  };
  t.after(() => { globalThis.fetch = realFetch; });

  const req = (path, { method = "GET", body, headers = {}, session } = {}) =>
    worker.fetch(new Request("https://meetmouse.com" + path, {
      method,
      headers: { ...(session ? { Authorization: "Bearer " + session } : {}), ...headers },
      body: body === undefined ? undefined : typeof body === "string" ? body : JSON.stringify(body),
    }), env);
  const signIn = async (email = "pat@example.com") => {
    await req("/api/auth/start", { method: "POST", body: { email, app: "meetmouse" } });
    const code = env.SENT_EMAILS.at(-1).subject.slice(0, 6);
    const reply = await req("/api/auth/verify", {
      method: "POST", body: { email, code, device: { app: "meetmouse", name: "Mac" } },
    });
    const { session } = await reply.json();
    const { id } = db.prepare("SELECT id FROM accounts WHERE email = ?").get(email);
    return { session, accountID: id };
  };
  const deliver = (evt, { signature, raw } = {}) => {
    const payload = raw ?? JSON.stringify(evt);
    return req("/api/stripe/webhook", {
      method: "POST", body: payload, headers: { "Stripe-Signature": signature ?? sign(payload) },
    });
  };
  const me = async session => (await req("/api/me", { session })).json();
  return { db, env, req, signIn, deliver, me, stripeCalls, stripeObjects };
}

test("signature check: right secret and fresh timestamp only", async () => {
  const payload = '{"id":"evt_1"}';
  const time = 1_800_000_000;
  assert.equal(await verifyStripeSignature(payload, sign(payload, time), WEBHOOK_SECRET, time), true);
  assert.equal(await verifyStripeSignature(payload, sign(payload, time, "whsec_other"), WEBHOOK_SECRET, time), false);
  assert.equal(await verifyStripeSignature(payload + " ", sign(payload, time), WEBHOOK_SECRET, time), false);
  assert.equal(await verifyStripeSignature(payload, sign(payload, time - 301), WEBHOOK_SECRET, time), false);
  assert.equal(await verifyStripeSignature(payload, `t=${time}`, WEBHOOK_SECRET, time), false);
  assert.equal(await verifyStripeSignature(payload, null, WEBHOOK_SECRET, time), false);
  // Stripe sends several v1 values while a secret is being rolled.
  const both = `${sign(payload, time, "whsec_old")},v1=${sign(payload, time).split("v1=")[1]}`;
  assert.equal(await verifyStripeSignature(payload, both, WEBHOOK_SECRET, time), true);
});

test("webhook rejects unsigned, forged and stale deliveries", async t => {
  const { deliver, signIn, db } = fixture(t);
  const { accountID } = await signIn();
  const evt = event("customer.subscription.updated", subscription(accountID, { status: "active" }));
  assert.equal((await deliver(evt, { signature: "" })).status, 400);
  assert.equal((await deliver(evt, { signature: sign(JSON.stringify(evt), undefined, "whsec_forged") })).status, 400);
  assert.equal((await deliver(evt, { signature: sign(JSON.stringify(evt), Math.floor(Date.now() / 1000) - 3600) })).status, 400);
  assert.equal(db.prepare("SELECT count(*) AS n FROM subscriptions").get().n, 0);
});

test("checkout: 14-day trial, card required, account linked; then the webhook entitles both apps", async t => {
  const { req, signIn, deliver, me, stripeCalls, stripeObjects } = fixture(t);
  const { session, accountID } = await signIn();
  const checkout = await req("/api/billing/checkout", { method: "POST", session, body: { plan: "annual" } });
  assert.equal(checkout.status, 200);
  assert.equal((await checkout.json()).url, "https://checkout.stripe.com/c/pay/cs_test_1");
  const { params, auth } = stripeCalls.at(-1);
  assert.equal(auth, "Bearer sk_test_fixture");
  assert.equal(params.mode, "subscription");
  assert.equal(params["line_items[0][price]"], "price_test_annual");
  assert.equal(params["subscription_data[trial_period_days]"], "14");
  assert.equal(params.payment_method_collection, "always");
  assert.equal(params.client_reference_id, accountID);
  assert.equal(params["subscription_data[metadata][account_id]"], accountID);
  assert.equal(params.customer_email, "pat@example.com");
  assert.equal(params["discounts[0][promotion_code]"], undefined);

  assert.equal((await me(session)).entitled, false);
  stripeObjects["/subscriptions/sub_test_1"] = subscription(accountID, {
    items: { data: [{ current_period_end: Math.floor(Date.now() / 1000) + 14 * DAY,
      price: { id: "price_test_annual", recurring: { interval: "year" } } }] },
  });
  const completed = event("checkout.session.completed", {
    id: "cs_test_1", object: "checkout.session", mode: "subscription",
    client_reference_id: accountID, customer: "cus_test_1", subscription: "sub_test_1",
  });
  const reply = await deliver(completed);
  assert.equal(reply.status, 200);
  assert.equal((await reply.json()).result, "applied");
  const state = await me(session);
  assert.equal(state.entitled, true);
  assert.equal(state.status, "trialing");
  assert.equal(state.plan, "annual");
  assert.ok(state.renews_at > Date.now() / 1000);

  // Duplicate delivery is acknowledged and not re-applied.
  const again = await deliver(completed);
  assert.equal((await again.json()).duplicate, true);

  // Already subscribed: no second checkout.
  assert.equal((await req("/api/billing/checkout", { method: "POST", session, body: { plan: "monthly" } })).status, 409);

  // Portal uses the stored customer.
  const portal = await req("/api/billing/portal", { method: "POST", session });
  assert.equal((await portal.json()).url, "https://billing.stripe.com/p/session/test_1");
  assert.equal(stripeCalls.at(-1).params.customer, "cus_test_1");
});

test("subscription updates, payment failure grace, cancel, and out-of-order events", async t => {
  const { signIn, deliver, me, db } = fixture(t);
  const { session, accountID } = await signIn();
  const base = Math.floor(Date.now() / 1000);

  await deliver(event("customer.subscription.created", subscription(accountID), base - 100));
  assert.equal((await me(session)).status, "trialing");
  await deliver(event("customer.subscription.updated", subscription(accountID, { status: "active" }), base - 50));
  const active = await me(session);
  assert.equal(active.entitled, true);
  assert.equal(active.plan, "monthly");

  // An older event arriving late doesn't roll the state back.
  const stale = await deliver(event("customer.subscription.updated", subscription(accountID, { status: "trialing" }), base - 90));
  assert.equal((await stale.json()).result, "stale");
  assert.equal((await me(session)).status, "active");

  // Card fails: past_due, still entitled during grace.
  await deliver(event("invoice.payment_failed", {
    id: "in_test_1", object: "invoice", customer: "cus_test_1",
    parent: { subscription_details: { subscription: "sub_test_1" } },
  }, base - 40));
  let state = await me(session);
  assert.equal(state.status, "past_due");
  assert.equal(state.entitled, true);
  // Four days later, grace (3 days) is over.
  db.prepare("UPDATE subscriptions SET past_due_since = past_due_since - ?").run(4 * DAY);
  state = await me(session);
  assert.equal(state.entitled, false);

  // Paid again: Stripe sends subscription.updated → active, grace cleared.
  await deliver(event("customer.subscription.updated", subscription(accountID, { status: "active" }), base - 30));
  assert.equal((await me(session)).entitled, true);
  assert.equal(db.prepare("SELECT past_due_since FROM subscriptions").get().past_due_since, null);

  // Cancel at period end keeps access until the end; deleted ends it.
  await deliver(event("customer.subscription.updated",
    subscription(accountID, { status: "active", cancel_at_period_end: true }), base - 20));
  state = await me(session);
  assert.equal(state.entitled, true);
  assert.equal(state.cancel_at_period_end, true);
  await deliver(event("customer.subscription.deleted", subscription(accountID, { status: "canceled" }), base - 10));
  state = await me(session);
  assert.equal(state.entitled, false);
  assert.equal(state.status, "canceled");
});

test("resubscribe: no second trial, same customer, and a late event about the old subscription is ignored", async t => {
  const { req, signIn, deliver, me, stripeCalls } = fixture(t);
  const { session, accountID } = await signIn();
  const base = Math.floor(Date.now() / 1000);
  await deliver(event("customer.subscription.deleted", subscription(accountID, { status: "canceled" }), base - 100));
  await req("/api/billing/checkout", { method: "POST", session, body: { plan: "monthly" } });
  const { params } = stripeCalls.at(-1);
  assert.equal(params["subscription_data[trial_period_days]"], undefined);
  assert.equal(params.customer, "cus_test_1");
  assert.equal(params.customer_email, undefined);

  await deliver(event("customer.subscription.created",
    subscription(accountID, { id: "sub_test_2", status: "active" }), base - 50));
  assert.equal((await me(session)).entitled, true);
  const late = await deliver(event("customer.subscription.updated",
    subscription(accountID, { status: "canceled" }), base - 10));
  assert.equal((await late.json()).result, "superseded");
  assert.equal((await me(session)).entitled, true);
});

test("events for unknown accounts are acknowledged without writing", async t => {
  const { deliver, db } = fixture(t);
  const reply = await deliver(event("customer.subscription.updated",
    subscription("no-such-account", { customer: "cus_unknown", id: "sub_unknown" })));
  assert.equal(reply.status, 200);
  assert.equal((await reply.json()).result, "unknown-account");
  assert.equal(db.prepare("SELECT count(*) AS n FROM subscriptions").get().n, 0);
});

test("founder price: only listed addresses, and it applies the promotion code", async t => {
  const { req, signIn, deliver, me, stripeCalls } = fixture(t, {
    FOUNDER_EMAILS: "pat@example.com", STRIPE_FOUNDER_PROMO_ID: "promo_test_founder",
  });
  const pat = await signIn("pat@example.com");
  const sam = await signIn("sam@example.com");
  assert.equal((await req("/api/billing/checkout", { method: "POST", session: sam.session, body: { founder: true } })).status, 403);
  const ok = await req("/api/billing/checkout", { method: "POST", session: pat.session, body: { founder: true } });
  assert.equal(ok.status, 200);
  const { params } = stripeCalls.at(-1);
  assert.equal(params["discounts[0][promotion_code]"], "promo_test_founder");
  assert.equal(params["subscription_data[metadata][founder]"], "1");
  await deliver(event("customer.subscription.created",
    subscription(pat.accountID, { metadata: { account_id: pat.accountID, founder: "1" } })));
  assert.equal((await me(pat.session)).founder, true);
});

test("billing fails closed: no keys, live keys, no session", async t => {
  const missing = fixture(t, { STRIPE_SECRET_KEY: undefined });
  const a = await missing.signIn();
  assert.equal((await missing.req("/api/billing/checkout", { method: "POST", session: a.session, body: {} })).status, 503);
  assert.equal(missing.stripeCalls.length, 0);

  const live = fixture(t, { STRIPE_SECRET_KEY: "sk_live_should_never_be_used" });
  const b = await live.signIn();
  assert.equal((await live.req("/api/billing/checkout", { method: "POST", session: b.session, body: {} })).status, 503);
  assert.equal(live.stripeCalls.length, 0);

  assert.equal((await live.req("/api/billing/checkout", { method: "POST", body: {} })).status, 401);
  assert.equal((await live.req("/api/billing/portal", { method: "POST" })).status, 401);
  const noWebhookSecret = fixture(t, { STRIPE_WEBHOOK_SECRET: undefined });
  assert.equal((await noWebhookSecret.deliver(event("x", {}))).status, 503);
});
