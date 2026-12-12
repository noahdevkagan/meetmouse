-- Sync web app (PR 3 review).
--
-- When Sync really lapsed: set by the webhook when a subscription leaves
-- active/trialing/past_due, cleared when it is live again. The 30-day read
-- window counts from here, not from updated_at (which any later update moves).
ALTER TABLE subscriptions ADD COLUMN lapsed_at INTEGER;

-- One-time Mac → browser pairing. The Mac seals the items key under a random
-- secret that only travels in the pairing link's fragment; the server holds
-- the sealed bytes for 10 minutes and hands them out once, to the same
-- account. Opaque to the server.
CREATE TABLE sync_pairings (
    id TEXT PRIMARY KEY NOT NULL,
    account_id TEXT NOT NULL,
    wrapped TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    expires_at INTEGER NOT NULL
);

CREATE INDEX sync_pairings_account ON sync_pairings (account_id, expires_at);
