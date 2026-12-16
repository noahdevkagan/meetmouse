// Team space API. A team is an id plus a secret that never reaches this
// Worker: members derive an access token (sent as a Bearer token, stored
// here only as a SHA-256 hash) and an encryption key from it. Notes and the
// team name are opaque ciphertext to the server.
import { sha256Base64URL } from "./core.js";
import { TEAM_GRANT_DAYS, teamAccess, teamGrantSeats } from "./entitlement.js";

const ID = "[A-Za-z0-9_-]{22}";
const BASE64URL_PATTERN = /^[A-Za-z0-9_-]+$/;
export const TEAM_NOTE_LIFETIME_SECONDS = 365 * 24 * 60 * 60;
export const MAX_TEAM_NOTES = 1000;
export const TEAM_PAGE_SIZE = 20;
const MAX_REQUEST_BYTES = 96 * 1024;
const MAX_NOTE_BYTES = 64 * 1024;
const MAX_NAME_BYTES = 512;

/// { action, teamID, noteID } for the team API paths, or null.
export function teamRoute(pathname) {
  if (pathname === "/api/teams/create") return { action: "create" };
  let match = pathname.match(new RegExp(`^/api/teams/(${ID})$`));
  if (match) return { action: "team", teamID: match[1] };
  match = pathname.match(new RegExp(`^/api/teams/(${ID})/notes$`));
  if (match) return { action: "notes", teamID: match[1] };
  match = pathname.match(new RegExp(`^/api/teams/(${ID})/notes/(${ID})$`));
  if (match) return { action: "note", teamID: match[1], noteID: match[2] };
  return null;
}

export function isTeamPagePath(pathname) {
  return new RegExp(`^/t/${ID}$`).test(pathname);
}

function decodedByteLength(base64URL) {
  if (typeof base64URL !== "string" || !BASE64URL_PATTERN.test(base64URL)) return -1;
  if (base64URL.length % 4 === 1) return -1;
  return Math.floor((base64URL.length * 3) / 4);
}

function validSealed(nonce, ciphertext, maxBytes) {
  const bytes = decodedByteLength(ciphertext);
  return decodedByteLength(nonce) === 12 && bytes > 16 && bytes <= maxBytes + 16;
}

export function validateCreateTeam(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) return "Invalid request body.";
  if (typeof value.id !== "string" || !new RegExp(`^${ID}$`).test(value.id)) return "Invalid team id.";
  if (decodedByteLength(value.accessHash) !== 32) return "Invalid access capability.";
  if (!validSealed(value.nameNonce, value.nameCiphertext, MAX_NAME_BYTES)) return "Invalid team name.";
  return null;
}

export function validateNote(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) return "Invalid request body.";
  if (!validSealed(value.nonce, value.ciphertext, MAX_NOTE_BYTES)) {
    return "Encrypted note must be between 17 bytes and 64 KB.";
  }
  return null;
}

function constantTimeEqual(left, right) {
  if (typeof left !== "string" || typeof right !== "string" || left.length !== right.length) return false;
  let difference = 0;
  for (let index = 0; index < left.length; index += 1) {
    difference |= left.charCodeAt(index) ^ right.charCodeAt(index);
  }
  return difference === 0;
}

async function readJSON(request, reply) {
  const declared = Number(request.headers.get("content-length") ?? "0");
  if (declared > MAX_REQUEST_BYTES) return { failure: reply.error("Request is too large.", 413) };
  const raw = await request.text();
  if (new TextEncoder().encode(raw).byteLength > MAX_REQUEST_BYTES) {
    return { failure: reply.error("Request is too large.", 413) };
  }
  try {
    return { body: JSON.parse(raw) };
  } catch {
    return { failure: reply.error("Invalid JSON.", 400) };
  }
}

// Members prove they hold the team secret with the derived access token.
// Returns the team row, or a ready error response.
async function member(request, teamID, env, reply) {
  const authorization = request.headers.get("authorization") ?? "";
  if (!authorization.startsWith("Bearer ")) return { failure: reply.error("Team access token required.", 401) };
  return memberByToken(authorization.slice("Bearer ".length), teamID, env, reply);
}

async function memberByToken(token, teamID, env, reply) {
  if (typeof token !== "string" || token.length < 20 || token.length > 100) {
    return { failure: reply.error("Invalid team access token.", 401) };
  }
  const team = await env.DB.prepare(
    "SELECT id, access_hash, name_nonce, name_ciphertext, created_at FROM teams WHERE id = ?1",
  ).bind(teamID).first();
  if (!team) return { failure: reply.error("This team was not found.", 404) };
  if (!constantTimeEqual(await sha256Base64URL(token), team.access_hash)) {
    return { failure: reply.error("Invalid team access token.", 403) };
  }
  return { team };
}

