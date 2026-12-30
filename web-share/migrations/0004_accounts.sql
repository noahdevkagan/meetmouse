-- Mouse+Rhino Sync: accounts, email sign-in, Stripe subscriptions.
-- One account and one subscription cover both MeetMouse and Rhino.
-- Every secret (login link, code, app grant, session) is stored only as a
-- SHA-256 hash; the raw values exist in the email and on the device.
CREATE TABLE accounts (
    id TEXT PRIMARY KEY NOT NULL,
    email TEXT NOT NULL UNIQUE,
    created_at INTEGER NOT NULL
);

-- One row per sign-in attempt. The link token and the 6-digit code both
-- redeem the same row, once, within 15 minutes. `challenge` is the app's
-- SHA-256(verifier) so a meetmouse:// or rhino:// redirect can't be
-- redeemed by another app that registered the same scheme.
CREATE TABLE login_tokens (
    id TEXT PRIMARY KEY NOT NULL,
    email TEXT NOT NULL,
    token_hash TEXT NOT NULL UNIQUE,
    code_hash TEXT NOT NULL,
    app TEXT NOT NULL,
    return_url TEXT,
    challenge TEXT,
    -- First 4 hex chars of SHA-256(ip|email): enough to cap one requester
    -- per address without storing anything that identifies the IP.
    requester TEXT NOT NULL DEFAULT '',
    attempts INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL,
    expires_at INTEGER NOT NULL,
    used_at INTEGER,
    grant_hash TEXT UNIQUE,
    grant_expires_at INTEGER,
    grant_used_at INTEGER
);

CREATE INDEX login_tokens_email ON login_tokens (email, created_at DESC);
CREATE INDEX login_tokens_expires_at ON login_tokens (expires_at);

CREATE TABLE devices (
    id TEXT PRIMARY KEY NOT NULL,
    account_id TEXT NOT NULL,
    app TEXT NOT NULL CHECK (app IN ('meetmouse', 'rhino', 'web')),
    name TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    last_seen INTEGER NOT NULL
);

CREATE INDEX devices_account ON devices (account_id);

CREATE TABLE sessions (
    token_hash TEXT PRIMARY KEY NOT NULL,
    account_id TEXT NOT NULL,
    device_id TEXT,
    created_at INTEGER NOT NULL,
    expires_at INTEGER NOT NULL,
    last_used_at INTEGER NOT NULL
);

CREATE INDEX sessions_account ON sessions (account_id);
CREATE INDEX sessions_expires_at ON sessions (expires_at);

-- The account's current subscription (a resubscribe replaces the row).
-- `event_created_at` is the newest Stripe event applied, so a late,
-- out-of-order webhook can't roll the status back.
CREATE TABLE subscriptions (
    account_id TEXT PRIMARY KEY NOT NULL,
    stripe_customer_id TEXT UNIQUE,
    stripe_subscription_id TEXT UNIQUE,
    plan TEXT CHECK (plan IS NULL OR plan IN ('monthly', 'annual')),
    status TEXT NOT NULL,
    current_period_end INTEGER,
    cancel_at_period_end INTEGER NOT NULL DEFAULT 0,
    past_due_since INTEGER,
    founder INTEGER NOT NULL DEFAULT 0,
    event_created_at INTEGER NOT NULL DEFAULT 0,
    updated_at INTEGER NOT NULL
);

-- Stripe retries webhooks; each event is applied once.
CREATE TABLE stripe_events (
    id TEXT PRIMARY KEY NOT NULL,
    type TEXT NOT NULL,
    received_at INTEGER NOT NULL
);
