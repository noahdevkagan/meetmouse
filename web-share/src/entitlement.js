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
