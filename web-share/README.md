# Encrypted meeting-note sharing

The Worker owns only `/p/*` and `/api/shared-notes/*`. MeetingCoach encrypts
the curated note on the Mac; D1 stores ciphertext, expiry, and a hash of the
owner's revocation capability. The AES key is carried in the URL fragment and
is never sent in an HTTP request.

## Local development

```bash
cd web-share
npm install
npm run db:local
npm run dev
```

Both Debug and Release mint links on `https://meetmouse.com/p/<id>#<key>` and
call the API at `https://meetmouse.com/api/shared-notes`. The same Worker also
answers on `rhinovoice.app` (the original host) so links created before the
host change, and their revocation tokens, keep working. The backend was
deployed in the milan workspace; do not create another database.
Local testing can explicitly select `http://127.0.0.1:8787`.
Override either address for a process with `MC_SHARE_API_BASE_URL` and
`MC_SHARE_VIEWER_BASE_URL`.

## Production

The existing `meetingcoach-shares` Worker and D1 database are already configured
in `wrangler.toml`. Preserve them and the legacy rhinovoice.app routes so old
links and revocation capabilities continue to work. Do not provision replacements.
The meetmouse.com routes require the `meetmouse.com` zone to be in the same
Cloudflare account and the deploy token to carry Workers Routes on that zone.

To publish the MeetMouse recipient branding/CTA using your Cloudflare login:

```bash
cd web-share
npm ci
npm run deploy
```

The recipient page points to `https://meetmouse.com`. This source update must be
deployed before existing live Rhino-branded pages change. No new D1 migration is
needed on the existing service. Both dev and release apps default to its HTTPS
endpoints; creating a share still requires the meeting-specific preview action.

The Worker itself enforces a 64 KB encrypted-note cap and a server-controlled
30-day expiry. Expired ciphertext is rejected immediately and swept from D1
daily. The Worker emits no analytics and never logs request bodies.

## Recovery and appearance

Use Node 22.13+ for the SQLite-backed Worker regression tests (`npm test`).
The desktop persists a pending owner capability before uploading, using a separate
cross-process lock file and an atomic JSON transaction. Pending requests remain
visible in **Meetings → Shared links**, even if the transcript is deleted. Cancel
pending uploads there with Stop sharing; failed revocations retain their controls.
Confirmed uploads can also be sent/copied from that manager.

Deploy the updated Worker with the app: revocation retains an empty-ciphertext
reservation until expiry so a delayed create cannot resurrect a cancelled link.
This uses the existing schema and needs no migration. The recipient page uses the
app's Dorado colors, native system typography, and automatic light/dark appearance.
Versioned v4 assets prevent the earlier page styling being reused.

## Team space

The same Worker serves `/t/<id>` (the team page) and `/api/teams/*`. A team's
secret lives only in the link fragment (`/t/<id>#<secret>`); the app and the
page derive an access token and the notes key from it with HMAC-SHA256
(labels `meetmouse-team-access-v1` and `meetmouse-team-notes-v1`). D1 stores
`teams` (hash of the access token, encrypted name) and `team_notes`
(ciphertext, one-year expiry, 1000 per team); migration `0003_teams.sql`.

`npm test` covers the API and pins the derivation with the same vectors as
`tests/team` (Swift). `node test/e2e-team.mjs` drives the page in Chromium
against an in-memory database (needs Playwright; not part of `npm test`).
Point a dev build at a local Worker with `MC_TEAM_API_BASE_URL` and
`MC_TEAM_PAGE_BASE_URL`.


## Sync accounts (Mouse+Rhino Sync)

One $5/mo or $48/yr subscription covers MeetMouse and Rhino. Migration
`0004_accounts.sql` adds `accounts`, `login_tokens`, `sessions`, `devices`,
`subscriptions` and `stripe_events`. Every secret (link token, code, app
grant, session) is stored only as a SHA-256 hash.

