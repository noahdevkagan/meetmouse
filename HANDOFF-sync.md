# Handoff: Mouse+Rhino Sync, PR 1 (accounts + billing)

Spec: https://claude.ai/artifact/VE1xvACFPrXFNuRhxDUY9U. Branch `sync-accounts`.

## Status: done, draft PR, not deployed
- `web-share/migrations/0004_accounts.sql`, `src/accounts.js` (sign-in, sessions,
  devices, `/api/me`), `src/billing.js` (Checkout, Portal, webhook),
  `src/entitlement.js`, `src/email.js` (Resend behind `sendEmail`).
- Tests: `test/accounts.test.mjs`, `test/billing.test.mjs`; `npm test` 49/49.
- API reference: `web-share/README.md` → "Sync accounts".

## Before it can go live (Noah)
1. Stripe (test mode first): product "Mouse+Rhino Sync", prices $5/mo and $48/yr →
   `STRIPE_PRICE_MONTHLY`/`STRIPE_PRICE_ANNUAL`; promotion code for $3/mo founders →
   `STRIPE_FOUNDER_PROMO_ID`; webhook `https://meetmouse.com/api/stripe/webhook` with
   checkout.session.completed, customer.subscription.created/updated/deleted,
   invoice.payment_failed → `STRIPE_WEBHOOK_SECRET`; Billing Portal configured.
2. `wrangler secret put STRIPE_SECRET_KEY / STRIPE_WEBHOOK_SECRET / RESEND_API_KEY`.
3. Resend: verify meetmouse.com as a sending domain (EMAIL_FROM = signin@meetmouse.com).
4. Going live: set `STRIPE_LIVE = "true"` plus live key/prices.

Note: the tag Release workflow deploys web-share and applies migrations, so merging
then releasing ships this; routes return 503 until the config above exists.

## Next PRs
- PR 2 (MeetMouse Sync tab): POST /api/auth/start with app=meetmouse,
  returnUrl=meetmouse://auth, challenge; either take the code or handle the
  meetmouse://auth?grant= URL → /api/auth/exchange; store session in Keychain;
  checkout opens the returned URL in the browser, then poll /api/me.
- Founder proof (TODO in billing.js `founderEligible`): today only FOUNDER_EMAILS.
