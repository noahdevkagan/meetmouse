// Teams folded into Mouse+Rhino Sync (PR 5): account team routes, the free
// year for members of teams from before Sync, and the legacy create switch.
import assert from "node:assert/strict";
import test from "node:test";
import { loadWorker, makeEnv } from "./harness.mjs";
import { accessToken, createBody, noteID, notePayload, seal } from "./team-client.mjs";
import { effectiveSubscription, entitlement, teamAccess } from "../src/entitlement.js";
import { syncTeamRoute } from "../src/teams.js";

const worker = await loadWorker();
const DAY = 24 * 60 * 60;
const now = () => Math.floor(Date.now() / 1000);
const teamID = "TEAMabcdefghijklmnopqr";
const secret = Buffer.alloc(32, 7);

// Teams already on the server when migration 0007 runs (its snapshot of
// who gets a free year). `notes`: how many notes they had shared by then.
function seedTeams(teams) {
  return (db, file) => {
    if (file !== "0007_team_sync.sql") return;
    for (const { id, key, createdAt, notes = 1 } of teams) {
      const body = createBody(key, id, "Example Co");
      db.prepare(`INSERT INTO teams (id, access_hash, name_nonce, name_ciphertext, created_at)
        VALUES (?, ?, ?, ?, ?)`).run(id, body.accessHash, body.nameNonce, body.nameCiphertext, createdAt);
      for (let index = 0; index < notes; index += 1) {
        const note = noteID(key, "member-1", `session_${index}.md`);
        const sealed = seal(key, id, note, notePayload("Sam", "Weekly planning", "2026-11-01"));
        db.prepare(`INSERT INTO team_notes (team_id, id, nonce, ciphertext, created_at, updated_at, expires_at)
          VALUES (?, ?, ?, ?, ?, ?, ?)`).run(id, note, sealed.nonce, sealed.ciphertext,
          createdAt + 60, createdAt + 60, now() + 300 * DAY);
      }
    }
  };
}

function fixture(t, { before = [] } = {}) {
  const { db, env } = makeEnv({ beforeMigration: seedTeams(before) });
  Object.assign(env, { EMAIL_PROVIDER: "test", PUBLIC_BASE_URL: "https://meetmouse.com" });
  t.after(() => db.close());
  const req = (path, { method = "GET", body, session, team } = {}) =>
    worker.fetch(new Request("https://meetmouse.com" + path, {
      method,
      headers: {
        ...(session ? { Authorization: "Bearer " + session } : {}),
        ...(team ? { "X-Team-Access": accessToken(team) } : {}),
        ...(body !== undefined ? { "Content-Type": "application/json" } : {}),
      },
      body: body === undefined ? undefined : JSON.stringify(body),
    }), env);
  const signIn = async (email = "sam@example.com") => {
    await req("/api/auth/start", { method: "POST", body: { email, app: "meetmouse" } });
    const code = env.SENT_EMAILS.at(-1).subject.match(/^(\d{6})/)[1];
    const reply = await req("/api/auth/verify", {
      method: "POST", body: { email, code, device: { app: "meetmouse", name: "Test Mac" } },
    });
    const { session } = await reply.json();
    const account = db.prepare("SELECT id FROM accounts WHERE email = ?").get(email);
    return { session, accountID: account.id };
  };
  const subscribe = (accountID, fields = {}) => {
    const row = { status: "active", current_period_end: now() + 20 * DAY, ...fields };
    db.prepare(`INSERT OR REPLACE INTO subscriptions
      (account_id, status, current_period_end, past_due_since, updated_at) VALUES (?, ?, ?, NULL, ?)`)
      .run(accountID, row.status, row.current_period_end, now());
  };
  const legacyTeam = async (createdAt) => {
    const reply = await worker.fetch(new Request("https://meetmouse.com/api/teams/create", {
      method: "POST", body: JSON.stringify(createBody(secret, teamID, "Example Co")),
    }), env);
    assert.equal(reply.status, 201);
    if (createdAt) db.prepare("UPDATE teams SET created_at = ? WHERE id = ?").run(createdAt, teamID);
  };
  return { db, env, req, signIn, subscribe, legacyTeam };
}

test("team routes under /api/sync/teams", () => {
  assert.deepEqual(syncTeamRoute("/api/sync/teams"), { action: "create" });
  assert.deepEqual(syncTeamRoute(`/api/sync/teams/${teamID}`), { action: "team", teamID });
  assert.deepEqual(syncTeamRoute(`/api/sync/teams/${teamID}/notes`), { action: "notes", teamID });
  assert.deepEqual(syncTeamRoute(`/api/sync/teams/${teamID}/claim`), { action: "claim", teamID });
  assert.equal(syncTeamRoute(`/api/sync/teams/${teamID}/notes/x`), null);
  assert.equal(syncTeamRoute("/api/sync/teams/short"), null);
});

