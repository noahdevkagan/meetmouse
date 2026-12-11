-- Mouse+Rhino Sync storage. The sealed bytes live in R2 (SYNC_BUCKET, key
-- sync/<account_id>/<app>/<item_id>/<seq of the write>); D1 keeps only what the server needs
-- to hand out changes: no titles, no file names, no plaintext of any kind.
-- item_id is chosen by the app (an HMAC of the meeting under the account
-- key), so it says nothing about the meeting either.
CREATE TABLE sync_items (
    account_id TEXT NOT NULL,
    app TEXT NOT NULL CHECK (app IN ('meetmouse', 'rhino')),
    item_id TEXT NOT NULL,
    -- 1 on first upload, +1 on every replace or delete. Last write wins.
    version INTEGER NOT NULL,
    size INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    deleted INTEGER NOT NULL DEFAULT 0,
    -- The account's change counter at the last write: "changes since
    -- cursor N" is every row with seq > N, deletes included.
    seq INTEGER NOT NULL,
    PRIMARY KEY (account_id, app, item_id)
);

CREATE INDEX sync_items_changes ON sync_items (account_id, app, seq);

-- One counter per account, bumped by every write (RETURNING the new value).
CREATE TABLE sync_cursors (
    account_id TEXT PRIMARY KEY NOT NULL,
    seq INTEGER NOT NULL
);

-- The account key, sealed on the Mac with a key derived from the recovery
-- key the person saved. Opaque JSON to the server; it can't open it.
CREATE TABLE sync_key_envelopes (
    account_id TEXT PRIMARY KEY NOT NULL,
    envelope TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
);