/// Teams are part of Sync now, but the account-free create stays open for
/// good: team-license holders without Sync keep starting teams with it (and
/// MeetMouse 0.41 and older only knows this route). TEAMS_LEGACY_CREATE =
/// "closed" is an emergency switch only; nothing plans to flip it. The free
/// year doesn't depend on it (team_grant_teams, migration 0007).
export function legacyCreateOpen(env) {
  return env?.TEAMS_LEGACY_CREATE !== "closed";
}

async function createTeam(request, env, reply) {
  if (!legacyCreateOpen(env)) {
    return reply.error("Team spaces are part of Mouse+Rhino Sync now. Update MeetMouse and turn on Sync to start a team.", 410);
  }
  // Account-free like share links: the client IP is the abuse-control key,
  // used by the rate limiter only and never stored.
  const clientKey = request.headers.get("cf-connecting-ip") ?? "local-development";
  const limit = await env.CREATE_RATE_LIMITER.limit({ key: clientKey });
  if (!limit.success) return reply.error("Too many requests. Try again shortly.", 429);
  return insertTeam(request, env, reply);
}

async function insertTeam(request, env, reply) {
  const { body, failure } = await readJSON(request, reply);
  if (failure) return failure;
  const invalid = validateCreateTeam(body);
  if (invalid) return reply.error(invalid, 400);
  const now = Math.floor(Date.now() / 1000);
  try {
    await env.DB.prepare(
      `INSERT INTO teams (id, access_hash, name_nonce, name_ciphertext, created_at)
       VALUES (?1, ?2, ?3, ?4, ?5)`,
    ).bind(body.id, body.accessHash, body.nameNonce, body.nameCiphertext, now).run();
  } catch (cause) {
    if (String(cause).toLowerCase().includes("unique")) {
      return reply.error("That team already exists. Try again.", 409);
    }
    throw cause;
  }
  return reply.json({ id: body.id }, 201);
}

async function readTeam(request, teamID, env, reply, check = member) {
  const { team, failure } = await check(request, teamID, env, reply);
  if (failure) return failure;
  const now = Math.floor(Date.now() / 1000);
  const count = await env.DB.prepare(
    "SELECT count(*) AS n FROM team_notes WHERE team_id = ?1 AND expires_at > ?2",
  ).bind(teamID, now).first();
  return reply.json({
    nameNonce: team.name_nonce,
    nameCiphertext: team.name_ciphertext,
    createdAt: Number(team.created_at),
    noteCount: Number(count?.n ?? 0),
  });
}

// Newest shared first. `before` is "<created_at>.<id>" from the last row
// of the previous page.
async function listNotes(request, teamID, env, reply, url, check = member) {
  const { failure } = await check(request, teamID, env, reply);
  if (failure) return failure;
  const now = Math.floor(Date.now() / 1000);
  let beforeTime = Number.MAX_SAFE_INTEGER;
  let beforeID = "";
  const before = url.searchParams.get("before");
  if (before) {
    const match = before.match(new RegExp(`^(\\d{1,12})\\.(${ID})$`));
    if (!match) return reply.error("Invalid page cursor.", 400);
    beforeTime = Number(match[1]);
    beforeID = match[2];
  }
  const result = await env.DB.prepare(
    `SELECT id, nonce, ciphertext, created_at, updated_at FROM team_notes
     WHERE team_id = ?1 AND expires_at > ?2
       AND (created_at < ?3 OR (created_at = ?3 AND id < ?4))
     ORDER BY created_at DESC, id DESC LIMIT ?5`,
  ).bind(teamID, now, beforeTime, beforeID, TEAM_PAGE_SIZE + 1).all();
  const rows = result.results ?? [];
  const page = rows.slice(0, TEAM_PAGE_SIZE);
  const last = page.at(-1);
  return reply.json({
    notes: page.map(row => ({
      id: row.id,
      nonce: row.nonce,
      ciphertext: row.ciphertext,
      createdAt: Number(row.created_at),
      updatedAt: Number(row.updated_at),
    })),
    next: rows.length > TEAM_PAGE_SIZE && last ? `${Number(last.created_at)}.${last.id}` : null,
  });
}