test("a live grant counts as Sync; the real subscription wins while it's better", () => {
  const time = now();
  const grant = { until: time + 100 * DAY };
  const comp = effectiveSubscription(null, grant, time, {});
  assert.equal(entitlement(comp, time, {}).entitled, true);
  assert.equal(comp.comp, true);
  const paid = { status: "active", current_period_end: time + 10 * DAY };
  assert.equal(effectiveSubscription(paid, grant, time, {}), paid);
  const canceled = { status: "canceled", current_period_end: time - 5 * DAY };
  assert.equal(effectiveSubscription(canceled, grant, time, {}).comp, true);
  assert.equal(effectiveSubscription(canceled, null, time, {}), canceled);
  // Expired grant: 30-day read window runs from whichever ended later.
  const expired = effectiveSubscription(canceled, { until: time - DAY }, time, {});
  assert.deepEqual(teamAccess(expired, time, {}), { create: false, read: true });
  const longGone = effectiveSubscription(null, { until: time - 40 * DAY }, time, {});
  assert.deepEqual(teamAccess(longGone, time, {}), { create: false, read: false });
});

test("Sync accounts create teams and read them in the web app", async t => {
  const { db, env, req, signIn, subscribe } = fixture(t);
  const { session, accountID } = await signIn();
  const body = createBody(secret, teamID, "Example Co");
  assert.equal((await req("/api/sync/teams", { method: "POST", body })).status, 401);
  assert.equal((await req("/api/sync/teams", { method: "POST", body, session })).status, 402);
  subscribe(accountID);
  assert.equal((await req("/api/sync/teams", { method: "POST", body, session })).status, 201);
  assert.equal(db.prepare("SELECT count(*) AS n FROM teams").get().n, 1);

  // Notes come in through the existing team API (the Mac's auto-share).
  const id = noteID(secret, "member-1", "session_2026-12-01_10-00.md");
  const put = await worker.fetch(new Request(`https://meetmouse.com/api/teams/${teamID}/notes/${id}`, {
    method: "PUT", headers: { Authorization: "Bearer " + accessToken(secret) },
    body: JSON.stringify(seal(secret, teamID, id, notePayload("Sam", "Weekly planning", "2026-12-01"))),
  }), env);
  assert.equal(put.status, 201);

  // Session in Authorization, team token in X-Team-Access.
  assert.equal((await req(`/api/sync/teams/${teamID}`, { session })).status, 401);
  assert.equal((await req(`/api/sync/teams/${teamID}`, { session, team: Buffer.alloc(32, 1) })).status, 403);
  const team = await req(`/api/sync/teams/${teamID}`, { session, team: secret });
  assert.equal(team.status, 200);
  assert.ok((await team.json()).nameCiphertext);
  const notes = await req(`/api/sync/teams/${teamID}/notes`, { session, team: secret });
  assert.equal(notes.status, 200);
  const listed = await notes.json();
  assert.equal(listed.notes.length, 1);
  assert.equal(listed.notes[0].id, id);

  // Lapsed past the read window: the Team tab closes with the rest of Sync.
  subscribe(accountID, { status: "canceled", current_period_end: now() - 40 * DAY });
  assert.equal((await req(`/api/sync/teams/${teamID}/notes`, { session, team: secret })).status, 402);
});

const claimFor = (req, session, id = teamID, key = secret) =>
  req(`/api/sync/teams/${id}/claim`, { method: "POST", session, team: key });

test("free year of Sync for members of a team that shared notes before Sync", async t => {
  const { db, env, req, signIn } = fixture(t, { before: [{ id: teamID, key: secret, createdAt: now() - 60 * DAY }] });
  const { session, accountID } = await signIn();
  const claim = (s = session) => claimFor(req, s);

  assert.equal((await req(`/api/sync/teams/${teamID}/claim`, { method: "POST", session })).status, 401);
  const first = await claim();
  assert.equal(first.status, 201);
  const { until, claimed } = await first.json();
  assert.equal(claimed, true);
  assert.ok(Math.abs(until - (now() + 365 * DAY)) < 60);
  // Twice is the same year, not two.
  const again = await claim();
  assert.equal(again.status, 200);
  assert.deepEqual(await again.json(), { until, claimed: false });

  const me = await (await req("/api/me", { session })).json();
  assert.equal(me.entitled, true);
  assert.equal(me.comp_until, until);
  assert.equal(me.sync.write, true);
  // Comped Sync can store items like paid Sync.
  const item = new Uint8Array(64).fill(3); item[0] = 1;
  const put = await worker.fetch(new Request("https://meetmouse.com/api/sync/items/meetmouse/AAAAAAAAAAAAAAAAAAAAAA", {
    method: "PUT", headers: { Authorization: "Bearer " + session }, body: item,
  }), env);
  assert.equal(put.status, 201);
  assert.equal(db.prepare("SELECT count(*) AS n FROM sync_grants WHERE account_id = ?").get(accountID).n, 1);

  // Seat cap per team.
  env.TEAM_GRANT_SEATS = "1";
  const other = await signIn("lee@example.com");
  assert.equal((await claim(other.session)).status, 409);
});

