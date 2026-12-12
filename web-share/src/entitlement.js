// Who gets Sync. One rule for both apps:
//   trialing or active                 → entitled
//   past_due, within the grace window  → entitled (Stripe is still retrying the card)
//   anything else (canceled, unpaid, incomplete, none) → not entitled
// Grace is SYNC_GRACE_DAYS (default 3) after the first failed payment.
// As a backstop against a lost renewal webhook, a period that ended more
// than the grace window ago no longer counts, whatever the stored status.
export const DEFAULT_GRACE_DAYS = 3;

export function graceSeconds(env) {
  const days = Number(env?.SYNC_GRACE_DAYS ?? DEFAULT_GRACE_DAYS);
  return (Number.isFinite(days) && days >= 0 ? days : DEFAULT_GRACE_DAYS) * 24 * 60 * 60;
}

export function entitlement(subscription, now, env) {
  if (!subscription) return { entitled: false, renewsAt: null };
  const grace = graceSeconds(env);
  const periodEnd = subscription.current_period_end === null || subscription.current_period_end === undefined
    ? null : Number(subscription.current_period_end);
  const renewsAt = periodEnd;
  if (periodEnd !== null && now > periodEnd + grace) return { entitled: false, renewsAt };
  switch (subscription.status) {
    case "active":
    case "trialing":
      return { entitled: true, renewsAt };
    case "past_due": {
      const since = subscription.past_due_since === null || subscription.past_due_since === undefined
        ? null : Number(subscription.past_due_since);
      return { entitled: since !== null && now < since + grace, renewsAt };
    }
    default:
      return { entitled: false, renewsAt };
  }
}

// Synced data after Sync lapses: writes stop the moment the account is no
// longer entitled, reads (download, export, restore) carry on for
// READ_AFTER_LAPSE_DAYS so nobody loses their notes to a failed card.
export const READ_AFTER_LAPSE_DAYS = 30;

// Statuses Stripe can still bill or that grant Sync; leaving them is a lapse.
export const LIVE_STATUSES = new Set(["active", "trialing", "past_due"]);

const num = value => (value === null || value === undefined ? null : Number(value));

/// When the account stopped being entitled (seconds), or null if it never
/// had Sync (no subscription, or a first payment that never went through:
/// incomplete / incomplete_expired get no read window).
///   lapsed_at          set by the webhook on a real move out of a live
///                      status, kept until the subscription is live again
///   active / trialing  past the period end (lost renewal webhook):
///                      period end + grace
///   past_due           grace after the first failure (or the period end)
///   canceled / unpaid  with no lapsed_at (rows from before it existed):
///                      period end + grace
export function lapsedAt(subscription, env) {
  if (!subscription) return null;
  const stored = num(subscription.lapsed_at);
  if (stored !== null) return stored;
  const grace = graceSeconds(env);
  const periodEnd = num(subscription.current_period_end);
  const pastDue = num(subscription.past_due_since);
  switch (subscription.status) {
    case "past_due": {
      const ends = [pastDue, periodEnd].filter(value => value !== null).map(value => value + grace);
      return ends.length ? Math.min(...ends) : null;
    }
    case "active":
    case "trialing":
    case "canceled":
    case "unpaid":
    case "paused":
      return periodEnd === null ? null : periodEnd + grace;
    default:
      return null;
  }
}

/// lapsed_at to store when a subscription moves from `previous` to `status`
/// (applySubscription). Live again → null; a fresh lapse → when it happened.
export function nextLapsedAt(previous, status, time, env) {
  if (LIVE_STATUSES.has(status)) return null;
  if (num(previous?.lapsed_at) !== null) return num(previous.lapsed_at);
  if (!previous || !LIVE_STATUSES.has(previous.status)) return null;
  // A card that kept failing stopped Sync when the grace ran out, not when
  // Stripe finally gave up.
  const pastDue = previous.status === "past_due" ? num(previous.past_due_since) : null;
  return pastDue === null ? time : Math.min(time, pastDue + graceSeconds(env));
}

/// { write, read } for the sync storage API.
export function syncAccess(subscription, now, env) {
  if (entitlement(subscription, now, env).entitled) return { write: true, read: true };
  const lapsed = lapsedAt(subscription, env);
  const read = lapsed !== null && now <= lapsed + READ_AFTER_LAPSE_DAYS * 24 * 60 * 60;
  return { write: false, read };
}

// ---- Comped Sync (teams from before Sync) ---------------------------------
//
// Teams are part of Sync now. Members of a team made with the old $40 team
// license get one free year of Sync each (sync_grants, migration 0007). A
// live grant counts as an active subscription that ends at `until`, so the
// same lapse and 30-day read rules apply when it runs out.
export const TEAM_GRANT_DAYS = 365;
export const DEFAULT_TEAM_GRANT_SEATS = 25;

/// The subscription row the rules above should judge: the real one while
/// it grants Sync, else a live grant, else whichever lapsed later.
export function effectiveSubscription(subscription, grant, now, env) {
  const until = num(grant?.until);
  if (until === null) return subscription ?? null;
  if (subscription && entitlement(subscription, now, env).entitled) return subscription;
  // A free year ends on the day, with no card-retry grace: once it's over
  // it reads as canceled at `until`, so the 30-day read window starts there.
  const over = until <= now;
  const comp = {
    status: over ? "canceled" : "active",
    current_period_end: until,
    past_due_since: null,
    lapsed_at: over ? until : null,
    comp: true,
  };
  if (until > now || !subscription) return comp;
  const real = lapsedAt(subscription, env);
  return real !== null && real > lapsedAt(comp, env) ? subscription : comp;
}

/// What a Sync account may do with team spaces. A team is Sync accounts
/// sharing a space: creating one from an account takes active Sync, and the
/// web app's Team tab reads like the rest of the synced data (30 days on
/// after a lapse). Team pages (/t/) and the Mac's own Team tab don't go
/// through accounts and are unchanged.
export function teamAccess(subscription, now, env) {
  const access = syncAccess(subscription, now, env);
  return { create: access.write, read: access.read };
}

/// Seats one old team can claim free years for.
export function teamGrantSeats(env) {
  const seats = Number(env?.TEAM_GRANT_SEATS ?? DEFAULT_TEAM_GRANT_SEATS);
  return Number.isInteger(seats) && seats >= 0 ? seats : DEFAULT_TEAM_GRANT_SEATS;
}

/// Teams created before this time (unix seconds, TEAM_GRANT_CUTOFF) are
/// "from before Sync". Unset → no free years on offer.
export function teamGrantCutoff(env) {
  const cutoff = Number(env?.TEAM_GRANT_CUTOFF);
  return Number.isInteger(cutoff) && cutoff > 0 ? cutoff : null;
}
