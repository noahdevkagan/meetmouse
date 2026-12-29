# HANDOFF — session seed

Auto-injected into every Claude session in this repo (SessionStart hook in
`.claude/settings.json`). Rewritten by `/handoff` at the end of a session.
Keep it short: current state, outstanding work, and the prompt to start from.
The durable "why" behind choices goes in `decisions.md`, not here.

## Current state (2026-12-11): Mouse+Rhino Sync PR 5, Teams folded into Sync (branch sync-teams, draft, base sync-web)

Status: built, review fixes in (Dec 11), tests green (web-share npm test 92, tests/sync,
tests/team, e2e-app with Team tab screenshots in web-share/screenshots/team-*.png), draft PR
against sync-web. Untested by hand: two real Macs adopting/leaving/switching via Sync, the claim
button against a live server.
Before launch: apply migration 0007 before deploying the Worker (its snapshot of eligible
teams is the free-year cutoff). Legacy `/api/teams/create` stays open for good (license holders
without Sync); decide separately whether to keep selling the $40 license.

Review fixes (Dec 11): free year only for teams in `team_grant_teams` (existed + had a shared
note when 0007 ran), atomic seat cap, expired grant → 410; Mac keeps failed team-item deletes
in `SyncTeamState.pendingDeletes` and remembers an unadopted team item (`candidate`) for a Mac
with no team; Create uses Sync only while writable, else the license path; claim shows the
server's reason; Sync-create 401/402 have their own errors.

Plan (done):
- Server: `POST /api/sync/teams` (create a team from a Sync account, entitled only), read-only
  `GET /api/sync/teams/<id>[/notes]` for the web app (session + Sync read + `X-Team-Access`),
  `POST /api/sync/teams/<id>/claim` (one free year of Sync per account for members of a team in
  `team_grant_teams`, `TEAM_GRANT_SEATS` per team), `sync_grants` (migration 0007) counted
  by `effectiveSubscription` in entitlement.js. Legacy `/api/teams/create` stays open
  (`TEAMS_LEGACY_CREATE = "closed"` is an emergency switch only). /t/ pages and the team API unchanged.
- Web app: Team tab, notes decrypted in the browser from the team secret in a `kind: "team"` item.
- Mac: the membership rides as a sealed sync item (`team:<teamID>`), adopted on a new Mac; Create
  team works with Sync or the old license; Settings → Sync offers the free year to team members.

## Current state (2026-12-11): Mouse+Rhino Sync PR 3, web app (branch sync-web, draft, base sync-meetmouse)

app.meetmouse.com (own origin; meetmouse.com/app 301s there): sign in by email code
(host-only HttpOnly cookie), unlock by one-time Mac pairing link/QR or recovery key, meetings
list newest first, client-side search, meeting page, copy/download markdown, paywall (trial
wording only if `trial_available`) + 30-day lapsed read banner. Read-only.

- Review fixes (Dec 11): single in-flight load + generation counter (row click / Lock
  mid-load), #pair= in an unlocked tab re-verifies, Imported Notes + unknown sections,
  one-time pairing (`/api/sync/pairings`, migration 0006 `sync_pairings`), app origin,
  `lapsed_at` (0006), sign-in try/catch, recovery form/lock button visibility, portal +
  checkout return to the app with /api/me retry.
- Worker: index.js `serveApp` + `APP_HOST_ROUTES`; wrangler `app.meetmouse.com`
  custom_domain + `APP_BASE_URL`; sync.js pairing endpoints; accounts.js `isAppHost`.
- Mac: Settings → Sync "Open on the web" / QR each make a fresh pairing
  (`SyncManager.makeWebPairingURL`, `SyncCrypto.sealPairing`, vector in tests/sync).
- Tests: `npm test` (83), tests/sync/run.sh, xcodebuild OK, e2e-app.mjs passes (mid-load
  click, Lock mid-load, pairing reuse, paywall both ways; screenshots in web-share/screenshots/).
- Noah before deploy: no existing DNS record for app.meetmouse.com (deploy creates it),
  apply migration 0006, Stripe needs nothing new (return URLs are per-session).
- Untested: real deploy of the custom domain, production cookies, real Stripe return,
  a real phone scanning the QR, Safari/iOS IndexedDB CryptoKey storage.
- Next: PR 4 Rhino sync, PR 5 Teams.

## Current state (2026-12-11): Mouse+Rhino Sync PR 2, MeetMouse sync (branch sync-meetmouse, draft, base sync-accounts)

Spec: https://claude.ai/artifact/VE1xvACFPrXFNuRhxDUY9U. Stacked on PR 1 (#95). Not deployed.

- Worker: `migrations/0005_sync_items.sql`, `src/sync.js` (PUT/GET/DELETE
  `/api/sync/items/<app>/<id>`, `/api/sync/changes`, `/api/sync/key` envelope create-once +
  start over), `syncAccess` in `src/entitlement.js` (write = entitled; read/delete = 30 days
  after lapse). R2 binding `SYNC_BUCKET` → bucket `meetmouse-sync` and route
  `meetmouse.com/api/sync/*` in `wrangler.toml`. Tests `test/sync.test.mjs` (R2 mocked in
  harness). README → "Sync storage".
- App: `Models/SyncCore.swift` (pure: AES-GCM sealing, HKDF recovery envelope, Crockford
  recovery key, payload, ledger + retry queue, restore dedupe), `Engine/SyncService.swift`
  (HTTP), `Views/SyncViews.swift` (`SyncManager`, Keychain, Settings → Sync tab, sidebar
  `SyncedBadge`). Wired in MeetMouseApp (tab, `meetmouse://auth?grant=`, eager init) and the
  ContentView sidebar row. Builds clean; the UI has never been clicked.
- Gate: `tests/sync/run.sh` (shares vectors with `web-share/test/sync.test.mjs`), in
  push-gate.sh and test-gate.yml.

Before it can go live (Noah), on top of PR 1's list:
1. `wrangler r2 bucket create meetmouse-sync` BEFORE the next release: the release deploys
   web-share and a missing bucket fails the deploy.
2. Click through on a dev build against a local Worker (`MC_SYNC_API_BASE_URL=http://localhost:8787`,
   `npx wrangler dev` with `EMAIL_PROVIDER=test`): turn on → code → (fake an entitled row in
   local D1) → recovery key → uploads; then a second user account on the same Mac with the
   recovery key to check restore.

Review fixes (Dec 11, /code-review high): setup no longer cancels itself after Checkout and is
serialized; the Keychain key is tied to its envelope by fingerprint (checked at setup and every
pass; Start over elsewhere → enter the new recovery key); the unconfirmed recovery key is kept
until "I saved it"; retry backoff survives rescans; restore cursor stops at a failed item;
deletes queue while Sync is off and scans delete meetings gone from disk; a duplicate remote
copy no longer steals the local link; Private-switch meetings never sync (and come off the
server when made private); scans skip unchanged files; R2 keyed per write with conditional D1
writes (PUT/DELETE race); checkout 409 shows the server message.