| Route | What it does |
|---|---|
| `POST /api/auth/start` `{email, app, returnUrl?, challenge?}` | Emails a 6-digit code and a link. 5 per address per hour, 10/min per IP. |
| `POST /api/auth/verify` `{email, code, device?}` | Code → `{session}`. 15-minute expiry, single use, 5 attempts. |
| `GET/POST /auth/link?t=` | Link page; the POST (a "Continue" click, so mail scanners can't burn it) redeems the token. With `meetmouse://` or `rhino://` as `returnUrl` it redirects there with `?grant=`; otherwise it sets the `mm_session` cookie. |
| `POST /api/auth/exchange` `{grant, verifier, device?}` | App trades the grant for a session. `challenge` = base64url(SHA-256(verifier)), required for app return URLs. |
| `POST /api/auth/logout` | Ends the session (and forgets its device). |
| `GET /api/me` | `{email, entitled, plan, status, renews_at, cancel_at_period_end, founder, apps}`. What both apps call. |
| `POST /api/billing/checkout` `{plan: monthly\|annual, founder?}` | Stripe Checkout URL: 30-day trial, no card (first subscription only; with no card at the end Stripe cancels it). A later subscription asks for a card and bills at once. If the account already has a subscription Stripe may bill (active, trialing, past_due, incomplete), 409 with `{url, portal: true}`: the Portal instead. Idempotent per account for 10 minutes. |
| `POST /api/billing/portal` | Stripe Billing Portal URL. |
| `POST /api/stripe/webhook` | Signed (`Stripe-Signature`, 5-minute tolerance). Handles `checkout.session.completed`, `customer.subscription.created/updated/deleted`, `invoice.payment_failed`. Duplicates are ignored; every subscription/invoice event re-fetches the subscription and applies Stripe's current state, so order doesn't matter. A completed Checkout cancels any other live subscription on the same customer. |

Apps send `Authorization: Bearer <session>`; the browser uses the cookie,
and cookie POSTs must come from the same origin. So must the link page's
POST (`Origin`/`Referer`, against login CSRF); the account pages send
`Referrer-Policy: same-origin` so Chrome includes a real `Origin`.
Any live, unexpired code for the address works (5 guesses each, shared);
sign-in emails are capped at 5/hour per address per requester IP and
30/hour per address. `node test/e2e-signin.mjs` (needs Playwright) checks in
Chromium that the link page's CSP lets the 303 reach `meetmouse://`.

**Entitled** = `trialing` or `active`, or `past_due` for `SYNC_GRACE_DAYS`
(default 3) after the first failed payment. A period that ended more than
the grace window ago never counts, in case a renewal webhook was lost.

**Config.** Secrets: `STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SECRET`,
`SENDFOX_API_KEY` (SendFox token with `transactional:send`), optional
`FOUNDER_EMAILS` (a secret, never a var: this repo is public). Vars:
`STRIPE_PRICE_MONTHLY`, `STRIPE_PRICE_ANNUAL`, optional
`STRIPE_FOUNDER_PROMO_ID` (dashboard or `wrangler.toml`; `keep_vars` stops a
deploy wiping dashboard vars), plus `EMAIL_PROVIDER` (`sendfox`, the
default, or `test`), `EMAIL_FROM` (on a domain verified in SendFox) and
`PUBLIC_BASE_URL` in `wrangler.toml`. Sign-in mail goes to SendFox
transactional (`POST /transactional/emails`) with `Idempotency-Key` = the
login token id. Without
them the routes answer 503. Live keys (`sk_live_`/`rk_live_`) are refused
unless `STRIPE_LIVE = "true"`. The webhook endpoint in Stripe is
`https://meetmouse.com/api/stripe/webhook` with the five events above.

**Founders' price.** `{founder: true}` applies `STRIPE_FOUNDER_PROMO_ID`.
Proving a prior $20 or AppSumo purchase server-side isn't possible yet, so
only addresses in `FOUNDER_EMAILS` qualify (TODO in `billing.js`).

`npm test` covers sign-in, signed webhook fixtures (Stripe API stubbed) and
entitlement (`test/accounts.test.mjs`, `test/billing.test.mjs`).

## Sync storage (sealed items)

The Worker stores ciphertext only. Each Mac seals an item with a key derived
from the account key it keeps in Keychain; the server never sees that key or
any plaintext, only sizes and dates. Blobs live in R2 (`SYNC_BUCKET`, bucket
`meetmouse-sync`, key `sync/<account>/<app>/<item>/<seq>`, one object per write); metadata in D1
(`sync_items`, migration 0005). Create the bucket once before the first
deploy: `wrangler r2 bucket create meetmouse-sync`. Without the binding the
routes answer 503.

| Route | What it does |
|---|---|
| `PUT /api/sync/items/<app>/<id>` | Raw sealed bytes (first byte `1`, 30 B–8 MB). Needs Sync (402 otherwise). Last write wins; returns `{version, seq, size}`. 507 past 2 GB or 50,000 items. |
| `GET /api/sync/items/<app>/<id>` | The sealed bytes, `X-Sync-Version`. |
| `DELETE /api/sync/items/<app>/<id>` | Removes the blob and leaves a tombstone in the change list. |
| `GET /api/sync/changes?app=&since=&limit=` | Items changed after cursor `since`, oldest first: `{items, cursor, more, writable}`. |
| `GET /api/sync/key` | The sealed account-key envelope `{v, salt, nonce, ciphertext}` (opened with the recovery key on a new Mac). 404 if none. |
| `PUT /api/sync/key` `{envelope}` | Create once; 409 if one exists. |
| `DELETE /api/sync/key` | Start over (lost recovery key): wipes the envelope, every item and its blobs. |
| `POST /api/sync/teams` | Create a team from a Sync account (same body as `/api/teams/create`). Needs Sync (402). |
| `GET /api/sync/teams/<id>`, `GET /api/sync/teams/<id>/notes?before=` | Read a team for the web app: session + Sync read access (402) + `X-Team-Access: <team access token>`. Sealed name and notes, as `/api/teams`. |
| `POST /api/sync/teams/<id>/claim` | One free year of Sync for a member of a team listed in `team_grant_teams` (teams that existed and had shared a note when migration 0007 ran; apply it before the deploy). 403 for any other team; `TEAM_GRANT_SEATS` (default 25) accounts per team (409 past it); idempotent per account (200 with the same `until`); 410 once that account's year is over. Stored in `sync_grants`. |

`<app>` is `meetmouse` or `rhino`; a MeetMouse item is a meeting or, `kind: "team"`, the account's team membership (file name `team:<teamID>`); `<id>` is 22 base64url characters (an HMAC
of the file name, so it says nothing). Writes need an entitled account; reads
and deletes keep working for 30 days after Sync lapses so people can export.
The sealing format (AES-GCM, HKDF recovery wrap) is pinned by shared vectors
in `test/sync.test.mjs` and `tests/sync` (the Mac side).

