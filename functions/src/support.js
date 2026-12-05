'use strict';
// Contact Support delivery: a ticket the app saved in Firestore is emailed
// to the church office (office@gaccchurch.org) by a Cloud Function.
//
//   support_tickets/{id}   written by the app (firestore.rules: the user's
//                          own uid, message 1..5000 chars, rate-limited with
//                          support_rate/{uid}); never readable by others.
//   support_messages/{id}  the same from app versions before 1.0.2.
//
// Delivery state lives on the ticket itself (server-only fields):
//   emailStatus  pending → sending → sent | failed | gave_up
//   emailAttempts, emailError (code only), emailMessageId, emailSentAt,
//   emailNextAttemptAt, emailLeaseUntil.
// A ticket is NEVER deleted or changed back because delivery failed: the
// ticket stays saved and the retry job tries again (backoff, max attempts).
// "sent" is written only after the SMTP server accepted the message.
//
// One sender at a time per ticket: a short lease taken in a transaction, so
// the create trigger, its own retries and the retry job never send twice.
// SMTP credentials are Secret Manager values on the server; nothing about
// the mail provider ever reaches the app.

const { FieldValue, Timestamp } = require('firebase-admin/firestore');

const SUPPORT_DEFAULTS = {
  to: 'office@gaccchurch.org',
  maxAttempts: 6,
  // Delay before attempt n+1 (after n failures): 2, 10, 30, 120, 360 min.
  backoffMinutes: [2, 10, 30, 120, 360],
  leaseMs: 2 * 60 * 1000,
  batch: 20,
};

const COLLECTIONS = ['support_tickets', 'support_messages'];

class SupportConfigError extends Error {}

// HTML tags typed by a user are removed (Gmail must never show "<b>"):
// <script>/<style> blocks with their content, then any <tag ...> or </tag>.
// Text like "price < 5 > 3" is not a tag and is kept. Everything left is
// still HTML-escaped when put into the HTML part.
const stripTags = (v) => String(v == null ? '' : v)
  .replace(/<(script|style)\b[^>]*>[\s\S]*?<\/\1\s*>/gi, '')
  .replace(/<\/?[a-zA-Z][^<>]*>/g, '')
  .replace(/<!--[\s\S]*?-->/g, '');
