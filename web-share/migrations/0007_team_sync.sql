-- Teams folded into Mouse+Rhino Sync (PR 5).
--
-- Comped Sync: one free year for each member of a team that was in use
-- before Sync (the old $40 team license). Counted as an active subscription
-- by entitlement.js `effectiveSubscription`. One per account, ever; `team_id`
-- caps how many accounts one team can claim for (TEAM_GRANT_SEATS).
CREATE TABLE sync_grants (
    account_id TEXT PRIMARY KEY NOT NULL,
    until INTEGER NOT NULL,
    reason TEXT NOT NULL,
    team_id TEXT,
    created_at INTEGER NOT NULL
);

CREATE INDEX sync_grants_team ON sync_grants (team_id);

-- The teams whose members can claim that year, fixed when this migration
-- runs (apply it before deploying the Worker): teams that existed and had
-- at least one shared note at that moment. `cutoff` is that moment. The
-- account-free create (/api/teams/create) stays open for license holders,
-- so a team made later, or one that never shared a note, is never eligible.
-- The server doesn't record who joined a team or who shared which note, so
-- the per-team seat cap is what bounds one team's claims.
CREATE TABLE team_grant_teams (
    team_id TEXT PRIMARY KEY NOT NULL,
    cutoff INTEGER NOT NULL
);

INSERT INTO team_grant_teams (team_id, cutoff)
SELECT teams.id, CAST(strftime('%s', 'now') AS INTEGER)
FROM teams
WHERE teams.created_at < CAST(strftime('%s', 'now') AS INTEGER)
  AND EXISTS (
    SELECT 1 FROM team_notes
    WHERE team_notes.team_id = teams.id
      AND team_notes.created_at < CAST(strftime('%s', 'now') AS INTEGER)
  );