## Sync web app (`app.meetmouse.com`)

`app.meetmouse.com` reads synced meetings in any browser, phone included. Its
own origin, so nothing on meetmouse.com's share pages can reach its cookie or
key: there it serves only `/`, `/assets/*` and the account/sync API (404
otherwise); `meetmouse.com/app` 301s to it. `APP_BASE_URL` in wrangler.toml;
locally (localhost) both share one origin.
One page (`src/app.html`, `app.css`, `app.js.txt`) plus `app-core.js.txt`,
the DOM-free format code the tests import. Same strict CSP as the viewers.

- **Sign in:** the email code flow with `app: "web"`; `POST /api/auth/verify`
  with `cookie: true` (same-origin only) sets the HttpOnly `mm_session` cookie
  instead of returning a token (only on the app origin; host-only cookie).
- **Unlock:** the browser keeps only the *items key* (AES-GCM, imported
  non-extractable, in IndexedDB). It comes from the Mac's one-time pairing link
  or QR (`/#pair=<id>.<secret>`: the Mac seals the items key under the secret,
  `POST /api/sync/pairings {wrapped}` → `{id, expires_at}`; the page fetches
  `GET /api/sync/pairings/<id>` once, same account, within 10 minutes) or from the
  recovery key typed on the page (HKDF → envelope → account key → items key;
  the account key is dropped). Lock or sign out deletes it.
- **Access:** `/api/me` has `sync: {read, write, read_until}`; lapsed accounts
  read for 30 days from `lapsed_at` with a Restart Sync banner, others see the
  paywall (trial wording only if `/api/me.trial_available`; `POST
  /api/billing/checkout` and `/portal` with `returnTo: "web"` come back to the
  app, which waits briefly for the webhook after `?checkout=done`).
- **Read-only:** list (newest first), search over decrypted text in memory,
  meeting page (notes or imported notes, transcript, pre-call context, any
  other section by name; Nudges hidden), copy/download markdown.

Tests: `test/app.test.mjs` (shared vectors, CSP, cookie sign-in, `/api/me`).
Browser e2e, not in `npm test`:
`NODE_PATH=~/sloth-main/node_modules node test/e2e-app.mjs` (screenshots to
`web-share/screenshots/`, gitignored).