const clean = (v, max) => stripTags(v).replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, '').trim().slice(0, max);
// Header-safe (no CR/LF, so no header injection through the subject).
const oneLine = (v, max) => clean(v, max).replace(/\s+/g, ' ').trim();
const looksLikeEmail = (v) => /^[^\s@<>()",;:]+@[^\s@<>()",;:]+\.[^\s@<>()",;:]+$/.test(v);

/** HTML-escapes user text (the only way user input reaches the HTML). */
function escapeHtml(v) {
  return String(v == null ? '' : v)
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
}

/** "November 28, 2026 at 4:36 AM CST" (US Central, like the prayer day). */
function readableDate(date) {
  if (!date) return 'Unknown';
  try {
    const parts = Object.fromEntries(new Intl.DateTimeFormat('en-US', {
      timeZone: 'America/Chicago', year: 'numeric', month: 'long', day: 'numeric',
      hour: 'numeric', minute: '2-digit', hour12: true, timeZoneName: 'short',
    }).formatToParts(date).map((p) => [p.type, p.value]));
    return `${parts.month} ${parts.day}, ${parts.year} at ${parts.hour}:${parts.minute} ${parts.dayPeriod} ${parts.timeZoneName}`;
  } catch (_) {
    return date.toISOString();
  }
}

const BRAND = { navy: '#1B2A4A', navyDark: '#131F37', gold: '#C9A24B', bg: '#F1F5F9', text: '#0F172A', muted: '#64748B', line: '#E2E8F0' };

/** One label / value row of the details table (values already escaped). */
const row = (label, valueHtml) => `
              <tr>
                <td style="padding:8px 0;border-bottom:1px solid ${BRAND.line};font:600 12px/18px Arial,Helvetica,sans-serif;color:${BRAND.muted};text-transform:uppercase;letter-spacing:.4px;width:120px;vertical-align:top;">${label}</td>
                <td style="padding:8px 0;border-bottom:1px solid ${BRAND.line};font:14px/20px Arial,Helvetica,sans-serif;color:${BRAND.text};vertical-align:top;word-break:break-word;">${valueHtml}</td>
              </tr>`;

/** The HTML body: table layout + inline CSS (Gmail, Outlook, mobile). */
function buildHtml({ id, name, email, phone, platform, appVersion, uid, subject, message, received, canReply }) {
  const e = escapeHtml;
  const shortId = e(id.slice(0, 8).toUpperCase());
  const sender = name ? e(name) : '<span style="color:#94A3B8;">No name given</span>';
  const emailHtml = canReply
    ? `<a href="mailto:${e(email)}" style="color:${BRAND.navy};text-decoration:underline;">${e(email)}</a>`
    : '<span style="color:#94A3B8;">No email on the account</span>';
  const app = [appVersion, platform].filter(Boolean).map(e).join(' &middot; ') || '&ndash;';
  // Escape first, then keep the user's line breaks.
  const body = e(message).replace(/\r\n|\r|\n/g, '<br>');
  const replyHref = canReply
    ? `mailto:${encodeURIComponent(email)}?subject=${encodeURIComponent(`Re: ${subject} (#${id.slice(0, 8).toUpperCase()})`)}`
    : null;
  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="x-apple-disable-message-reformatting">
<title>New Support Request</title>
</head>
<body style="margin:0;padding:0;background:${BRAND.bg};-webkit-text-size-adjust:100%;">
  <div style="display:none;max-height:0;overflow:hidden;opacity:0;">New support request from ${sender.startsWith('<') ? 'a user' : sender} &ndash; ticket ${shortId}</div>
  <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="background:${BRAND.bg};">
    <tr>
      <td align="center" style="padding:24px 12px;">
        <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="max-width:600px;background:#FFFFFF;border-radius:12px;overflow:hidden;border:1px solid ${BRAND.line};">
          <tr>
            <td style="background:${BRAND.navy};padding:22px 28px;border-bottom:4px solid ${BRAND.gold};">
              <div style="font:800 20px/26px Arial,Helvetica,sans-serif;color:#FFFFFF;letter-spacing:.5px;">GPS PARA EL CIELO</div>
              <div style="font:13px/18px Arial,Helvetica,sans-serif;color:${BRAND.gold};margin-top:2px;">Global Alliance of Christian Churches</div>
            </td>
          </tr>
          <tr>
            <td style="padding:28px 28px 8px;">
              <div style="display:inline-block;background:#FEF3C7;color:#92400E;font:700 11px/16px Arial,Helvetica,sans-serif;text-transform:uppercase;letter-spacing:.6px;padding:4px 10px;border-radius:999px;">Ticket ${shortId}</div>
              <h1 style="margin:12px 0 4px;font:800 24px/30px Arial,Helvetica,sans-serif;color:${BRAND.navy};">New Support Request</h1>
              <p style="margin:0;font:14px/20px Arial,Helvetica,sans-serif;color:${BRAND.muted};">Sent from the Contact Support form in the GPS Para El Cielo app.</p>
            </td>
          </tr>
          <tr>
            <td style="padding:16px 28px 4px;">
              <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0">${row('From', sender)}${row('Email', emailHtml)}${phone ? row('Phone', e(phone)) : ''}${row('Subject', e(subject))}${row('Submitted', e(received))}${row('Ticket ID', `<span style="font-family:Consolas,Menlo,monospace;font-size:13px;">${e(id)}</span>`)}
              </table>
            </td>
          </tr>
          <tr>
            <td style="padding:20px 28px 8px;">
              <div style="font:600 12px/18px Arial,Helvetica,sans-serif;color:${BRAND.muted};text-transform:uppercase;letter-spacing:.4px;margin-bottom:8px;">Message</div>
              <div style="background:#F8FAFC;border:1px solid ${BRAND.line};border-left:4px solid ${BRAND.gold};border-radius:8px;padding:16px 18px;font:15px/23px Arial,Helvetica,sans-serif;color:${BRAND.text};word-break:break-word;">${body}</div>
            </td>
          </tr>
          <tr>
            <td style="padding:20px 28px 28px;">
              ${replyHref ? `<table role="presentation" cellpadding="0" cellspacing="0" border="0"><tr><td style="background:${BRAND.navy};border-radius:8px;"><a href="${e(replyHref)}" style="display:inline-block;padding:12px 22px;font:700 14px/18px Arial,Helvetica,sans-serif;color:#FFFFFF;text-decoration:none;">Reply to ${name ? e(name.split(' ')[0]) : 'the sender'}</a></td></tr></table>
              <p style="margin:14px 0 0;font:13px/19px Arial,Helvetica,sans-serif;color:${BRAND.muted};">Just press <strong>Reply</strong> in your email app: your answer goes straight to ${e(email)}.</p>`
    : `<p style="margin:0;font:13px/19px Arial,Helvetica,sans-serif;color:${BRAND.muted};">This user has no email address on file, so a reply cannot be sent by email. Their account ID is below.</p>`}
            </td>
          </tr>
          <tr>
            <td style="background:#F8FAFC;border-top:1px solid ${BRAND.line};padding:14px 28px;font:11px/17px Arial,Helvetica,sans-serif;color:#94A3B8;">
              App: ${app} &middot; User ID: ${e(uid) || '&ndash;'}<br>
              This message was sent automatically by GPS Para El Cielo. The ticket is stored securely in the app's database.
            </td>
          </tr>
        </table>
      </td>
    </tr>
  </table>
</body>
</html>`;
}

/**
 * The email for one ticket: branded HTML + a plain-text fallback, with
 * Reply-To set to the requester. Used by the create trigger AND the retry
 * job (both go through deliverTicket). All user text is escaped in HTML.
 */
function buildEmail(id, ticket, { to, from }) {
  const email = oneLine(ticket.email, 254);
  const name = oneLine(ticket.name, 100);
  const phone = oneLine(ticket.phone, 20);
  const platform = oneLine(ticket.platform, 20);
  const appVersion = oneLine(ticket.appVersion, 40);
  const uid = oneLine(ticket.uid, 128);
  const subject = oneLine(ticket.subject, 120) || 'Contact Support';
  const message = clean(ticket.message, 5000);
  const date = ticket.createdAt && typeof ticket.createdAt.toDate === 'function' ? ticket.createdAt.toDate() : null;
  const received = readableDate(date);
  const canReply = looksLikeEmail(email);
  const text = [
    'GPS PARA EL CIELO - New Support Request',
    '========================================',
    '',
    `From:      ${name || '(no name given)'}`,
    `Email:     ${email || '(no email on the account)'}`,
    ...(phone ? [`Phone:     ${phone}`] : []),
    `Subject:   ${subject}`,
    `Submitted: ${received}`,
    `Ticket ID: ${id}`,
    '',
    'Message:',
    '----------------------------------------',
    message,
    '----------------------------------------',
    '',
    canReply ? `Reply to this email to answer ${name || 'the sender'} directly (${email}).`
      : 'This user has no email address on file, so a reply cannot be sent by email.',
    '',
    `App: ${[appVersion, platform].filter(Boolean).join(' / ') || '-'} | User ID: ${uid || '-'}`,
  ].join('\n');
  return {
    from,
    to,
    ...(canReply ? { replyTo: name ? { name: name.replace(/[<>"]/g, ''), address: email } : email } : {}),
    subject: `New Support Request: ${subject} (#${id.slice(0, 8).toUpperCase()})`,
    text,
    html: buildHtml({ id, name, email, phone, platform, appVersion, uid, subject, message, received, canReply }),
  };
}

/** Takes the sending lease; null when the ticket is done or someone holds it. */
async function claim(db, ref, now, cfg) {
  return db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    if (!snap.exists) return null;
    const t = snap.data();
    const status = t.emailStatus || 'pending';
    if (status === 'sent' || status === 'gave_up') return null;
    const lease = t.emailLeaseUntil;
    if (status === 'sending' && lease && lease.toMillis() > now.getTime()) return null;
    const next = t.emailNextAttemptAt;
    if (status === 'failed' && next && next.toMillis() > now.getTime()) return null;
    if ((t.emailAttempts || 0) >= cfg.maxAttempts) {
      tx.update(ref, { emailStatus: 'gave_up' });
      return null;
    }
    tx.update(ref, {
      emailStatus: 'sending',
      emailLeaseUntil: Timestamp.fromMillis(now.getTime() + cfg.leaseMs),
      emailAttempts: FieldValue.increment(1),
    });
    return { ...t, emailAttempts: (t.emailAttempts || 0) + 1 };
  });
}

