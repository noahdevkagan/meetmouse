// Sign-in email. Nothing in this repo or the Rhino site sent email before
// Sync, so all sending goes through sendEmail() and the provider is chosen
// by EMAIL_PROVIDER:
//   "sendfox" (default) – SendFox transactional API:
//              POST https://api.sendfox.com/transactional/emails
//              Authorization: Bearer SENDFOX_API_KEY (a token with the
//              transactional:send scope), from EMAIL_FROM on a domain verified
//              in SendFox. Idempotency-Key = the login token id, so a retried
//              request never sends a second email.
//   "test"   – keeps messages on env.SENT_EMAILS (tests and local dev only).
// Missing key or sender fails closed: sign-in returns 503.

export const SENDFOX_TRANSACTIONAL_URL = "https://api.sendfox.com/transactional/emails";

export class EmailNotConfigured extends Error {}

export async function sendEmail(env, message, { idempotencyKey } = {}) {
  const provider = env.EMAIL_PROVIDER || "sendfox";
  if (provider === "test") {
    env.SENT_EMAILS ??= [];
    env.SENT_EMAILS.push({ ...message, idempotencyKey });
    return { id: `tm_test_${env.SENT_EMAILS.length}` };
  }
  if (provider === "sendfox" && env.SENDFOX_API_KEY && env.EMAIL_FROM) {
    const reply = await fetch(SENDFOX_TRANSACTIONAL_URL, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${env.SENDFOX_API_KEY}`,
        "Content-Type": "application/json",
        Accept: "application/json",
        ...(idempotencyKey ? { "Idempotency-Key": idempotencyKey } : {}),
      },
      body: JSON.stringify({
        from: env.EMAIL_FROM,
        to: [message.to],
        subject: message.subject,
        text: message.text,
        html: message.html,
        tag: "sync-sign-in",
      }),
    });
    if (!reply.ok) throw new Error(`SendFox returned ${reply.status}`);
    const body = await reply.json().catch(() => ({}));
    return { id: body?.id ?? null };
  }
  throw new EmailNotConfigured("Email sending is not configured");
}

function escapeHTML(value) {
  return String(value).replace(/[&<>"']/g, character => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;",
  })[character]);
}

export function signInEmail({ to, code, link, app }) {
  const product = app === "rhino" ? "Rhino" : app === "web" ? "Mouse+Rhino Sync" : "MeetMouse";
  const where = app === "web" ? "on the page" : "in the app";
  const device = app === "web" ? "in the browser" : "on the Mac";
  const subject = `${code} is your ${product} sign-in code`;
  const text = [
    `Your ${product} sign-in code is ${code}`,
    "",
    `Type it ${where}, or open this link ${device} you're signing in on:`,
    link,
    "",
    "The code and link work once and expire in 15 minutes.",
    "If you didn't ask to sign in, ignore this email.",
  ].join("\n");
  const html = `<!doctype html><html><body style="font-family:-apple-system,system-ui,sans-serif;color:#1d1d1f">
<p>Your ${product} sign-in code is</p>
<p style="font-size:28px;font-weight:600;letter-spacing:4px">${escapeHTML(code)}</p>
<p>Type it ${where}, or <a href="${escapeHTML(link)}">sign in with this link</a> ${device} you're signing in on.</p>
<p style="color:#6e6e73">The code and link work once and expire in 15 minutes. If you didn't ask to sign in, ignore this email.</p>
</body></html>`;
  return { to, subject, text, html };
}