// PUT is an upsert: sharing the same meeting again replaces its note and
// keeps its place in the list.
async function putNote(request, teamID, noteID, env, reply) {
  const { failure } = await member(request, teamID, env, reply);
  if (failure) return failure;
  // Per client as well as per team, so making more teams doesn't buy more
  // write capacity. The IP is used by the limiter only and never stored.
  const clientKey = request.headers.get("cf-connecting-ip") ?? "local-development";
  for (const key of [clientKey, `team:${teamID}`]) {
    const limit = await env.CREATE_RATE_LIMITER.limit({ key });
    if (!limit.success) return reply.error("Too many notes at once. Try again shortly.", 429);
  }
  const { body, failure: badBody } = await readJSON(request, reply);
  if (badBody) return badBody;
  const invalid = validateNote(body);
  if (invalid) return reply.error(invalid, 400);

  const now = Math.floor(Date.now() / 1000);
  const existing = await env.DB.prepare(
    "SELECT id FROM team_notes WHERE team_id = ?1 AND id = ?2",
  ).bind(teamID, noteID).first();
  if (existing) {
    await env.DB.prepare(
      `UPDATE team_notes SET nonce = ?3, ciphertext = ?4, updated_at = ?5, expires_at = ?6
       WHERE team_id = ?1 AND id = ?2`,
    ).bind(teamID, noteID, body.nonce, body.ciphertext, now, now + TEAM_NOTE_LIFETIME_SECONDS).run();
    return reply.json({ id: noteID, updated: true }, 200);
  }
  const count = await env.DB.prepare(
    "SELECT count(*) AS n FROM team_notes WHERE team_id = ?1 AND expires_at > ?2",
  ).bind(teamID, now).first();
  if (Number(count?.n ?? 0) >= MAX_TEAM_NOTES) {
    return reply.error(`This team page is full (${MAX_TEAM_NOTES} notes). Remove old notes to add more.`, 409);
  }
  // Two first shares of the same note can race past the lookup above; the
  // upsert makes the later one an update instead of a failed insert.
  await env.DB.prepare(
    `INSERT INTO team_notes (team_id, id, nonce, ciphertext, created_at, updated_at, expires_at)
     VALUES (?1, ?2, ?3, ?4, ?5, ?5, ?6)
     ON CONFLICT (team_id, id) DO UPDATE SET
       nonce = excluded.nonce, ciphertext = excluded.ciphertext,
       updated_at = excluded.updated_at, expires_at = excluded.expires_at`,
  ).bind(teamID, noteID, body.nonce, body.ciphertext, now, now + TEAM_NOTE_LIFETIME_SECONDS).run();
  return reply.json({ id: noteID, updated: false }, 201);
}

async function deleteNote(request, teamID, noteID, env, reply) {
  const { failure } = await member(request, teamID, env, reply);
  if (failure) return failure;
  await env.DB.prepare("DELETE FROM team_notes WHERE team_id = ?1 AND id = ?2")
    .bind(teamID, noteID).run();
  return reply.empty();
}

/// Returns a Response for a team API route, or null when the method doesn't fit.
export async function handleTeam(route, request, env, url, reply) {
  const method = request.method;
  if (route.action === "create" && method === "POST") return createTeam(request, env, reply);
  if (route.action === "team" && method === "GET") return readTeam(request, route.teamID, env, reply);
  if (route.action === "notes" && method === "GET") return listNotes(request, route.teamID, env, reply, url);
  if (route.action === "note" && method === "PUT") return putNote(request, route.teamID, route.noteID, env, reply);
  if (route.action === "note" && method === "DELETE") return deleteNote(request, route.teamID, route.noteID, env, reply);
  return null;
}

// ---- Teams for Sync accounts (/api/sync/teams) -----------------------------
//
// A team is Sync accounts sharing a space. These routes sit behind a signed-in
// account (session cookie on app.meetmouse.com, Bearer session from the Mac)
// and the rules in entitlement.js; the team's own access token, derived from
// the secret, travels in X-Team-Access because Authorization carries the
// session. The server still never sees the secret or anything readable.
//
//   POST /api/sync/teams                   create (needs active Sync)
//   GET  /api/sync/teams/<id>              name (sealed) + note count  } web app,
//   GET  /api/sync/teams/<id>/notes?before= sealed notes, newest first } Sync read
//   POST /api/sync/teams/<id>/claim        free year of Sync for a member of a
//                                          team in use before Sync (migration 0007)

export function syncTeamRoute(pathname) {
  if (pathname === "/api/sync/teams") return { action: "create" };
  let match = pathname.match(new RegExp(`^/api/sync/teams/(${ID})$`));
  if (match) return { action: "team", teamID: match[1] };
  match = pathname.match(new RegExp(`^/api/sync/teams/(${ID})/notes$`));
  if (match) return { action: "notes", teamID: match[1] };
  match = pathname.match(new RegExp(`^/api/sync/teams/(${ID})/claim$`));
  if (match) return { action: "claim", teamID: match[1] };
  return null;
}