/**
 * Sends one ticket's email if it still needs sending. `send(mail)` is the
 * SMTP transport (nodemailer `sendMail`); it must throw on failure.
 * Returns {outcome: 'sent'|'failed'|'gave_up'|'skipped', error?}.
 */
async function deliverTicket({ db, ref, send, config = {}, now = new Date(), log = () => {} }) {
  const cfg = { ...SUPPORT_DEFAULTS, ...config };
  if (!cfg.from || !send) {
    // No mail account configured yet: keep the ticket waiting WITHOUT using
    // up an attempt, so it is sent as soon as the password is set.
    const snap = await ref.get();
    const status = snap.exists ? snap.get('emailStatus') : null;
    if (!snap.exists || status === 'sent' || status === 'gave_up') return { outcome: 'skipped' };
    if (status !== 'failed' || snap.get('emailError') !== 'not_configured') {
      await ref.update({ emailStatus: 'failed', emailError: 'not_configured' });
    }
    log({ event: 'support_email', outcome: 'not_configured', collection: ref.parent.id, ticket: ref.id });
    return { outcome: 'failed', error: 'not_configured' };
  }
  const ticket = await claim(db, ref, now, cfg);
  if (!ticket) return { outcome: 'skipped' };
  const attempt = ticket.emailAttempts;
  try {
    const info = await send(buildEmail(ref.id, ticket, cfg));
    await ref.update({
      emailStatus: 'sent',
      emailSentAt: Timestamp.fromDate(now),
      // The SMTP id looks like <x@host>: kept as is (not user text).
      emailMessageId: String((info && info.messageId) || '').replace(/[\r\n]/g, '').slice(0, 200) || null,
      emailError: FieldValue.delete(),
      emailNextAttemptAt: FieldValue.delete(),
      emailLeaseUntil: FieldValue.delete(),
    });
    // Ticket id and attempt only: no address, name or message in logs.
    log({ event: 'support_email', outcome: 'sent', collection: ref.parent.id, ticket: ref.id, attempt });
    return { outcome: 'sent' };
  } catch (e) {
    const error = errorCode(e);
    const last = attempt >= cfg.maxAttempts;
    const wait = cfg.backoffMinutes[Math.min(attempt - 1, cfg.backoffMinutes.length - 1)];
    await ref.update({
      emailStatus: last ? 'gave_up' : 'failed',
      emailError: error,
      emailNextAttemptAt: last ? FieldValue.delete() : Timestamp.fromMillis(now.getTime() + wait * 60000),
      emailLeaseUntil: FieldValue.delete(),
    });
    log({ event: 'support_email', outcome: last ? 'gave_up' : 'failed', collection: ref.parent.id, ticket: ref.id, attempt, error });
    return { outcome: last ? 'gave_up' : 'failed', error };
  }
}

