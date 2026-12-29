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