const teamHeader = (request, teamID, env, reply) =>
  memberByToken(request.headers.get("x-team-access") ?? "", teamID, env, reply);

const changes = result => Number(result?.meta?.changes ?? result?.changes ?? 0);

// Eligibility is fixed in the database, not by config: migration 0007 lists
// the teams that existed and had shared a note when it ran
// (team_grant_teams). Legacy create stays open for license holders, so a
// team made after that is never eligible, however it was made. The server
// doesn't know who joined a team, so TEAM_GRANT_SEATS per team bounds it.
async function claimFreeYear(request, teamID, env, account, reply, time) {
  const { team, failure } = await teamHeader(request, teamID, env, reply);
  if (failure) return failure;
  const eligible = await env.DB.prepare("SELECT cutoff FROM team_grant_teams WHERE team_id = ?1")
    .bind(teamID).first();
  if (!eligible || Number(team.created_at) >= Number(eligible.cutoff)) {
    return reply.error("The free year is for teams that were sharing notes before Sync. This team isn't one of them.", 403);
  }
  const existing = await env.DB.prepare("SELECT until FROM sync_grants WHERE account_id = ?1")
    .bind(account.accountID).first();
  if (existing) return grantReply(existing, false, reply, time);
  const until = time + TEAM_GRANT_DAYS * 24 * 60 * 60;
  // One statement, so two claims can't both take the last seat; the primary
  // key keeps it to one per account.
  const inserted = await env.DB.prepare(
    `INSERT INTO sync_grants (account_id, until, reason, team_id, created_at)
     SELECT ?1, ?2, 'team', ?3, ?4
     WHERE (SELECT count(*) FROM sync_grants WHERE team_id = ?3) < ?5
     ON CONFLICT (account_id) DO NOTHING`,
  ).bind(account.accountID, until, teamID, time, teamGrantSeats(env)).run();
  const row = await env.DB.prepare("SELECT until FROM sync_grants WHERE account_id = ?1")
    .bind(account.accountID).first();
  if (!row) return reply.error("Every free seat for this team has been claimed.", 409);
  return grantReply(row, changes(inserted) > 0, reply, time);
}

// A claim never answers with a year that's already over: that account had
// its free year.
function grantReply(row, claimed, reply, time) {
  const until = Number(row.until);
  if (until <= time) return reply.error("You've had your free year of Sync. It ended, so Sync needs a subscription now.", 410);
  return reply.json({ until, claimed }, claimed ? 201 : 200);
}

/// `subscription` is the account's effective subscription (accounts.js
/// accountSubscription). Returns a Response, or null for an unknown path.
export async function handleSyncTeam(route, request, env, url, account, subscription, reply, time) {
  const method = request.method;
  const access = teamAccess(subscription, time, env);
  if (route.action === "create" && method === "POST") {
    if (!access.create) return reply.error("Starting a team is part of Sync. Turn on Sync first.", 402);
    const limit = await env.CREATE_RATE_LIMITER.limit({ key: `account:${account.accountID}` });
    if (!limit.success) return reply.error("Too many requests. Try again shortly.", 429);
    return insertTeam(request, env, reply);
  }
  if (route.action === "claim" && method === "POST") {
    return claimFreeYear(request, route.teamID, env, account, reply, time);
  }
  if ((route.action === "team" || route.action === "notes") && method === "GET") {
    if (!access.read) return reply.error("Sync isn't active on this account.", 402);
    if (route.action === "team") return readTeam(request, route.teamID, env, reply, teamHeader);
    return listNotes(request, route.teamID, env, reply, url, teamHeader);
  }
  return reply.error("Method not allowed.", 405);
}

export const EMPTY_TEAM_LIFETIME_SECONDS = 90 * 24 * 60 * 60;

// Daily: drop expired notes, then teams that hold no notes and are older
// than 90 days (never used, or everything on them expired), so abandoned
// teams don't accumulate.
export async function sweepExpiredTeamNotes(env, now) {
  await env.DB.prepare("DELETE FROM team_notes WHERE expires_at <= ?1").bind(now).run();
  await env.DB.prepare(
    `DELETE FROM teams WHERE created_at <= ?1
       AND NOT EXISTS (SELECT 1 FROM team_notes WHERE team_notes.team_id = teams.id)`,
  ).bind(now - EMPTY_TEAM_LIFETIME_SECONDS).run();
}
