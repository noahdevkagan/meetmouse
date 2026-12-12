-- Teams folded into Mouse+Rhino Sync (PR 5).
--
-- Comped Sync: one free year for each member of a team made before Sync
-- (the old $40 team license). Counted as an active subscription by
-- entitlement.js `effectiveSubscription`. One per account, ever; `team_id`
-- caps how many accounts one team can claim for (TEAM_GRANT_SEATS).
CREATE TABLE sync_grants (
    account_id TEXT PRIMARY KEY NOT NULL,
    until INTEGER NOT NULL,
    reason TEXT NOT NULL,
    team_id TEXT,
    created_at INTEGER NOT NULL
);

CREATE INDEX sync_grants_team ON sync_grants (team_id);