test("no free year for teams made after the migration, or that never shared a note", async t => {
  const quiet = { id: "QUIETabcdefghijklmnopq", key: Buffer.alloc(32, 9), createdAt: now() - 60 * DAY, notes: 0 };
  const { db, env, req, signIn, legacyTeam } = fixture(t, { before: [quiet] });
  const { session } = await signIn();
  // Existed before, but nobody ever shared a note on it.
  assert.equal((await claimFor(req, session, quiet.id, quiet.key)).status, 403);

  // Legacy create needs no license: anyone can make a team and share a note
  // after the deploy. Never eligible, even with created_at in the past.
  await legacyTeam(now() - 400 * DAY);
  const id = noteID(secret, "member-1", "session_2026-12-01_10-00.md");
  const shared = await worker.fetch(new Request(`https://meetmouse.com/api/teams/${teamID}/notes/${id}`, {
    method: "PUT", headers: { Authorization: "Bearer " + accessToken(secret) },
    body: JSON.stringify(seal(secret, teamID, id, notePayload("Sam", "Weekly planning", "2026-12-01"))),
  }), env);
  assert.equal(shared.status, 201);
  const reply = await claimFor(req, session);
  assert.equal(reply.status, 403);
  assert.match((await reply.json()).error, /before Sync/);
  assert.equal(db.prepare("SELECT count(*) AS n FROM sync_grants").get().n, 0);
});

test("a free year that's over is never offered again as 'free until' a past date", async t => {
  const { db, req, signIn } = fixture(t, { before: [{ id: teamID, key: secret, createdAt: now() - 500 * DAY }] });
  const { session, accountID } = await signIn();
  db.prepare(`INSERT INTO sync_grants (account_id, until, reason, team_id, created_at)
    VALUES (?, ?, 'team', ?, ?)`).run(accountID, now() - DAY, teamID, now() - 366 * DAY);
  const reply = await claimFor(req, session);
  assert.equal(reply.status, 410);
  const body = await reply.json();
  assert.equal(body.until, undefined);
  assert.match(body.error, /had your free year/);
});

test("the last free seat goes to one claim when several race for it", async t => {
  const { db, env, req, signIn } = fixture(t, { before: [{ id: teamID, key: secret, createdAt: now() - 60 * DAY }] });
  env.TEAM_GRANT_SEATS = "1";
  const sessions = [];
  for (const email of ["a@example.com", "b@example.com", "c@example.com"]) sessions.push((await signIn(email)).session);
  const statuses = (await Promise.all(sessions.map(s => claimFor(req, s)))).map(reply => reply.status).sort();
  assert.deepEqual(statuses, [201, 409, 409]);
  assert.equal(db.prepare("SELECT count(*) AS n FROM sync_grants WHERE team_id = ?").get(teamID).n, 1);
});

test("legacy create stays open by default; the emergency switch still works", async t => {
  const { env, legacyTeam } = fixture(t);
  await legacyTeam();   // open with no setting: license holders without Sync
  env.TEAMS_LEGACY_CREATE = "closed";
  const other = createBody(Buffer.alloc(32, 8), "TEAMzyxwvutsrqponmlkji", "Another Co");
  const closed = await worker.fetch(new Request("https://meetmouse.com/api/teams/create", {
    method: "POST", body: JSON.stringify(other),
  }), env);
  assert.equal(closed.status, 410);
  assert.match((await closed.json()).error, /part of Mouse\+Rhino Sync/);
  const read = await worker.fetch(new Request(`https://meetmouse.com/api/teams/${teamID}`, {
    headers: { Authorization: "Bearer " + accessToken(secret) },
  }), env);
  assert.equal(read.status, 200);
  const page = await worker.fetch(new Request(`https://meetmouse.com/t/${teamID}`), env);
  assert.equal(page.status, 200);
});
