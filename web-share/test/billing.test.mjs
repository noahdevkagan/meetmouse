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
    const [path, query = ""] = url.slice("https://api.stripe.com/v1".length).split("?");
    const params = Object.fromEntries(new URLSearchParams(init.body ?? query));
    stripeCalls.push({ method: init.method, path, params, auth: init.headers.Authorization,
      idempotencyKey: init.headers["Idempotency-Key"] });
    let body;
    if (path === "/checkout/sessions") body = { id: "cs_test_1", url: "https://checkout.stripe.com/c/pay/cs_test_1" };
    else if (path === "/billing_portal/sessions") body = { id: "bps_test_1", url: "https://billing.stripe.com/p/session/test_1" };
    else if (path === "/subscriptions" && init.method === "GET") {
      body = { object: "list", data: Object.entries(stripeObjects)
        .filter(([key, value]) => key.startsWith("/subscriptions/") && value.customer === params.customer)
        .map(([, value]) => value) };
    } else if (init.method === "DELETE" && stripeObjects[path]) {
      stripeObjects[path] = { ...stripeObjects[path], status: "canceled" };
      body = stripeObjects[path];
    } else if (stripeObjects[path]) body = stripeObjects[path];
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
  // Subscription events are applied from a re-fetch, so by default Stripe's
  // current state is what the event says. `stale: true` leaves it alone
  // (an old event arriving after Stripe has moved on).
  const deliver = (evt, { signature, raw, stale = false } = {}) => {
    const object = evt?.data?.object;
    if (!stale && object?.object === "subscription") stripeObjects[`/subscriptions/${object.id}`] = object;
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

test("checkout: 30-day trial, no card, account linked; then the webhook entitles both apps", async t => {
  const { req, signIn, deliver, me, stripeCalls, stripeObjects } = fixture(t);
  const { session, accountID } = await signIn();
  const checkout = await req("/api/billing/checkout", { method: "POST", session, body: { plan: "annual" } });
  assert.equal(checkout.status, 200);
  assert.equal((await checkout.json()).url, "https://checkout.stripe.com/c/pay/cs_test_1");
  const { params, auth } = stripeCalls.at(-1);
  assert.equal(auth, "Bearer sk_test_fixture");
  assert.equal(params.mode, "subscription");
  assert.equal(params["line_items[0][price]"], "price_test_annual");
  assert.equal(params["subscription_data[trial_period_days]"], "30");
  assert.equal(params.payment_method_collection, "if_required");
  assert.equal(params["subscription_data[trial_settings][end_behavior][missing_payment_method]"], "cancel");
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

  // Already subscribed: no second checkout; the reply is the Portal instead.
  const second = await req("/api/billing/checkout", { method: "POST", session, body: { plan: "monthly" } });
  assert.equal(second.status, 409);
  const secondBody = await second.json();
  assert.equal(secondBody.portal, true);
  assert.equal(secondBody.url, "https://billing.stripe.com/p/session/test_1");
  assert.equal(stripeCalls.filter(call => call.path === "/checkout/sessions").length, 1);

  // Portal uses the stored customer.
  const portal = await req("/api/billing/portal", { method: "POST", session });
  assert.equal((await portal.json()).url, "https://billing.stripe.com/p/session/test_1");
  assert.equal(stripeCalls.at(-1).params.customer, "cus_test_1");
});

test("subscription updates, payment failure grace, cancel, and out-of-order events", async t => {
  const { signIn, deliver, me, db, stripeObjects } = fixture(t);
  const { session, accountID } = await signIn();
  const base = Math.floor(Date.now() / 1000);

  await deliver(event("customer.subscription.created", subscription(accountID), base - 100));
  assert.equal((await me(session)).status, "trialing");
  await deliver(event("customer.subscription.updated", subscription(accountID, { status: "active" }), base - 50));
  const active = await me(session);
  assert.equal(active.entitled, true);
  assert.equal(active.plan, "monthly");

  // An older event arriving late doesn't roll the state back: what's applied
  // is Stripe's current state, not the old payload.
  await deliver(event("customer.subscription.updated", subscription(accountID, { status: "trialing" }), base - 90),
    { stale: true });
  assert.equal((await me(session)).status, "active");

  // Card fails: past_due, still entitled during grace.
  stripeObjects["/subscriptions/sub_test_1"] = subscription(accountID, { status: "past_due" });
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
  assert.equal(params["subscription_data[trial_settings][end_behavior][missing_payment_method]"], undefined);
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

test("same-second and out-of-order events: each re-fetches Stripe, so the last word is Stripe's", async t => {
  const { signIn, deliver, me, stripeObjects, stripeCalls } = fixture(t);
  const { session, accountID } = await signIn();
  const second = Math.floor(Date.now() / 1000);
  await deliver(event("customer.subscription.created", subscription(accountID, { status: "trialing" }), second));
  // Stripe has since moved to active; two events share the same second and
  // the one carrying the older payload arrives last.
  stripeObjects["/subscriptions/sub_test_1"] = subscription(accountID, { status: "active" });
  await deliver(event("customer.subscription.updated", subscription(accountID, { status: "active" }), second), { stale: true });
  await deliver(event("customer.subscription.updated", subscription(accountID, { status: "trialing" }), second), { stale: true });
  assert.equal((await me(session)).status, "active");
  assert.ok(stripeCalls.filter(call => call.method === "GET" && call.path === "/subscriptions/sub_test_1").length >= 3);
});

test("invoice.payment_failed arriving after a newer recovery doesn't put the account back in past_due", async t => {
  const { signIn, deliver, me, stripeObjects } = fixture(t);
  const { session, accountID } = await signIn();
  const base = Math.floor(Date.now() / 1000);
  await deliver(event("customer.subscription.updated", subscription(accountID, { status: "active" }), base - 10));
  // The failure is from earlier; the card was fixed and Stripe says active.
  await deliver(event("invoice.payment_failed", {
    id: "in_test_late", object: "invoice", customer: "cus_test_1", subscription: "sub_test_1",
  }, base - 60));
  const state = await me(session);
  assert.equal(state.status, "active");
  assert.equal(state.entitled, true);
  assert.equal(stripeObjects["/subscriptions/sub_test_1"].status, "active");
});

test("double subscriptions: checkout refused while any billable sub exists, idempotent per account, duplicates canceled", async t => {
  const { req, signIn, deliver, me, stripeObjects, stripeCalls, db } = fixture(t);
  const { session, accountID } = await signIn();

  // Double click: both requests carry the same Stripe idempotency key.
  await req("/api/billing/checkout", { method: "POST", session, body: { plan: "monthly" } });
  await req("/api/billing/checkout", { method: "POST", session, body: { plan: "monthly" } });
  const keys = stripeCalls.filter(call => call.path === "/checkout/sessions").map(call => call.idempotencyKey);
  assert.equal(keys.length, 2);
  assert.ok(keys[0]?.includes(accountID));
  assert.equal(keys[0], keys[1]);

  // A past_due or incomplete subscription also blocks a new Checkout.
  for (const status of ["past_due", "incomplete"]) {
    db.prepare(`INSERT INTO subscriptions (account_id, stripe_customer_id, stripe_subscription_id, status, past_due_since, updated_at)
      VALUES (?1, 'cus_test_1', 'sub_test_old', ?2, ?3, 0)
      ON CONFLICT (account_id) DO UPDATE SET status = excluded.status, past_due_since = excluded.past_due_since`)
      .run(accountID, status, Math.floor(Date.now() / 1000) - 30 * DAY);
    const blocked = await req("/api/billing/checkout", { method: "POST", session, body: { plan: "annual" } });
    assert.equal(blocked.status, 409, status);
    assert.equal((await blocked.json()).portal, true);
  }

  // Two Checkouts completed anyway (e.g. opened before either finished):
  // the one just completed is kept and the other live one is canceled.
  stripeObjects["/subscriptions/sub_test_old"] = subscription(accountID, { id: "sub_test_old", status: "active" });
  stripeObjects["/subscriptions/sub_test_new"] = subscription(accountID, { id: "sub_test_new", status: "trialing" });
  const reply = await deliver(event("checkout.session.completed", {
    id: "cs_test_2", object: "checkout.session", mode: "subscription",
    client_reference_id: accountID, customer: "cus_test_1", subscription: "sub_test_new",
  }));
  assert.equal((await reply.json()).result, "applied");
  assert.equal(stripeObjects["/subscriptions/sub_test_old"].status, "canceled");
  assert.equal(stripeObjects["/subscriptions/sub_test_new"].status, "trialing");
  const state = await me(session);
  assert.equal(state.entitled, true);
  assert.equal(db.prepare("SELECT stripe_subscription_id FROM subscriptions").get().stripe_subscription_id, "sub_test_new");
  // The old one's cancellation webhook is ignored: the new one is live.
  const late = await deliver(event("customer.subscription.deleted", stripeObjects["/subscriptions/sub_test_old"]));
  assert.equal((await late.json()).result, "superseded");
});

test("checkout body must be a JSON object (null, arrays and junk are 400)", async t => {
  const { req, signIn, stripeCalls } = fixture(t);
  const { session } = await signIn();
  for (const body of ["null", "[]", "{", '"monthly"']) {
    const reply = await req("/api/billing/checkout", { method: "POST", session, body });
    assert.equal(reply.status, 400, body);
    assert.equal((await reply.json()).error, "Invalid JSON.");
  }
  assert.equal(stripeCalls.length, 0);
  // An empty body still means the default (monthly) plan.
  assert.equal((await req("/api/billing/checkout", { method: "POST", session, body: "" })).status, 200);
});

test("lapse time counts from the move out of active, not from later updates", async t => {
  const { signIn, deliver, me, db } = fixture(t);
  const { session, accountID } = await signIn();
  const base = Math.floor(Date.now() / 1000);
  await deliver(event("customer.subscription.created", subscription(accountID, { status: "active" }), base - 100));
  assert.equal(db.prepare("SELECT lapsed_at FROM subscriptions").get().lapsed_at, null);
  await deliver(event("customer.subscription.deleted", subscription(accountID, { status: "canceled" }), base - 50));
  assert.equal(db.prepare("SELECT lapsed_at FROM subscriptions").get().lapsed_at, base - 50);
  // A later update to the ended subscription (metadata, a note) doesn't move it.
  await deliver(event("customer.subscription.updated", subscription(accountID, { status: "canceled" }), base - 10));
  assert.equal(db.prepare("SELECT lapsed_at FROM subscriptions").get().lapsed_at, base - 50);
  assert.equal((await me(session)).sync.read_until, base - 50 + 30 * DAY);
  // Live again: no lapse.
  await deliver(event("customer.subscription.updated", subscription(accountID, { status: "active" }), base - 5));
  assert.equal(db.prepare("SELECT lapsed_at FROM subscriptions").get().lapsed_at, null);
});

test("a checkout that never paid (incomplete_expired) gives no read window", async t => {
  const { signIn, deliver, me } = fixture(t);
  const { session, accountID } = await signIn();
  const base = Math.floor(Date.now() / 1000);
  await deliver(event("customer.subscription.created", subscription(accountID, { status: "incomplete" }), base - 100));
  await deliver(event("customer.subscription.updated", subscription(accountID, { status: "incomplete_expired" }), base - 10));
  const state = await me(session);
  assert.equal(state.entitled, false);
  assert.deepEqual(state.sync, { read: false, write: false, read_until: null });
});

test("from the web app, Checkout and the billing portal come back to app.meetmouse.com", async t => {
  const { req, signIn, deliver, stripeCalls } = fixture(t);
  const { session, accountID } = await signIn();
  await req("/api/billing/checkout", { method: "POST", session, body: { plan: "monthly", returnTo: "web" } });
  const { params } = stripeCalls.at(-1);
  assert.equal(params.success_url, "https://app.meetmouse.com/?checkout=done");
  assert.equal(params.cancel_url, "https://app.meetmouse.com/");
  await deliver(event("customer.subscription.created", subscription(accountID, { status: "active" }),
    Math.floor(Date.now() / 1000) - 10));
  await req("/api/billing/portal", { method: "POST", session, body: { returnTo: "web" } });
  assert.equal(stripeCalls.at(-1).params.return_url, "https://app.meetmouse.com/");
  // From the Mac apps: the meetmouse.com done page, as before.
  await req("/api/billing/portal", { method: "POST", session });
  assert.equal(stripeCalls.at(-1).params.return_url, "https://meetmouse.com/billing/done");
});
