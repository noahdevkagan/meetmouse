// Sign-in email. Nothing in this repo or the Rhino site sent email before
// Sync, so all sending goes through sendEmail() and the provider is chosen
// by EMAIL_PROVIDER:
//   "resend" – POST https://api.resend.com/emails with RESEND_API_KEY,
//              from EMAIL_FROM (a verified sender, e.g. "MeetMouse <hi@meetmouse.com>").
//   "test"   – keeps messages on env.SENT_EMAILS (tests and local dev only).
// Anything else (including unset) fails closed: sign-in returns 503.

export class EmailNotConfigured extends Error {}

export async function sendEmail(env, message) {
  const provider = env.EMAIL_PROVIDER ?? "";
  if (provider === "test") {
    env.SENT_EMAILS ??= [];
    env.SENT_EMAILS.push(message);
    return;
  }
  if (provider === "resend" && env.RESEND_API_KEY && env.EMAIL_FROM) {
    const reply = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: {
        Authorization: `Bearer ${env.RESEND_API_KEY}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        from: env.EMAIL_FROM,
        to: [message.to],
        subject: message.subject,
        text: message.text,
        html: message.html,
      }),
    });
    if (!reply.ok) throw new Error(`Email provider returned ${reply.status}`);
    return;
  }
  throw new EmailNotConfigured("EMAIL_PROVIDER is not configured");
}

function escapeHTML(value) {
  return String(value).replace(/[&<>"']/g, character => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;",
  })[character]);
}

export function signInEmail({ to, code, link, app }) {
  const product = app === "rhino" ? "Rhino" : "MeetMouse";
  const subject = `${code} is your ${product} sign-in code`;
  const text = [
    `Your ${product} sign-in code is ${code}`,
    "",
    "Type it in the app, or open this link on the Mac you're signing in on:",
    link,
    "",
    "The code and link work once and expire in 15 minutes.",
    "If you didn't ask to sign in, ignore this email.",
  ].join("\n");
  const html = `<!doctype html><html><body style="font-family:-apple-system,system-ui,sans-serif;color:#1d1d1f">
<p>Your ${product} sign-in code is</p>
<p style="font-size:28px;font-weight:600;letter-spacing:4px">${escapeHTML(code)}</p>
<p>Type it in the app, or <a href="${escapeHTML(link)}">sign in with this link</a> on the Mac you're signing in on.</p>
<p style="color:#6e6e73">The code and link work once and expire in 15 minutes. If you didn't ask to sign in, ignore this email.</p>
</body></html>`;
  return { to, subject, text, html };
}