/** A short, credential-free reason for the ticket and logs. */
function errorCode(e) {
  if (e instanceof SupportConfigError) return e.message;
  const code = e && (e.code || e.responseCode);
  if (code === 'EAUTH' || code === 535) return 'smtp_auth';
  if (['ECONNECTION', 'ETIMEDOUT', 'ESOCKET', 'EDNS', 'ECONNREFUSED'].includes(code)) return 'smtp_unreachable';
  if (typeof code === 'number') return `smtp_${code}`;
  if (typeof code === 'string') return `smtp_${code.toLowerCase().replace(/[^a-z0-9_]/g, '').slice(0, 30)}`;
  return 'smtp_error';
}

/**
 * Retry job: tickets still pending (trigger never ran), failed and due, or
 * stuck in "sending" past the lease. Oldest first, at most `batch` per run.
 */
async function retryPending({ db, send, config = {}, now = new Date(), log = () => {} }) {
  const cfg = { ...SUPPORT_DEFAULTS, ...config };
  const out = { sent: 0, failed: 0, gave_up: 0, skipped: 0 };
  for (const name of COLLECTIONS) {
    const snap = await db.collection(name)
      .where('emailStatus', 'in', ['pending', 'failed', 'sending'])
      .limit(cfg.batch).get();
    for (const doc of snap.docs) {
      const r = await deliverTicket({ db, ref: doc.ref, send, config: cfg, now, log });
      out[r.outcome] = (out[r.outcome] || 0) + 1;
    }
  }
  return out;
}

/**
 * Old app versions wrote support_messages without delivery fields: mark
 * them pending on creation so the same delivery (and retry) applies.
 */
async function markPending(ref) {
  await ref.set({ emailStatus: 'pending', emailAttempts: 0 }, { merge: true });
}

module.exports = { SUPPORT_DEFAULTS, COLLECTIONS, buildEmail, escapeHtml, stripTags, readableDate, deliverTicket, retryPending, markPending, errorCode };