Known limits: restore only fetches meetings this Mac lacks (never overwrites or deletes a
local file; remote deletes don't delete locally); last write wins across Macs; meetings over
8 MB sealed are skipped; an imported meeting uploaded from two Macs under two names is stored
twice (each Mac keeps its own link).

Next: PR 3 web app (decrypt with WebCrypto, format in SyncCore.swift header), PR 4 Rhino,
PR 5 Teams.

## Current state (2026-12-11): Mouse+Rhino Sync PR 1, accounts + billing (branch sync-accounts, draft PR #95)

Spec: https://claude.ai/artifact/VE1xvACFPrXFNuRhxDUY9U. Server only, in `web-share/`. Not deployed.

- `migrations/0004_accounts.sql`, `src/accounts.js` (email code + link sign-in, PKCE app
  grant, sessions, devices, `/api/me`), `src/billing.js` (Checkout, Portal, webhook),
  `src/entitlement.js`, `src/email.js` (SendFox transactional behind `sendEmail`).
- Review fixes (Dec 11): no double subscriptions (Checkout refused → Portal while a sub is
  active/trialing/past_due/incomplete, per-account idempotency key, completed Checkout cancels
  other live subs); every subscription/invoice event re-fetches the sub from Stripe; link page
  CSP form-action allows meetmouse:/rhino:/app (checked in Chromium, `test/e2e-signin.mjs`);
  login-CSRF Origin/Referer check on POST /auth/link (+ `Referrer-Policy: same-origin` on
  account pages, without which Chrome sends `Origin: null`); any live code works and the send
  cap is per IP+address (5/h) plus 30/h per address; FOUNDER_EMAILS is a secret, `keep_vars`.
- Tests: `npm test` (accounts, billing); API reference in `web-share/README.md` → "Sync accounts".

Before it can go live (Noah):
1. Stripe (test mode first): product "Mouse+Rhino Sync", prices $5/mo and $48/yr →
   `STRIPE_PRICE_MONTHLY`/`STRIPE_PRICE_ANNUAL`; promotion code for $3/mo founders →
   `STRIPE_FOUNDER_PROMO_ID`; webhook `https://meetmouse.com/api/stripe/webhook` with
   checkout.session.completed, customer.subscription.created/updated/deleted,
   invoice.payment_failed → `STRIPE_WEBHOOK_SECRET`; Billing Portal configured.
2. `wrangler secret put STRIPE_SECRET_KEY / STRIPE_WEBHOOK_SECRET / SENDFOX_API_KEY`
   (+ `FOUNDER_EMAILS` if used).
3. SendFox: verify meetmouse.com as a sending domain (EMAIL_FROM = signin@meetmouse.com);
   until then SendFox only delivers to the account owner (sandbox).
4. Going live: `STRIPE_LIVE = "true"` plus live key/prices.

The tag Release workflow deploys web-share and applies migrations, so merging then releasing
ships this; routes answer 503 until the config above exists.

Next PRs: PR 2 (MeetMouse Sync tab): POST /api/auth/start with app=meetmouse,
returnUrl=meetmouse://auth, challenge; take the code or handle meetmouse://auth?grant= →
/api/auth/exchange; session in Keychain; checkout opens the returned URL (a 409 carries the
Portal URL), then poll /api/me. Founder proof (TODO in `billing.js` `founderEligible`).

## Current state (2026-12-14): five audit fixes

Implemented in this workspace. Original plan and outcomes:
1. Protect live transcripts. The first words start 30-second local backups, recovered
   once at next launch. Quit offers Keep listening or Stop, save and quit.
2. Tighten question nudges. Exclude listener checks and suppress long-answer warnings
   when the reply contains direct, specific or on-topic evidence.
3. Wait for remote speech. Defer sensitive monitors before they consume cooldowns.
4. Remove team copies for either local delete path. Cancel holds, wait for uploads
   and retry pending removals on the active team across restarts.
5. Overlap notes with the speaker check. Show an in-memory draft and make a second
   request only if the displayed transcript changes before publication.

Debug build succeeded. A separate process test terminated a synthetic capture after
autosave and recovered 1,800 turns once. Regression tests use a simulated team server
and AI responses. Before release, run the hardware call matrix, exercise both choices
in the Quit alert during a test call and measure time to first draft and final notes
on real hardware. No release requested.

## Current state (2026-12-03): team license customer can't create a team (branch claude/wonderful-edison-jonq2v)

The first team customer bought on 2026-11-26, found his code on /team-thanks, and still reports
(2026-11-27, 2026-12-01) that he can't create a team and that an invited teammate can't join.
Audit, from a cloud session with no Mac:
- Server is fine. Release 0.38.0's log shows migration 0003 applied and the `/t/*` and
  `/api/teams/*` routes deployed. Against production: create 201, join 200, put note 201, list
  200, delete 204, and the team page opens and decrypts in Chromium. The code on /team-thanks
  hashes to `UsageGate.teamCodeHash`. One test team ("Audit test team (safe to delete)", no
  notes) was left in production; the daily sweep removes it after 90 days.
- So the break is on the Mac, where nobody has ever clicked the team UI. Found by reading:
  1. Every instruction says "Settings → Team". Settings had the tabs AI, General, Stats and
     opened on AI; Team was the fifth section of General.
  2. The team-code row put a labeled field, "Unlock" and "Buy a team license: $40" in one
     line of a 460 pt form, and the member row put four buttons in one line. Neither was ever
     seen on a Mac; the field is the only flexible item in its row.
  3. A team code pasted in the MeetMouse Unlimited window unlocked silently, with no word
     about creating a team.
  4. On the team page, "Open in MeetMouse" does nothing when the app is not installed, and in
     0.37 or older it answers "That unlock link didn't work".
  Which of these he hit is not known; he has not said what he sees.
Plan (this branch): a Team tab in Settings with one field per row; Settings opens on it after a
team code is accepted, wherever it was entered; the team page says what to do when the button
does nothing. Then ask the customer for his version and a screenshot of the Team tab.
2026-12-04: the customer sent a screenshot (0.39.0). His license is on: the Team section shows
"Team name" with a greyed "Create team" and "Invite link from a teammate" with a greyed "Join",
and no visible place to type. The fields are there but an empty field in a grouped form draws
nothing, so it reads as two dead buttons. Now each field has a placeholder and Create team stays
clickable and says what is missing. Workaround on 0.39: click the blank space just left of
"Create team" (or press Tab from Your name), type the name, then click Create team.
Not checked: no Mac, so the new tab has only been compiled by CI, never looked at.

## Current state (2026-12-02): transcript quality vs Granola (branch claude/quirky-babbage-kk49ze)

Noah compared one call (two guests, Mac speakers) in MeetMouse and Granola. Granola read better:
no echo of the guests in "You", his words intact, clean order, a few words right that we got
wrong. MeetMouse only won on telling the two guests apart. Causes found in the code, and the plan:
1. Order and cut lines: `splitByDiarization` put split parts back unsorted and cut by word count.
   Keep `utterances` sorted; cut at sentence ends (`TranscriptReconciler.snappedCut`).
2. Stop-time transcript pass (`Engine/TranscriptReconciler.swift`, pure logic, `tests/echo`):
   with both channels complete, remove "You" sentences that repeat overlapping "Them" speech
   (the live filter loses the race with the slower Them commit), cut copied runs out of mixed
   sentences, and rejoin a sentence a short interjection had split.
3. Bleed at the signal (`Engine/BleedSuppressor.swift`, pure DSP, `tests/bleed`): the system
   audio is the reference; mic frames whose energy the far side explains are silenced before
   ASR. Self-gating: does nothing until mic and system audio are measurably coupled. Kill
   switch: `defaults write com.coach.MeetingCoach bleedSuppressor -bool NO`.
4. Parakeet windows end at a pause before 15 s (`ParakeetPipeline`), so FluidAudio never has to
   stitch two encoder chunks (suspected source of "It' msainly"-style garbles) and a line is
   not cut mid-word at the 30 s cap.
Not planned: custom-word biasing (TokenTax). Parakeet has no biasing; "Fix a misheard term" stays
the answer.
Status: all four built and pushed (one commit); the macOS test gate on the branch is green (app
builds; tests/session, tests/echo and tests/bleed pass there). Why and the safety rules:
decisions.md 2026-12-02. Released as 0.40.0 at Noah's request on 2026-12-03, knowing nothing had run
on a Mac yet (PR merged to main; auto-release dispatches; the run waits for approval in the
`release` environment).
- Checked: `tests/echo` (Stop-time pass) and `tests/bleed` (simulated calls: 96 to 100% of bleed
  energy silenced, the user alone untouched, nothing silenced on headphones).
- Not checked: no Mac, so no real call. The suppressor has never heard real speakers and a real
  mic; the pause-aligned windows have never been scored (`tests/asr` needs real hardware, CI
  skips it); nobody has looked at a saved transcript after the Stop-time pass.
Next: on a Mac run `./scripts/push-gate.sh` (first WER check of the window change), then
`tests/calls-manual.md` scenario 9 on a call through the speakers and read the `[Bleed]` log
lines. If the suppressor misbehaves: `defaults write com.coach.MeetingCoach bleedSuppressor -bool NO`.
Then repeat the Granola comparison on the same kind of call.

## Current state (2026-11-28): speaker attribution, automatic names, automatic AI notes (branch claude/lucid-cannon-f4nonp)

Same customer as 2026-11-24 wrote back after 0.37/0.38: (1) two named remote people still get each
other's lines, (2) "Automatically take speaker-name screenshots" does not name anyone by itself,
(3) with a Claude account, AI notes appear for some meetings only (Regenerate works), (4) does the
team option share every meeting with everyone. He quotes "Speaker 2/3" labels, which only exist in
mic-only sessions (no Screen Recording, so no system audio and no screenshots): ask him.
Plan:
1. Final speaker pass (`Engine/FinalSpeakerPass.swift`, `SpeakerDiarizer.finish`): the diarizer
   keeps the call's 16 kHz audio in a temp file; at Stop FluidAudio's offline pipeline (pyannote
   community-1 + VBx, about half LS-EEND's error) re-diarizes the whole call, its clusters are
   mapped onto the live names, and the transcript is relabeled before it is saved and before notes
   are written. Any failure keeps the live labels. `tests/diarization` (macOS, real models,
   `say` voices) reports live vs final attribution; CI runs it non-blocking.
2. Screenshots in automatic mode: names that pass the existing evidence rules are applied without
   a tap, sampling continues through the call while a remote voice is unnamed, and the final pass
   is matched against the same observations.
3. Notes: a generation is tied to the saved file, not the live session, so starting the next
   meeting no longer drops it; transient AI failures retry; a meeting left with the basic recap
   is retried later (`Engine/NotesBackfill.swift`).
4. Team sharing default: Noah's call from 2026-11-26 stands until he says otherwise; answer in
   the reply (toggle in Settings -> Team, "Remove from team page" on a meeting).
Status: released as 0.39.0 at Noah's request on 2026-11-29 (PR merged to main; auto-release
dispatches; the release run waits for approval in the `release` environment). Also in it: the
team Private switch and 10-minute share hold, and the code-review fixes (decisions.md 2026-11-29). The macOS test gate on
this branch is green: app builds, tests/session passes including the new cases.
- (1): measured on real meetings (AMI, `tests/diarization`): wrong-person speech 31-47% live,
  9-13% after the final pass. The pass is on by default and the live model is now LS-EEND
  callhome (better than dihard3 on every test call). See decisions.md 2026-11-28 (evening).
  Still unmeasured: a real Zoom/Meet call, and how long the pass takes on a real Mac.
- (2) and (3) are done as planned, except that the one-on-one roster match stays a suggestion.
- Not checked: no Mac, so nothing was clicked or run on a real call; the settings toggle, the
  snapshot loop past six shots and the launch-time notes retry have only been compiled.
- A Gmail draft replies to the customer on his thread (not sent).
Next: on a Mac, time the final pass on an hour-long call and try it on a real Zoom/Meet call; ask the customer whether his labels read "Speaker N"
(mic-only: Screen Recording off) or "Them N". Decide the team-sharing default with Noah.

## Current state (2026-11-26): Fireflies import + team space (branch claude/confident-galileo-44k2ep)

Two asks from Noah: a customer wants a team license so notes are shared, and a Fireflies import.
Plan:
1. Fireflies import (`Engine/FirefliesImporter.swift`): the user pastes their Fireflies API key in
   Settings; the app pages through `api.fireflies.ai/graphql` and writes ordinary session files
   with a `fireflies:<id>` dedupe marker (same writer as the Granola import). The key is used for
   that run only and never stored. `tests/fireflies` covers parsing/writing with a canned response.
2. Team space, "centralized place" = one private team page. Worker: `teams` + `team_notes` tables
   (migration 0003), `/api/teams/*`, and the page at `meetmouse.com/t/<id>#<secret>`. Notes are
   encrypted on the Mac with a key derived from the team secret; the server sees ciphertext and a
   hash of the access token. App: Settings -> Team (create, join by invite link, copy invite,
   leave), "Share with team" on a meeting, `meetmouse://team?...` join links.
3. Team license: $40 once, unlimited seats (Noah's price). meetmouse.com/team sells it (PayPal),
   /team-thanks shows the team code; the code allows Create team, joining unlocks teammates.
Status: built, code-reviewed (fixes in decisions.md, 2026-11-26), merged and released as 0.38.0
at Noah's request (release run waits for approval in the `release` environment; it deploys the
Worker with migration 0003 and the site). Checked: Worker `npm test`, the team page in Chromium
(`node web-share/test/e2e-team.mjs`), macOS test gate (build + tests/team, tests/fireflies,
tests/freetier). Not checked: no Mac was available, so nobody has clicked Settings -> Team or
Share with team, and automatic sharing after a real meeting has never run; no end-to-end run against the deployed Worker; the PayPal $40 button was not
paid through; the Fireflies import has never talked to the real Fireflies API (no key; docs
host blocked, field names confirmed through search results only).
Next: after the release is approved, on a Mac: enter the team code, create a team, join from a
second Mac or user account, Share with team, open the team page. Then import with a real
Fireflies key.
Team sharing is on by default for members (Noah's call): notes for meetings after joining
upload when written; opt-out toggle and "Invite people…" are in Settings -> Team.

## Current state (2026-11-24): Speaker naming fixes from a customer email (branch claude/busy-edison-jjkl97)

A customer on an M1 reported: remote speakers not told apart on Meet/Zoom; naming one speaker
names the others too; naming a second speaker relabels the whole transcript; no way to fix
speaker names after the call. Plan:
1. Diarizer: a bare "Them" rename maps to slot 0 only while no voice has a label yet. It used to
   rename slot 0 even when slot 0 already had a name, which moved every line of the first named
   person to the new name.
2. View model: naming an undiarized ("Them") row names that row only, and the name moves to the
   voice once the diarizer attributes the row (`unboundNames`). Bare-label renames are not
   forwarded to the diarizer once the channel has labels.
3. Name inference no longer proposes a name for bare "Them" when numbered or named speakers exist.
4. Saved meeting, Transcript tab: click a speaker to rename everywhere in that meeting or on that
   line only (`MeetingNotesFile.renamingSpeaker`).
Code review (8 findings) fixed in a second commit: no bare label ever goes to the diarizer (early
names bind through `unboundNames` too), rows labeled one at a time are pinned by utterance id,
a name a voice already carries cannot bind a second voice, the popover title follows the view
model's row-only decision, saved-page renames are not overwritten by the session in memory, name
suggestions are judged per channel, and Return in the saved rename popover runs once.
Released as 0.37.0 at the user's request (PR merged to main; auto-release dispatches; the macOS
test gate in that run is the first real build of this change; release waits for approval).
First pass: done and pushed (one commit). Not built on macOS: this session had no Mac and could not dispatch
`test-gate.yml` (403). Checked instead in a Linux Swift 6.0 container on a scratch copy with the
Apple-only leaves stubbed (visual capture, keychain, NaturalLanguage, vDSP, spawn): the real view
model and tests/session compile and the new checks pass (306 passing after the review fixes); the only failures there are 8
language-switch checks, which need arm64. `ContentView`, `SessionDetailView` and `SpeakerDiarizer`
were syntax-parsed only. No GUI check, no live call.
Next: on a Mac run `./scripts/push-gate.sh`, then `/verify` the two UI paths (name a "Them" row
mid-call with two remote voices; rename a speaker on a saved meeting's Transcript tab).
Not addressed: whether LS-EEND separates voices on the customer's Mac. Needs their log
(`[Diarizer:Them]` lines) to tell a failed model load from poor separation.

## Also open (2026-11-23): Parakeet download fails on flaky paths to Hugging Face (branch claude/laughing-davinci-nweop7)

User report: Qwen and app updates download, Parakeet v3 fails with "connection lost" (German, M4,
macOS 26). FluidAudio retries each file 4x then throws; its `.partial` files survive, so calling
`AsrModels.download` again resumes via Range. Plan:
1. `Engine/ParakeetDownloadRetry.swift` (Foundation-only policy): transient-error detection that
   digs the URLError out of FluidAudio's wrapped errors, backoff schedule, plain-English summary,
   and a Terminal fallback command for the model folder.
2. `ParakeetDownloadState.begin`: up to 6 resume rounds on transient errors before showing failure,
   with a "Connection dropped — resuming…" detail line.
3. Failure UI (onboarding + progress line): readable reason, Retry, "Copy Terminal command".
   Retry already finds a manually installed model (cache check comes first).
4. `tests/download` suite wired into push gate + CI test gate. No Swift on the Linux session:
   build verified only via the CI test gate run on this branch.
Done and verified in CI (test gate on `claude/**` pushes + `.github/workflows/download-e2e.yml`):
`tests/download-e2e` downloads real v3 from Hugging Face through `flaky_proxy.py`. A bare
FluidAudio call gave up after 12 drops (-1005, as reported); the app's ParakeetDownloadState got
through 26 drops, finishing in round 3; models load. The Terminal command works with Apple's
Python 3.9 and Homebrew's, 494 MB. The e2e caught that the model folder is
`Models/parakeet-tdt-0.6b-v3` (no `-coreml`); the command now takes FluidAudio's path.
Open: not tried on a real Mac yet (UI text, Copy button); own-Cloudflare model mirror not built.

## Earlier state (2026-11-11): Audit quick wins (branch fix/audit-quick-wins)

Four fixes from a speed/accuracy audit of origin/main, one commit, not pushed:
1. Notes at Stop get display names (`resolvedTurns()` shared with the saved file), not "Them 1".
2. Diarizer gap backfill goes through `DiarizerIntake.silence` at the model rate; the old
   16 kHz backfill was decimated again on 48 kHz sources (a 6 s gap counted as 2 s).
3. Header clock is its own view (`ElapsedClock`), so `LiveTimelineView` no longer re-runs every second.
4. Planned-question coverage reads only new or grown "You" turns (`QuestionScan`).
Debug build passes; tests/session 451 checks (16 new), nudges, demo, echo pass. The notes-names
check fails on the old code. Not measured: CPU before/after (no speed benchmark exists yet), and
no live call, so the reconnect fix is covered by the intake check only.
Review follow-up (second commit): the intake rebuilds its decimator when the source rate changes
(mic back at 24 kHz after a 48 kHz start), gap silence is fed in one-second chunks with an inference
pass every 30 s of it, and a misheard-term fix clears the planned-question sizes. tests/session 455.
Review points left open: backfill while the model is still loading can fill the preload cap; gaps
are still patched at two restart sites, not by stamping buffers with session time; new session
checks use fixed sleeps like the rest of the suite.
Audit items not done: chunked local notes for <32 GB Macs (bench/notes 1/7 facts), undetected
context overflow in `OllamaClient.complete`, bleed gate timing, default AppSumo vocabulary,
Parakeet never unloaded, sidebar/search reading every file on main, non-streamed notes.

## Current state (2026-11-10): AI notes setup as the main onboarding step

Plan (one PR): a new install must end up with working AI notes without visiting Settings.
1. `AISetupModel` (shared state machine) + `AISetupView` (two choices: Claude account / local
   model) + `AISetupSheet`. Reuses ClaudeAccount, SettingsViewModel.enableCloudAI/downloadModel.
2. `ClaudeAccount.install()`: runs Anthropic's official installer
   (`curl -fsSL https://claude.ai/install.sh | bash`, fixed string, no sudo) only after a click.
3. Checklist AI step loses "optional" and embeds the setup; home shows a "Set up AI notes"
   card (cardStyle) until `settings.aiReady`; "Set up AI notes" buttons beside the basic-recap /
   "Settings -> AI" errors (live review, meeting page, search); after setup from a meeting page,
   offer to regenerate via the existing path.
Status: review-2 fixes applied (broken-install repair button, timeout/launch errors, installer CLOEXEC/signal reset, cancel-after-install, busy checks, runID guards, stale temp cleanup, primary/secondary buttons, one-line install step, sidebar line only when AI not ready). Setup consent redesigned: two short lines, "What's sent?" popover with unchanged consent text, one "Turn on AI notes" button, no checkbox. Debug build, tests/ai and tests/session pass; GUI-verified in preview mode (`.context/verify/final-*.png`). Push left to the coordinator. Review-3 follow-ups (PR #74): slow `claude --version` is its own status (retry at 30 s, no reinstall offer), consent line names questions, `ConsentClick` token + whole-tree consent scan, safer stale-file cleanup, spawn/wait hardening, 3 s model-list timeout, keyboard focus ring on setup buttons. Build, tests/ai (93 checks), tests/session pass.

## Current state (2026-11-09): Fix code-review findings

Plan: preserve human-edited notes on save/reload without LLM truncation or
preamble stripping; cancel section rewrites on navigation and reject writes if
the saved file changed; honor saved next-call participants in every start path.
Completed: saved-note parsing preserves all nine-topic/nine-step fixtures even
without a summary; file-checked rewrites preserve newer Home checkbox changes;
all start paths honor prepared guests and the next unprepared call drops them.
Regression session suite and Debug build passed. Logs:
`.context/fix-review-session.log`, `.context/fix-review-build.log`.
No GUI/live-call check, push, or release. Review fixes committed at the user’s request.

## Current state (2026-11-08): Customer-review fixes, items 1-4

A customer review (2 tacos) said notes are inaccurate, prep is hidden, home doesn't
say what needs attention, and notes can't be corrected. User approved items 1-4
of the evaluation (before/after mockups: `.context/before-after/`). Plan, one
commit per item, Debug build + `/verify` before each, no push:
1. Notes inputs: Regenerate passes the saved goal/participants (parsed from the
   file's `## Pre-Call Context`); no 32K middle trim for Claude/OpenAI; local
   gets a bigger window only on >=32 GB Macs, else today's trim. Informational
   bench `bench/notes/` (made-up transcript, planted facts, invented deadlines).
2. Prep on Start: optional "Add goal / questions" under Start opens
   PreCallFormView (with Save for later); Questions to Ask leaves Advanced.
3. Home "needs attention": open follow-ups from unticked next steps across saved
   notes, notes-to-review / no-notes rows; home drops its duplicate recent list.
4. Edit notes in place + redo one section; regenerate-all after an edit asks first.

Done, 4 commits on this branch (22d4893, d6220ab, afddeea, 7c8654e), not pushed.
Debug build and all session checks pass after each; tests/nudges pass. Bench
(`bench/notes/run.sh`, qwen3.5:9b): before 1/7 facts + 1 invented deadline,
roomy 7/7 + 0. GUI captures in `.context/before-after/after-real/` (they show the
user's real meetings; local only). Not GUI-verified: item 4's Notes tab (AX lost the
window when the desktop changed Space; covered by session checks and a live redo
parse). Incident: an AX press by index on the prep sheet started a real capture
once; killed within seconds, nothing saved or sent (decisions.md). Next: user tries
items 2-4 in the Debug build; then decide on starter questions/templates (item 5).

## Earlier state (2026-11-04): Speaker prompt at the bubble; four-platform check

User: Zoom suggestion was right on a real guest call but they had to open the app
to accept it. Plan: (1) one-tap Yes/No card beside the talk bubble; (2) fix OCR
I/l misread (log: guest's name and voice profile saved with a leading l);
(3) measure real Teams/Slack/Meet/Zoom windows and outlines (docs don't state
them) with a scripted guest in no-invite test rooms; add what Teams lacks.
Report per platform what was live-verified vs fixture-only.

Done, on this branch: (1) and (2), session checks and Debug build pass. Not done:
(3). Meet refused the Playwright guest; don't evade it. Stopped driving the GUI
because the user was actively using the Mac. A test room may still
be open: confirm the user hung up. No platform had a live card/accept test.
Next, when the desktop is free and a real second participant is available:
record Teams/Slack window owner, title and outline; add the Teams adapter; test
the Yes click in the non-key panel; check Meet 1:1, which may have no outline.
User chose 80/20: no live session now, so (3) is deferred; Zoom is the supported
path and Meet is fixture-only. Teams/Slack stay unclaimed. Typo fixed with user
approval: the guest's Nov 3 transcript was renamed and voice profiles merged.
Originals are in the 2026-11-04 fix folder under Application Support
`MeetingCoach/backups/`; delete once the user is happy.
Guest script: `/tmp/mm-probe/pw/guest.mjs`.

## Earlier state (2026-10-20): Speaker snapshots — Zoom setting fixed; Meet adapter built

Implemented easier selection: recognized calls are direct choices; all windows
are behind a disclosure. "Find the call I switch to…" offers five seconds to
activate a recognized call, selects that exact foreground window and returns to
consent. No capture before Allow. Fixed observed standalone Google Meet owner
and `Google Meet - Meet - <code>` title recognition, including correct blue OCR
adapter selection. Its home screen stays excluded. Debug build, all 352 session
checks and 45 detector checks pass. Logs: `.context/window-picker-{build,session,detector}.log`.
Changelog generator and `git diff --check` pass; sitemap date churn discarded.
Native preview using the production view and fixture window data verified
selection enables Allow, countdown disables it, and cancellation returns safely.
Preview: `.context/window-picker-preview.png`. Dev app was restarted while idle.

Live permission recovery in progress: user approved re-enabling access and
completed Touch ID. Added the exact dev app through System Settings and clicked
Quit & Reopen. It still fails SCK with "The user declined TCCs" even after an
explicit dev restart. Existing Settings entry is named "MeetingCoach" and on;
installed bundle is Developer ID signed, dev is Apple Development signed under
the same bundle identifier. No app bundle or TCC database was altered.
Clicked the existing permission toggle to refresh it; macOS now requires another
authentication. Prompt open; async question asks user to authenticate again.
Permission has not yet changed (auth pending). Both MeetMouse copies are idle;
never kill the installed process. Dev process was last relaunched for a short
empty session, stopped without creating a saved meeting.

Original calls had closed. Opened the Google Meet PWA and created an authorized
solo instant test room for live selection verification. It is
open; close this agent-created room after testing. Next: finish permission
refresh, restart exact dev, verify real discovery + switch-to-call selection,
save screenshot under `.context/`, and stop the test recording. Do not claim
permission or live selection works until the app actually reads windows.

Google Meet currently has the user's solo call. CUA/visual screenshot confirms
`noah kagan`; closed the "Your meeting's ready" tip covering the label. Saved
`.context/verify-meet-self.png`. Full-image Vision recognizes the exact name at
original resolution but not at 1600px; this is a diagnostic, not the production
Meet path, which requires a highlighted tile and uses a cropped OCR region.
No blue outline in this solo frame; production activeName returns nil at both
resolutions. Do not claim live name-to-voice success. Keep diagnostic files local.

Focused self-name verification completed: CUA saw Zoom's `Zoom Meeting` window
with `noah kagan` visible. The real `VisualSpeakerOCR.remoteRoster` recognized
the self anchor both in the original screenshot (2218×2440) and at capture
resolution (1454×1599); returned zero remote names and rejected the wrong self
name. Actual observed Zoom owner/title pass the window heuristic. This tests
OCR on a real image, not a live ScreenCaptureKit-to-suggestion cycle.
Local evidence: `.context/verify-zoom-self.png`, `.context/live-self-check.log`.
At that earlier check Meet was at `https://meet.google.com/home`, title `Google Meet`, correctly
not recognized as an active call. Earlier active-call observation below is
historical. Meet own-name OCR remains unverified; its adapter has no self-roster
fallback and ignores a literal `You` label. No remote voice matching verified.

Earlier Google Meet live check requested: browser had an active Meet call with one
participant (the user). Quit idle installed MeetMouse normally and launched the
workspace Debug build; verified dev footer. It remains idle, waiting for another
participant before capture. Asked whether another speaker is joining. Do not
consume the six snapshots on an empty call or claim live name-to-voice verification
without remote speech. The Meet tab is a separate Chrome surface from the front
TidyCal window; verify the actual Meet window is selected when capture starts.

Live verification deferred: user joined Zoom, but only their tile was present.
Saved the three-minute test (one "Uh" utterance; snapshots already exhausted),
quit installed MeetMouse normally and launched this workspace's Debug app.
Verified dev footer and executable path, automatic snapshots=true, self name
"Noah Kagan". Zoom remained connected. User cannot add another speaker now.
Quit the idle Debug app normally and reopened /Applications/MeetMouse.app;
verified v0.32.1 and Start meeting (idle). Installed bundle was not replaced.
No live name suggestion was verified. Next attempt: launch Debug while idle,
wait for a second speaker, then start fresh capture so the six attempts are useful.

Verification follow-up (user: "verify"): added and ran integrated checks from
real Vision OCR through automatic discovery/capture, late voice segments,
suggestion, overlap withdrawal, confirmation and saved transcript on both
platforms. All 344 session checks pass (16 new integration assertions).
Images/timing/audio are fixtures; the OCR, capture coordinator, live VM, evidence,
rename and persistence code are real. Log: `.context/speaker-pipeline-verification.log`.
A separate synthetic-label probe reads three real participant names at confidence
1.0; Priya Shah remains below the 0.8 floor. This is not a live-image
accuracy result. Neither Zoom nor Chrome currently has an active call. Asked
user which platform they can join; live verification still requires a participant.

Live Zoom inspection confirmed snapshots exhausted with no readable names; both
tiles hid their labels. With user approval, enabled Zoom Settings → Meetings &
webinars → Keep participant names visible and visually verified both labels.
This verifies the setting only, not an end-to-end name suggestion. Installed
MeetMouse 0.32.1 was not restarted or replaced.

Implemented the plan: Meet blue-outline OCR is selected only for recognized Meet
windows; Zoom's existing reader and roster fallback are preserved. Meet requires
an outline (no roster fallback yet). Instructions and exhausted-attempt feedback,
manual call matrix and Unreleased notes updated. Six-attempt cap unchanged.

Validation: all 328 session checks and Debug build passed, including real Vision
on synthetic Meet tiles, self/multiple highlights, missing labels and wrong-platform
rejection. First run rejected synthetic "Priya Shah" at Vision confidence 0.5; the
color-comparison fixture now uses the same "Sarah" glyphs as Zoom. Confidence floor
stays 0.8. Logs: `.context/speaker-platform-{session-final,build}.log`.
Changelog generator/diff check passed; unrelated sitemap churn discarded.

Not installed, pushed or released. Real-call suggestion/confirmation on both
platforms remains required before calling the feature verified. Next: use the
Debug build in a Zoom and a Google Meet call and run scenario 7 of
`tests/calls-manual.md`; do not interrupt an active installed-app meeting.

## Current state (2026-11-04): Advanced live coaching off by default for new installs — implemented, in PR

Plan: new installs default `semanticCoachEnabled` off (existing installs keep
theirs), no automatic model pull, checklist row becomes "AI notes after each
call" with Connect Claude or a local download, and the checklist shows on the
empty home screen. No engine launch when no model is installed. Why: decisions.md 2026-11-04.

## Current state (2026-10-20): Global open shortcut — implemented

Control–Command–M opens/raises the existing main window from any app while
MeetMouse runs in the menu bar. Default-on toggle and conflict feedback live in
Settings → General; menu item shows the key. Carbon registration is owned at
app lifetime via the menu-bar label, and does not need Accessibility permission.
No recording side effects; cannot launch a fully quit process.

Focused native harness passed registration, repeated configuration, event
routing, disable/unregister, conflict reporting, and recovery after conflict.
Debug build passed; final incremental verification in `.context/shortcut-build-final.log`.
Changelog under Unreleased; decisions recorded. No installed-app replacement,
app launch, push, or release. Actual cross-app/closed-window UI check remains manual.

## Current state (2026-10-09): Speaker names in Zoom screen-share layout — built, pushed (PR #38)

PR #38 branch. Roster evidence for 1:1 calls without an active-speaker outline
(see decisions.md 2026-10-09). New "Your name on calls" setting (key
speakerSelfName); set to "Noah Kagan" for this user because NSFullUserName is
"Home Mac". Merged main (#39 bundle-id matching superseded this branch's Zoom-only
name swap). Verified: 317 session checks, Debug build, and the engine run
locally on the user's real screenshot reads the guest's name at the app's 1600 px
capture size (nil with a wrong self name; nil on the MeetMouse window). Screenshot
is not committed (faces + work doc). Settings field not visually confirmed (AX
lost the dev window). Outstanding: real-call check via
tests/calls-manual.md scenario 7 (new 1:1 screen-share item).

## Current state (2026-10-09): Zoom auto-stop fix — built, tests pass, awaiting live confirmation

User report: meetings no longer stop automatically. Every Zoom session in
/tmp/mc_debug.log since 2026-10-07 shows `end-watch … windowSeen=false`;
a live CGWindowList dump during the user's 11:01 CT Zoom call showed the
meeting window as owner "Zoom" (Zoom Workplace 7.1.9), while
`MeetingWindowHeuristics.isZoomMeetingWindow` matched only "zoom.us". With no
seen window the detector can end only on a mic release. Fix: `WindowInfo`
gains `ownerBundleID` (CGWindowList owner PID → NSRunningApplication; SCK
owning app for speaker snapshots); Zoom/Slack/FaceTime match by bundle id
first, name second. Also `Mclog` now opens with O_APPEND — concurrent
writers (installed app + tests) had clobbered the log and left 5 MB of NUL.

Detector suite 45/45, session suite 294/294, Debug build OK. Logs in
`.context/autostop-*.log`. Live watcher `.context/autostop-watch.log` (mic
holders / Zoom windows every 20 s) confirmed at the end of the user's 11:01 CT
call: Zoom 7 released the mic and the "Zoom Meeting" window vanished together
(16:30:33Z); the installed 0.31.0 then auto-stopped at 16:31:32Z via the 60 s
mic-only path. So the mechanism works when Zoom releases the mic; the fix
turns the blind 60 s path into the 15 s both-signals path and also covers a
Zoom that keeps the mic warm. The earlier call that morning (15:33–16:00Z) was
stopped by hand ~30 s before the next Zoom join — inside the 60 s debounce,
which is likely what the user saw as "not working". Back-to-back joins faster
than 15 s still cannot auto-stop by design. Not yet: push gate, commit/PR,
installed-app replacement.

## Current state (2026-10-08): meetmouse.com share links + system-audio recovery

From a recipient's 2026-10-08 email: (1) share links minted on rhinovoice.app —
now default to meetmouse.com (app, Worker routes, tests, README); legacy routes
kept. Needs the release's Worker deploy to go live; CI token must have Workers
Routes on the meetmouse.com zone (both zones are in the same account — verified).
(2) Teams+headset call lost the other side for 30 min — root cause is the SCK
stream dying/stalling with no recovery. Added watchdog + rebuild-on-stop in
AudioCaptureManager, plus an output-device-change log line (see decisions.md).
Build passed, Worker + sharing suites passed. NOT yet verified on a real call:
run tests/calls-manual.md scenario 5b before releasing. Reply to James pending.

## Current state (2026-10-07): Automatic speaker snapshots — built and enabled

User clarified automatic speaker-name screenshots at meeting start. Added default-off
remembered opt-in in General → Speaker names and manual consent sheet. Set this
user's com.coach.MeetingCoach automaticSpeakerSnapshots=true (verified). Updated
build detects a unique call window after audio starts; ambiguity offers manual
selection. Six attempts/meeting, window pinning, local OCR, and name confirmation
remain. Discovery cancels on Stop/new meeting/mic-only and rechecks eligibility
on completion. No change to OCR layout support: visible names + Zoom-style outline
still required. Completion feedback no longer implies nonexistent matches.

293 session checks and final Debug build passed. Logs:
`.context/automatic-speakers-{tests,build-final}.log`. Changelog generated and diff
check passed. Manual-call matrix updated but real-call validation remains. Running
meeting untouched: no app launch/replacement, push, or release. After the call,
launch MeetingCoach/build/Build/Products/Debug/MeetMouse.app to use this change.

## Current state (2026-10-07): Live speaker-snapshot feedback — built

Supplied screenshot shows an active meeting and completed speaker snapshots, but
no visible Zoom tile names or active-speaker outline. Completion previously implied
matches existed unconditionally. It now distinguishes no readable names from read
names, and the view announces confirmation only when visual suggestions exist.
287 session checks and Debug build passed; logs `.context/speaker-feedback-*.log`.
Clarification resolved above: automatic speaker snapshots. Active meeting was
not interrupted; no app launch/replacement, push, or release.

## Current state (2026-10-07): Silent-mic warning — built, reviewed, PR open

Customer's mc_debug.log (v0.24.0 → v0.29.0, every session): mic RMS exactly
0.0000 throughout; "zero-audio zombie" rebuild 1,831 times, never surfaced.
She fixed her Mac's mic setup and confirmed "You" lines now appear (2026-10-07).
Customer transcript/log/screenshot deleted per her request.

Built: `Engine/MicSilenceMonitor.swift` (warn after 30 s of no non-zero mic
sample since start; immediate if mic access denied; clears on real audio;
suppressed in Apple calls) → `AudioCaptureManager.onMicWarning` → VM
`micWarning` → red main-window banner (Sound Settings / Mic Access buttons) and
overlay row "Can't hear your mic" (Fix opens the app). Session start logs
`[Mic] Permission: …` and `Engine started · device: <default input name>`.
tests/micsilence (12 checks) added to push gate + CI; changelog Unreleased.

Verified: Debug build; live session with a working mic logged "Permission:
granted · device: iMac Microphone" with no warning; a temporary forced-zero
build showed the banner at 30 s (screenshot), overlay expanded (overlay window
can't be screen-captured); Sound Settings URL opens the Sound pane. Temp patch
removed; micsilence/session/echo/language/hygiene suites pass.

Code review (10 findings) fixed: publish path re-reads state on the main actor
(no stale warning after a clear); suppression follows whether an Apple call
holds the mic now; no-buffer death counts as silence; device-name changes
re-publish; permission re-read each tick; dismissible (hardware mute reads 0);
mic-only copy; overlay row after the memory tip; shared CaptureWarningBanner.
Still open (pre-existing): a call adopted mid-session sets no call banner.

Follow-up seen in her test: YouTube audio from speakers landed inside a "You"
line and again as "Them" — echo that commits on the mic before the far-side
text exists isn't stripped. Not addressed.

## Current state (2026-10-06): Auto-select speaker screenshot window — built

Consent now automatically selects a single recognized visible call window using
existing meeting-window heuristics (Zoom, Meet, Hangouts, Slack huddles, FaceTime).
It shows the detected app/title; normal flow only needs Allow. Multiple/no matches
use the picker; Choose another window remains available. Capture still pins the
approved window/title/owner and never starts before per-meeting consent. OCR
support remains green/yellow Zoom-style tile outlines; selection support does
not imply new OCR adapters.

Final Debug build and all 283 session checks pass, including six new selection
checks for unrelated/idle windows, browser meetings, ambiguity and absence.
Logs: `.context/auto-speaker-window-{build,tests}.log`. Consent contents rendered
with sample window metadata and visually checked:
`.context/auto-speaker-window-consent.png`. Changelog generation/diff check passed.
No real meeting screenshots, installed-app replacement, push, or release.

## Current state (2026-10-06): Opt-in visual speaker assistance — built

Live transcript offers per-meeting consent + explicit window selection. At most
six window-only snapshots, 15 seconds apart, no focus changes/sounds. Local Vision
reads names under green/yellow Zoom-style active-speaker outlines; two independent
samples must align with one finalized remote voice. Ambiguity/overlap is rejected;
suggestions are recomputed as diarization or late mic text changes. Existing
one-tap confirmation remains the only path to renaming/saving a voice profile.
Images/raw OCR never reach disk, logs or AIClient. Window title/owner changes,
Stop, new sessions and mic-only fallback cancel capture; late results are discarded.

Validation: final Debug build + all 277 session checks pass (37 new checks,
including real Vision on synthetic tiles, six-shot cap, cancellation, late results,
and mic-only fallback). Consent contents rendered with a synthetic window and
visually checked: `.context/visual-speaker-consent.png`. Logs:
`.context/visual-speakers-{build,tests}-final.log`. Changelog generator and diff
check passed; unrelated sitemap churn discarded. No installed-app replacement,
real meeting screenshots, push, or release. First adapter only supports complete
green/yellow tile borders with visible bottom names; real Zoom-call accuracy and
the added tests/calls-manual.md matrix remain unvalidated. Decisions recorded.

## Current state (2026-10-05): Customer transcript checked — cause unconfirmed

Supplied attachment has 131 entries through 101:00: 97 labeled Them 1, 34
labeled Them, zero You. Both labels belong to system audio in the capture and
speaker-assignment code; the brief Them entries are not surviving mic replies.
No pre-filter mic text/audio or capture log is present, so replaying this saved
transcript cannot validate the echo fix or recover missing speech. Mic capture,
quiet/wrong device, recognition, and whole-channel suppression remain possible.
Need customer's /tmp/mc_debug.log from an affected call plus macOS input device,
Zoom input device, headset use, and MeetMouse version. The local fix has not been
released; her reported public update does not test it. Do not claim resolution.

## Current state (2026-10-05): Echo-filter reply loss — fixed and checked

Replaced 60% pooled-word suppression with ordered phrase matching against each
far-side utterance (≤25% token edits; exact for 3–4 words; 1–2 always retained).
Complete partial hypotheses remain separate, with prefix timestamps preserved.
The reproduced French reply "Non. Je veux rester dans cette équipe." now survives
intact. Original echo fixtures still pass; stricter matching may admit degraded
echo and identical genuine repetitions remain ambiguous. Rationale: decisions.md.

Validation: all 22 echo checks (incl. echo spanning a far sentence boundary)
and final Debug xcodebuild pass. Five new false-positive checks failed on the original filter before the fix. Evidence:
`.context/mic-feedback-check/{echo-tests,build}.log`. Changelog generated (no
released-page change); unrelated generated sitemap date churn discarded.
No release, push, installed-app replacement, or real-call validation. Before
shipping capture changes, run the manual call matrix. Customer's specific cause
still needs her meeting transcript/link and capture log; screenshot alone cannot
distinguish filtering from quiet/wrong microphone input.

## Current state (2026-10-02): Auto-detect language + switch mid-call — merged

Status: all 6 plan items implemented. Session suite 240/240, language suite
34/34, full push gate PASSED (second run, 481s). First gate run failed only on
ASR `conv` utterance count (3 vs ≥4, WER 0%) under load avg ~10; isolated
reruns: branch 6/8, main 7/7, pipeline change is lock bookkeeping only —
watch `conv` on the next gate runs. Review fixes (2026-10-02): Parakeet loads
serialized (last request wins), switch skips the load if the meeting stopped,
final flush waits out a hold, live fallback banner hides after a switch onto
Parakeet. Maintainer checked the dev build by hand ("clean"). Before release:
run the manual call matrix (`tests/calls-manual.md`) — capture changed.

User feedback (Pat, v0.26.0): changing language in Settings every call is
painful for trilingual users; Granola has multi-language mode + an in-meeting
switch. Approved mockup: `.context/lang-mock/mock.png`. Maintainer answers:
default stays Mac language/English; notes-language option if easy; use macOS
NLLanguageRecognizer if quality is good (tested 25/28 on meeting lines; misses
were 1-word lines below 0.3 confidence and sl→hr).

Plan:
1. `MeetingLanguageSelection.auto` → Parakeet v3, no script hint, multilingual-safe signals.
2. Recent languages (last 3) in UserDefaults; one shared language menu
   (Auto, recents, All languages) used by sidebar chip, detection pill ▾, live header.
3. Mid-call switch: `AudioCaptureManager.switchLanguage` — same v3 = retarget hint
   instantly; v2↔v3 = hold pipelines (audio keeps buffering), load model, retarget,
   resume; missing v3 downloads while current engine keeps transcribing; English
   with v2 not cached stays on v3 with en hint. SignalEngine mode + vocab fold follow.
4. `TranscriptLanguageDetector` (NLLanguageRecognizer, constrained to 25, ≥0.6):
   header "hearing Polish, English", per-turn tags only when >1 language heard,
   dominant language for notes.
5. Notes language setting: "Same as the meeting" / "English"; switched/auto
   sessions persist `**Language:** auto` and regen re-detects.
6. Tests in tests/language + session; decisions.md entry (reverses "can't change mid-call").

## Current state (2026-10-01): Ship talk bubble defaults — release pending

User approved shipping 0.28.0. Unset placement/layout now defaults to Right edge /
Vertical; explicit selections survive. Release includes already-merged automatic
AI notes. Commit 7aa5d45 reviewed. Push gate build and every required suite passed;
optional saved-session replay hung in macOS directory open on Documents (sample
in `.context/push-gate-sample.txt`). Stopped that push and ran scorecard --record
separately: no regressions. Logs: `.context/bubble-release-{push,scorecard}.log`.
Re-push uses SKIP_GATE=1 only to avoid repeating passed suites / blocked optional
replay. CI release gate will run independently. Next: push, PR merge, monitor
signed DMG, public appcast, and site publication.

## Current state (2026-10-01): Rounder, shorter bubble — built and rendered

Restored rounded right corners while retaining flush edge anchoring. Vertical
body is now 44 × 84 points (height was 96). Debug build and diff check passed;
real SwiftUI compact view rendered and visually checked. Evidence:
`.context/round-bubble-build.log`, `.context/round-bubble-preview.png`.
No app restart: the running meeting remains uninterrupted; relaunch loads this
refinement and the prior permanent native-resize anchoring fix.

## Current state (2026-10-01): Live docking offset — fixed and checked

Observed actual dev panel x=2084,width=50 on a 2240-point screen. NSHostingView
shrunk the initial 156-point window without correcting its left edge. Added native
resize re-anchoring and post-presentation positioning. Debug build passed;
actual NSHostingView installation and expanded/compact resizing all retain zero
edge gap. Logs: `.context/dock-resize-{build,check}.log`.
Reapplied Floating → Right edge in the current dev session: confirmed x=2190,
width=50 (zero gap) without stopping the live meeting. Permanent fix is built but
requires relaunch after this meeting. Installed app untouched. Diff check passed.

## Current state (2026-10-01): Slimmer edge bubble — built and checked

Vertical bubble is now 44 × 96 (previously 76 × 112), with a smaller timer and
4-point share edges. Right-edge mode removes trailing transparent padding,
squares trailing corners, and anchors to the physical display edge even with
a right-side Dock. Floating positioning remains preserved.
Debug build and native geometry checks passed; real compact SwiftUI view rendered
and visually checked at 50 × 108 including padding. Evidence:
`.context/slim-bubble-build.log`, `.context/bubble-panel-check.log`,
`.context/slim-bubble-preview.png`. Diff check passed.
Running dev app had an active session, so it was not restarted; changes require
a relaunch. Installed app untouched; no push or release.

## Current state (2026-10-01): Talk bubble settings — built and checked

General settings now offers Floating / Right edge placement and Horizontal /
Vertical shape, persisted and applied live. Defaults retain existing behavior.
Docking centers on the usable right edge; returning to floating restores the
saved dragged position. Nudges keep the readable expanded card in both shapes.
Debug xcodebuild and native AppKit geometry checks passed: docking through both
sizes and expansion, floating restoration, and saved-position preservation.
Logs: `.context/talk-bubble-build.log`, `.context/bubble-panel-check.log`.
Changelog generated; diff check passed. No app launch, live visual validation,
installed-app replacement, push, or release.

## Current state (2026-09-30): Automatic AI notes — built and tested

Post-call notes now prepare AI independently when live coaching never pinned a
model, including coaching-off/basic-mode calls. Existing pinned providers and cloud
consent checks remain. Errors/empty responses produce basic notes with a retry
message on Notes; duplicate generation and stale completions are guarded. Local
notes-only models use the existing release lifecycle. Settings/help explain the
new coaching-off behavior; rationale in decisions.md.
Validation: 232 session checks, Debug xcodebuild, changelog generation and diff
check passed. Logs: `.context/automatic-notes-{tests,build}.log`.
No installed-app replacement, live-call/manual call-matrix validation, or release.

## Current state (2026-09-25): Smarter meeting titles — built and tested

Retired new sidebar keyword/name guesses; AI notes now request purpose + confirmed
participant/company titles. Generated title provenance allows future improvements;
manual renames/clears remain protected. Regenerating notes upgrades legacy heuristic
titles, including unstable topic-order ties. Title changes refresh sidebar/detail.
Validation: 199 session checks, Debug xcodebuild, and diff check passed.
Logs: `.context/title-session-tests.log`, `.context/title-build.log`.
No live AI quality validation, saved-meeting regeneration, app launch, or release.
Existing titles improve when notes are regenerated in the updated build.

## Current state (2026-09-25): Snappier bubble bars — built

Center bars animate at 30 Hz (pulse speed doubled) only while someone is
speaking; the rest of the bubble stays on the 5 Hz tick, bars pause when idle.
Reduced-motion static bars and existing speech attribution/expiry are preserved.
Debug xcodebuild and diff checks passed. Log: `.context/snappy-bars-build.log`.
No app launch or installed-app replacement; visual feel has not been checked live.

## Current state (2026-09-25): Local coaching memory fix — built and tested

Session activation now uses a 1 GB post-capture growth reserve instead of the
3 GB pre-capture reserve (transcription is already resident at this point).
Weights + runtime overhead, preload fallback, and pressure monitoring remain.
Granite at 5 GB available reaches preload; it pins only on successful loading.
Selected/installed UI wording no longer promises a running model or next-session
success; the low-memory notice explains the safety budget.
Validation: all 185 session checks and Debug xcodebuild passed; diff check clean.
Logs: `.context/memory-session-tests.log`, `.context/memory-build.log`.
Changelog generator run. No app launch, installed-app replacement, or release.
This host has 32 GB RAM: real 16 GB M4 meeting validation remains outstanding,
and the growth reserve is explicitly still a heuristic, not measured calibration.

## Current state (2026-09-24): Delete saved meetings — implemented

Saved meeting details have an accessible trash button, named confirmation, and
filesystem error reporting. Deletes transcript/notes, metadata, and chat; returns
to Meetings and refreshes sidebar. Busy AI operations disable deletion. Shared-link
ownership and append-only index remain intact, per decisions.md.
Debug xcodebuild and 178 session checks passed, including isolated deletion,
neighbor preservation, missing files, filesystem errors, and late chat writes.
Logs: `.context/delete-meeting-{build,tests}.log`. `git diff --check` passed.
No installed app replacement or manual UI validation performed.

## Current state (2026-09-24): Compact meeting bubble concepts

Implemented the approved 144 × 44 ambient bubble with 7-point, top-down
You/Them session-share edges, speaker-colored waveform, and optional timer.
Expanded nudges/warnings, dismissal and saved positioning are preserved.
Debug build passed; native SwiftUI fixture verified compact/expanded/restored
panel sizes and top-right anchoring, both speakers, unknown share, and clock off.
Evidence: `.context/overlay-preview.log` and `.context/overlay-*-native.png`.
PR: https://github.com/noahdevkagan/meetmouse/pull/20 (open, mergeable).
Full push gate passed (730s), including every regression suite and scorecard.
Informational synthetic-hard ASR WER rose to 5.6% from 4.5%; ASR source is
unchanged. The saved-meeting replay has a new corpus, so no comparable baseline. Logs: `.context/bubble-push-gate-retry.log` and
`.context/bubble-final-build.log`. Fixed the existing missing ClaudeAccount source
in bench/backtest.sh so nudge goldens compile; expectations are unchanged.
No installed app replacement, live call validation, merge, or release.

## Current state (2026-09-23): Live Claude validation — mixed results

User authorized testing notes/coaching with the connected account. Dev UI confirms
Claude account / Haiku enabled. Regenerated the saved 58-minute Sam meeting twice:
first result had only action items + next focus; second had only next focus (also
in summary fallback). The UI persisted these incomplete results over the earlier
review; transcript is unchanged. Long-meeting notes therefore FAIL completeness.
Root cause since confirmed and fixed (see decisions.md): CLI output-limit recovery
returned only the last turn. Re-run the 58-minute regeneration to confirm all five
sections before calling notes validated.

Standalone harness compiles real SemanticCoach + AIClient + ClaudeAccount, reads
app provider configuration into its own volatile defaults, and sends synthetic
conversation only. Haiku returned hedgeNotPinned in ~1.4–1.5 seconds; repeat
pass suppressed duplicate. Short synthetic notes passed real PromptBuilder and
MeetingReview parser (summary, two topics, two actions). Evidence:
.context/claude-coaching-live.swift, .context/claude-coaching-live.log,
.context/claude-notes-synthetic.txt. No live capture/overlay validation performed.
No app code changed in this test session; no push/release/sharing upload.

## Current state (2026-09-23): Claude account — built, connected, selected

Added Claude account (Haiku default / Sonnet) in Settings → AI, backed by the
installed official Claude Code CLI >=2.1.280. Shared AIClient covers coaching,
reviews, notes and chat. Official browser login completed successfully; real
synthetic requests through ClaudeAccount passed on both models (~1.1 / 1.3 s).
User authorized enablement; saved Claude account / Haiku into the real app's
preferences and verified it. No real meeting content sent.

The installed v0.25.2 app is actively recording. It was NOT stopped/replaced or
restarted. The new selection takes effect when the updated build is launched:
MeetingCoach/build/Build/Products/Debug/MeetMouse.app. After the call, quit the
installed copy before opening this build. Native settings visual QA and real-call
latency validation remain; do not claim the running old release uses Claude.

Isolation: sanitized env (no API keys/provider overrides), official auth-status
check, no tools/MCP/customizations/file-mention expansion, no session persistence,
nonessential traffic off, stdin-only prompts, bounded output, owned-process timeout
and cancellation. Per-request consent preserved, no API fallback. Sign-in/status,
synthetic test, cancel, consent and enable controls included.

Validation: signed Debug xcodebuild passed; 60 AI checks and 173 session checks
passed. Logs: .context/claude-account-{build,ai-tests,session-tests,smoke}.log.
No push/tag/release. Changelog generator run (Unreleased excluded from site).

## Current state (2026-09-23): Open ended meetings on Notes — validated

Saved meeting details now default to Notes while preserving transcript search.
Post-session navigation also runs when the window opens after a meeting ended.
Debug xcodebuild and git diff --check passed; log: .context/notes-default-build.log.
Capture/end-of-meeting engine logic is unchanged. No live-call UI check or release.

## Current state (2026-09-21): Merge social/site and release main updates — validated

Merged origin/main's social-card/site generator updates and strict Worker release
deployment. Only benchmark histories conflicted; both branches' records are retained
in date order and validated as JSON. App sources unchanged; incoming site and
workflow files match main. Full push gate passed with no scorecard regressions;
merge pushed to PR #17. Log: .context/merge-social-main-push.log.

## Current state (2026-09-21): Merge release/site main updates — validated

Merged latest origin/main's homepage restyle, best-effort Worker deployment, and
released 0.25.1 changelog. Resolved the changelog conflict by preserving released
notes exactly and retaining automatic AI-note generation under Unreleased.
App source unchanged. Full push gate passed with no scorecard regressions; merge
pushed to PR #17. Log: .context/merge-site-main-push.log.

## Current state (2026-09-21): Merge release-workflow main update — validated

Merged latest origin/main's Worker release deployment and release instructions.
Resolved only benchmark-history conflicts, keeping both branches' records in
chronological order. JSON validation confirms no record from either branch lost;
app sources and release workflow match their intended parents. Full push gate
passed with no scorecard regressions; merge pushed to PR #17. Validation log:
.context/merge-release-main-push.log.
The previously validated Share notes implementation remains unchanged.

## Current state (2026-09-21): Merge latest main — validated

Merged origin/main's direct-link sharing and icon-only settings updates. Share notes
now generates missing AI notes, then creates/copies the encrypted link directly.
Existing notes immediately enter link creation; progress/errors and review reuse
remain. Updated help text, changelog, and decisions to match the combined flow.

Validation: merged Debug build and full push gate passed, including 36 sharing
checks; scorecard found no regressions. Log: .context/merge-main-push.log.
Merge committed and pushed to PR #17; PR description matches the direct-link flow.
No real meeting uploaded or installed app changed; live AI-to-link verification
remains outstanding.

## Current state (2026-09-21): Direct note sharing — built

Share notes immediately creates/copies the curated encrypted snapshot, then shows
Private link ready without the extra preview/confirmation. Includes a loading
state and explicit retry on failure; existing shared-link management remains.
The user-authorized checkpoint change is recorded in decisions.md.
Validation: Debug xcodebuild, 23 Swift sharing checks, and 13 Node checks pass.
Logs: .context/direct-share-{build,tests}.log. No app launch, upload, or release.

## Current state (2026-09-21): Icon-only AI provider settings

Sidebar AI provider settings now shows only the gear icon, retaining its accessible
name and hover tooltip. Debug xcodebuild and git diff --check pass.
Build log: `.context/icon-only-build.log`.

## Current state (2026-09-21): Optional cloud AI / BYOK — built

Settings → AI now offers Local / Claude / OpenAI, model selection, device-only
Keychain keys, synthetic connection test, removal, and explicit text-sharing
consent plus Save and enable. Local remains default. Shared AIClient routes
coaching, names, reviews, Ask AI and note interpretation. Cloud sessions bypass
Ollama downloads/memory/preload/unload; pinned provider references cannot switch
mid-call, and every cloud completion checks the currently enabled preference.
Cloud failure leaves local transcription/built-in signals running and shows errors.
Audio is never uploaded. User explicitly authorized this optional exception to
the old local-only network rule; AGENTS.md and decisions.md now record it.

Validation: signed Debug xcodebuild passed; 35 provider/Keychain checks (mocked
HTTP, isolated disposable Keychain service), 154 session checks, 27 nudge checks
passed. New AI suite is in local and CI gates. Both provider forms inspected in
the dev app; screenshot `.context/ai-settings.png`. Logs `.context/byok-*.log`.
No real API key used, no meeting content uploaded; live provider verification
still needs a user's key via Test connection. No release, push, or deployment.
Homepage source and in-app privacy wording adjusted; Unreleased changelog added.
The dev app is open to AI settings with Local still active.

## Current state: Review fixes — complete (2026-09-21)

Applied both review fixes on the reviewed redesign/sharing baseline (892832b).
Missing-ID revocations share creation's client-IP quota; existing owners can
still revoke when quota is exhausted. Long chat turns preserve source labels
and select bounded context around the strongest query matches.

Validation: Debug xcodebuild succeeds; 169 session checks, 23 Swift sharing
checks, and 13 Node checks pass. New coverage includes allocation denial,
revocation under exhausted quota, shared client keys, late-turn evidence,
Unicode, and small context budgets. Logs: .context/{session-fixes,sharing-fixes,
review-fixes-build}.log. No deployment or replacement of the running app;
the Worker must be deployed and the new app launched for these fixes to be live.

## Current state: Push build failure diagnosis — 2026-09-21

User's initial push failed at build; hook discarded Xcode diagnostics. Capture build output
in .context/push-gate-build.log, preserve xcodebuild exit status, and print actual
errors on failure. Local reproduction is blocked earlier by sandbox cache access,
so do not attribute the user's unsandboxed failure to those permission errors.

## Current state: Review fixes and shared-page consistency — implemented, deployment pending

Implemented all four findings: cross-process flock + reload transactions; pending
owner capability saved before upload; Shared links manager on Meetings survives
local deletion; selected meeting observes review completion/generation state.
Worker revocation now retains empty-ciphertext tombstones so late uploads cannot
resurrect cancelled links. Uses existing schema; deploy updated Worker with app.
Web v4 styling matches Dorado light/dark tokens and system fonts, with MeetMouse
branding and smaller headings. Synthetic local previews: .context/share-preview-
light.html and share-preview-dark.html. Browser policy blocked local-file visual
inspection; no visual QA claim. Production still needs deployment.
Validation: 23 Swift sharing checks + 11 Node checks pass, including actual two-
process storage writes, timeout recovery, finalize-write failure, and SQLite-backed
Worker auth/expiry/late-create tests. Real sharing UI/models typecheck Swift 6;
Swift parse and diff checks pass. Full app build/runtime remain blocked as recorded
below. No release, production upload, or deployment performed.

## Current state (2026-09-20): Full code review — source review complete

Workspace restored. Source review completed; report: .context/code-review.md.
Four findings: multi-instance store overwrites revocation controls (reproduced),
upload before durable recovery state, deleting shared meetings removes revoke UI,
and post-call notes fail to refresh after asynchronous review completion. No fixes
applied. 20 sharing + 11 chat/citation + 10 simulated Worker route checks pass;
sharing UI typechecks. Full build blocked by GitHub DNS; session suite blocked by
Observation macro sandbox. Native/UI/live deployment tests remain outstanding.
No release or deployment.

## Current state (2026-09-20): Respectful sharing growth — source ready

Send is prominent after link creation. Recipients can forward the full encrypted
link or copy formatted notes/next steps with the private link and a small MeetMouse
attribution. A single product invitation follows the content. No signup gate, forced
referral, auto-send, or analytics. Opt-in upload and privacy are preserved.
Validation: 12 Swift + 8 Worker/viewer checks pass, including formatting, cancellation
and fragment preservation. Updated real sharing sheet typechecks with Swift 6.
Recipient changes still require the Cloudflare deployment described below.

## Current state (2026-09-20): Restored opt-in web sharing — source ready

Recovered the existing sharing implementation from ../milan and integrated it into
this redesigned app. Share notes sits beside the saved meeting's tabs; if notes are
not yet eligible, it opens Notes with an explanation to generate AI notes. Preview
then Create private link publishes only curated notes/next steps, AES-GCM encrypted,
with Copy/Open/Send and Stop sharing. Chat/transcript/coaching are excluded. Both
Debug and Release default to the already-deployed rhinovoice.app Cloudflare service.
Existing link records/revocation capabilities stay compatible.

Ported web-share/ Worker+D1 source and tests/sharing; added sharing to push gate.
Recipient source now says MeetMouse and links to meetmouse.com, with versioned assets.
Existing D1/routes are preserved. DO NOT create replacement database/resources.
The web rebrand still needs `cd web-share && npm ci && npm run deploy` from an
unrestricted terminal; current sandbox DNS cannot reach Cloudflare/rhinovoice.app.
Backend deployment was verified in milan on Sep 17; not reverified live this turn.

Validation: 12 Swift sharing checks + 8 Worker/viewer checks pass; real sharing sheet,
models and Dorado typecheck under Swift 6. Xcode project regenerated and Swift parse /
whitespace checks pass. Full app build remains blocked by the existing sandbox macro
restriction. Rebuild dev in user's terminal to expose the new control. No personal
meeting uploaded, no messages sent, no release or push.

## Current state (2026-09-20): Durable chat, citations, scroll following — source ready

Implemented the three requested improvements:
- Completed Q&A persists atomically beside each transcript in .chat.json. Restored
  on reopen; clear requires confirmation and preserves notes/transcript. Delete
  session removes the chat. Read/write failures remain visible, with save retry.
- Actual timestamp matches in answers link to Transcript, scroll to the source
  row and highlight it. Unmatched model citations stay plain text.
- Native user scrolling away from the bottom pauses live following. Back to live
  resumes it. The observer ignores content growth/programmatic scrolling.

11 standalone regression checks against real Foundation source pass (persistence,
clear, corruption, isolation, missing transcript, Unicode and exact citations).
Added those plus deletion lifecycle coverage to tests/session/main.swift. The full
session suite and app typecheck cannot run: sandbox blocks Observation macro plugin
execution. Native scroll observer typechecks against Swift 6/AppKit. Swift parse
and git diff --check pass. No claim of a full app build or visual QA for these latest
changes; rebuild in the user's unrestricted terminal, then check clicks/scrolling.
No release/push. Sidebars also hide scroll indicators (previous small request).

## Current state (2026-09-20): Sidebar scrollbar refinement

Noah built the updated dev app in his own terminal and says the sidebar is much
better. Hid scroll indicators in both sidebar scroll regions (meeting library and
Advanced), preserving scrolling. This small follow-up is source-only pending his
next rebuild; Swift frontend parse and whitespace checks pass. The build sandbox
limitation documented below remains. Suggested next improvements: persist meeting
chat, clickable answer citations, and automatic scroll pause while reading history.

## Current state (2026-09-20): Sidebar polish + default-open coaching — source ready

Noah wants coaching visible during calls because he checks it routinely. Restored
an open-by-default resizable coaching pane with talk-share stats; the header button
hides/shows it, and each new meeting opens it again. Header sits above both panes.

Screenshot feedback drove sidebar cleanup: removed the outer cards, compact native
Start button, larger search field, two-line meeting rows with dates below titles,
selected-row highlight, and quieter typography. Replaced the saved-path/Keep/Delete
block with a single Meeting saved row and an actions menu (Dismiss, Show in Finder,
Delete meeting). Saving behavior stays unchanged.

Validation: Swift frontend parse and git diff --check pass. Full build BLOCKED by
current sandbox denying writes to ~/Library/Caches/org.swift.swiftpm/manifests.
A later build redirected caches using -IDEPackageCacheDirPath=<workspace cache>
and -IDEDisablePackageManifestCaching=YES plus SWIFTPM_MODULECACHE_OVERRIDE.
That got past cache writes but hit sandbox-exec: sandbox_apply: Operation not
permitted while resolving packages. Latest log: .context/launch-dev-local-cache.log.
Updated binary could not be built/launched from this restricted session.
Logs: `.context/coach-default-build.log`, `.context/sidebar-polish-build.log`.
These latest changes are NOT in the running Debug preview and still need a normal
Xcode build plus light/dark sidebar inspection. Earlier September 17 build/tests
below apply only to the previous implementation. No app restart, release, or push.

## Current state (2026-09-17): Live transcript + window polish — built

Live transcript now uses a centered reading column, 15pt text, speaker/time headers,
and generous turn spacing. The fixed coaching rail is replaced by an on-demand
popover containing talk-share stats and coaching history. A compact header keeps
status, elapsed time, auto-scroll toggle, Coach, and Stop accessible even with the
new slimmer sidebar hidden. Sidebar toggle is in the title bar (Ctrl-Cmd-S).
Existing speaker naming, word correction, capture warnings, and coaching logic stay.

Signed Debug build passes (`.context/live-design-build-final.log`); diff check clean.
Ran the permission-free demo and inspected transcript with sidebar shown/hidden,
auto-scroll pause, and coaching popover. No audio capture or installed-app processes
touched. Debug preview remains open on the demo transcript. UI-only changes; no
new tests or release. Prior 154 session checks remain the latest engine validation.

## Current state (2026-09-17): Chat-first MeetMouse — built for review

Noah clarified: chat is the main product; coaching is valuable but secondary.
Implemented meetings home, Chat as the default saved-meeting tab, a pinned
composer, starter questions, copy/view-transcript controls, Stop/retry, and
secondary coaching-progress navigation. Existing global AI search is reachable
from the home and sidebar. Completed saved meetings open directly into chat;
search results still open the highlighted transcript.

Q&A reuses local Ollama. Retrieval carries prior question subjects, includes
neighboring turns and final-turn coverage, and enforces a total context budget.
Prompts request timestamps and distinguish commitments from suggested next steps.
Cancellation checks and per-meeting view identity prevent stale answers crossing
meetings. Notes reload on tab changes and before answering.

Validation: signed Debug build passes (`.context/chat-build-final.log`), all 154
session checks pass (`.context/chat-session.log`), diff whitespace check clean.
Inspected home/chat visually; real local answer, follow-up, Stop, and retry worked.
The installed granite4:3b initially confused anecdotes with follow-ups; tighter
instructions improved the tested answer, but this is not a broad quality benchmark.
Long meetings use selected excerpts. Chat history is still in-memory for the open
meeting, not persisted across visits. Debug preview is running; no release or push.

Conductor rename remains unresolved: repository actions and Git/Misc settings have
no rename control, and CLI supports only workspace/session renames. Did not alter
managed paths or internal database. Ask Conductor support about repository labels.

## Current state (2026-09-17): Speaker attribution reliability — built

Fixed the Anna/Tadeáš group-call failure paths: only this call's confirmed
participants seed aliases/enrollment, and unknown/group calls no longer give
unassigned speech the first named speaker's identity. Confirmed one-on-one
aliases suspend on a second diarized voice; remote base-label renames no
longer permanently claim later raw speech. Last-used setup remains editable,
but stale guests are excluded from prompts, ASR hints, saved titles, filenames,
and metadata. Enrollment no longer refreshes voice-profile recency. Profile
clips exclude other slots' finalized/tentative overlap, with the 12s cap kept.

Validation: session suite (including 11 checks demonstrated failing before
implementation), nudge suite, and signed Debug xcodebuild all pass. Logs are
in `.context/speaker-{session-final,nudges,build-final}.log`. Changelog staged
under Unreleased; no release tag, installation, or live-call interruption.
Added a real three-person-call checklist to `tests/calls-manual.md`; hardware
validation remains pending before release.

Reading Meet's tile names and active-speaker cues remains a separate
integration to prototype. Unknown guests currently need in-call naming;
profiles can be reused when the next call's guest list is confirmed.

## Current state (2026-09-16, branch `crxnamja/fix-meetingcoach-name`): Installed app filename fixed

The updated app's internals were already branded MeetMouse, but Sparkle kept
the original installed bundle URL, leaving `/Applications/MeetingCoach.app` in
Finder. Release builds now recognize only that exact legacy/rebranded bundle,
quit, rename it to `MeetMouse.app` via a post-exit helper, and relaunch. Debug
builds and existing destinations are guarded. `SUBundleName` is explicit for
Sparkle archive lookup; the legacy bundle ID and data paths remain unchanged.
Hygiene regression tests plus signed Debug and Release builds pass, and the
Release plist/signature verify.

## Prior state: Support email, downloads, and redirects complete

Cloudflare Email Routing is ready: `support@meetmouse.com` forwards to the
already-verified owner address, and the required MX, SPF, and DKIM
records are live. Customer-facing site and app support links use the branded
address. All 51 historical GitHub DMGs are now named `MeetMouse-*.dmg`; the live
Sparkle appcast points at the renamed latest asset, and future packaging already
uses the MeetMouse name. Active Cloudflare 301 rules canonicalize `www` and both
legacy `getmeetingcoach.com` hosts to `https://meetmouse.com` while preserving
paths and query strings. A test sent from Noah's Gmail to the support alias was
received by Cloudflare; its expected same-account deduplication notice arrived
in Noah's inbox, confirming the routing path.

## Prior state: MeetMouse Cloudflare live

`meetmouse.com` and `www.meetmouse.com` are active custom domains on the existing
Cloudflare Pages project, both backed by proxied CNAMEs to `meetcoach.pages.dev`.
The current green MeetMouse site is deployed; the apex returns 200 with the
MeetMouse title, and an active Cloudflare rule permanently redirects `www` to
the apex while preserving paths and query strings. The repository now owns the
Pages setup through root `wrangler.toml`, and release/manual deploy commands use
it. `/appsumo` is live and refreshed with the MeetMouse icon and green brand.
The GitHub repository is renamed from `noahdevkagan/coach` to
`noahdevkagan/meetmouse`; GitHub redirects the old URL and this checkout's
origin plus README clone instructions use the new URL. The legacy Cloudflare
project name stays in place to preserve history and the old domains. GitHub
still lacks `CLOUDFLARE_API_TOKEN`, so release deployments continue to skip
safely until a long-lived Pages:Edit token is added.

## Prior state: AppSumo media ready

The stale MeetingCoach AppSumo media is replaced by an upload-ready MeetMouse
kit in `design/appsumo/`: a transparent 512×512 company icon, a branded hero,
and four focused 1920×1080 gallery frames for live coaching, meeting review,
progress, and local privacy. Every upload image is PNG and under AppSumo's 5 MB
limit, uses the exact `MeetMouse` name and Noah green, and was inspected at
listing-thumbnail scale. Product screens use only the deterministic bundled demo
or aggregate dashboard data; the README records upload order, alt text, benchmark
links, listing cleanup, and image-generation provenance.

## Prior state: Black icon matte fixed

The supplied screenshot revealed that the green phone-listening source was RGBA
but its corner pixels were opaque black. The connected outer matte is now true
transparency; every app/site/in-app size was regenerated from the corrected
master. Alpha inspection, a signed Debug build, and a live screenshot of the
rebrand popup all pass. The app is running with the announcement reset.

## Prior state: Green in-app icon fixed

The header, welcome sheet, rebrand sheet, and Debug Dock badge load a named
green phone-listening mouse asset instead of `NSApp.applicationIconImage`, which
can retain the prior coral icon through Launch Services caching.

## Prior state: Noah green + phone MeetMouse built

The one-time “Meeting Coach is now MeetMouse” sheet is built and approved.
NoahKagan.com’s production green is now the full MeetMouse brand system:
`#2BBD3E` base, site-matched hover/active states, tint, live/detected, and
positive states. The selected mark is the existing phone-listening mouse on a
green tile; transparent source, macOS sizes 16–1024, and site icons regenerated.
Signed Debug build passes and is running with the announcement reset for review.

## Prior state: MeetMouse redesign synced

Merged the latest MeetMouse redesign branch
(`origin/crxnamja/squirrel-domain-rebrand`, tip `d5e6953`) onto current
`origin/main`. Conflict resolution preserves current transcript storage,
v0.19–0.22 behavior, and chronological benchmark history while carrying the
MeetMouse public name, coral/mouse visual system, site/package copy, and legacy
identity/data compatibility. Regenerated the Xcode project, changelog, and
sitemap. Verified a signed Debug build plus session and nudge suites; all pass.

## Prior state

## Current state (2026-09-04, branch `crxnamja/shanghai`): Granola-class reviews + smarter search — BUILT

Shipped on-branch this session (see decisions.md 2026-09-04 for the why):

1. **Review**: post-call prompt now produces topic-sectioned NOTES
   (`### topic` + dense factual bullets) and owner-tagged NEXT STEPS
   ("Action (owner) — detail"); `MeetingReview.sections` renders in the
   card, round-trips recapMarkdown, legacy reviews still parse. Review
   LLM budget 10240 ctx / 1200 predict (new `numPredict` on
   OllamaClient). Verified end-to-end against the real Noah/Nick 9/3
   transcript on qwen3.5:9b AND :4b — output quality is Granola-class,
   hallucination guards added from real failures.
2. **Search**: multi-word all-words matching (app + MCP server) with
   per-token highlighting, plus an "Ask AI" card in search results —
   `Engine/MeetingAsk.swift` retrieval (coverage-scored sessions, best
   14 lines + saved review) → local model answers with meeting
   citations. Verified live: "which agency would we fire first and why?"
   answered correctly from the saved 9/3 session.
3. Tests: session suite +11 checks (parse, round-trip, token search,
   ask retrieval); full push gate run at end of session.

Not done / follow-ups: changelog bullets (batch at next release tag);
real-GUI spot check of the Ask card and sectioned review card (harness-
verified only); consider surfacing Ask on Enter in the sidebar box.

## Prior state (2026-08-14; speaker-labeling plan added 2026-09-02)

- **In progress (branch `crxnamja/fix-speaker-labeling-1on1`): speaker
  labeling accuracy.** Shipped on-branch: same-person voice-profile dedupe
  at enrollment (field report: "anna" + "Anna Jones" both enrolled →
  split identity in a 1:1). Plan, approved by Noah ("just do 1 + 2"):
  1. Scoped enrollment — pre-call participants confirmed *for this call*
     (the form was actually submitted) ⇒ enroll only matching profiles;
     otherwise ⇒ cap at the 4 most recently used. New
     `expectedParticipants` on AudioCaptureManager, selection policy in
     VoiceProfileStore (pure + testable). The confirmed-only gate matters
     because `preCallContext` outlives a session by design.
  2. Merge card — when exactly two remote labels claim transcript words
     and they're probably one person (same-person names, or the pre-call
     form said 1:1), surface a one-tap merge via the existing
     SpeakerNameSuggestion bar (new `.samePerson` kind); vetoed when the
     labels' speech overlaps in time (one voice can't talk over itself).
  Deferred by choice: People model (profile UI + multi-clip refresh, Noah
  likes it), diarizer-variant benchmark (`ami`/`callhome`), backchannel
  inheritance.

## Prior state (2026-08-14)

- **v0.20.0 SHIPPED — visible Basic mode + lightweight model fallback.**
  The full CI gate passed; the signed/notarized DMG is published in both
  release repositories, the public appcast points to 0.20.0, and the changelog
  is live. The release also includes the one-on-one short-reply speaker-alias
  fix. Tag/commit: `v0.20.0` / `bdfce05`.
- **v0.19.1 SHIPPED — microphone invalid-format crash fix.** The app now
  retries a microphone that is still connecting, then reports a clean
  microphone-unavailable error instead of quitting.
- **Shipped with one known minor bug** (Noah's call, reviewed pre-ship):
  `ParakeetDownloadState.startIfNeeded` consumes the chained `onReady`
  on download failure, so a Retry that succeeds no longer fires it —
  MenuBarLabel's recommended-LLM auto-download chain dies until next
  launch. Fix: re-register surviving completions on failure. The old
  contract explicitly promised retry-then-fire.
- v0.18.0 speaker-naming manual hardware validation still owed
  (dual-channel 1:1, three-person call, next-session voice recognition,
  callout/pencil UI).

## Outstanding

- **Verify 0.20.0 in the wild:** exercise low-memory/busy-Mac Basic mode,
  fallback to a smaller installed model, the one-click lightweight download
  for a future session, and a named speaker's short one-on-one reply.
- **Verify multilingual mode in the wild:** no real non-English meeting has run yet
  (only the synthetic French canary). Also `tests/calls-manual.md` spot
  checks — the release reworked engine selection in
  `AudioCaptureManager.start()` and the matrix was not run.
- Fix the swallowed-`onReady` retry regression (above).
- Reply to the user who reported this — the call-truth behavior
  shipped in 0.17.1 (2026-08-10); check whether the reply ever went out.
- Conductor clones don't inherit `core.hooksPath` → pushes silently skip
  the gate (`git config core.hooksPath scripts/githooks` per clone). Also:
  the gate's docs-only short-circuit diffs `@{u}..HEAD`, so already-pushed
  code makes it false-skip — unset upstream to force a full run.
- Deferred: Core Audio process-tap experiment; streaming Parakeet decoder
  + other CPU/memory items (decisions.md).
- Carried: speaker identity on a real group call; Sam follow-up;
  coachfree AppSumo code verify; SEO distribution (newsletter/YouTube/PH,
  AlternativeTo, GSC sitemap); green-win placement + MCP packaging;
  Settings window polish; calendar/EventKit batch B (Noah-deferred);
  untracked `.agents/`/`.codex/` dirs left alone on purpose.

## Next session

v0.20.0 is live and auto-updating users. Next: verify Basic mode and the
lightweight fallback end-to-end on a busy Mac, then run a real Spanish or
French meeting plus the call-matrix spot checks on real hardware. After that,
fix the `startIfNeeded` retry regression.


2026-09-21 push follow-up: user confirmed app build PASS. ASR SwiftPM checkout
failed looking up the pinned FluidAudio revision. Revision/tree exist in dependency
repo; reproduced failed lookup when parent GIT_DIR is inherited. push-gate.sh now
clears git rev-parse --local-env-vars after resolving its workspace so SwiftPM Git
commands use dependency repos. Shell syntax/whitespace checks pass; read-only
reproduction resolves the pinned tree after clearing env. Full gate still needs
user Terminal. Diagnostic logging and this fix remain uncommitted locally.
