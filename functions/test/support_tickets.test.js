'use strict';
// Contact Support delivery (src/support.js) against the Firestore emulator
// with a FAKE SMTP transport (no network: test/no_network.js).
const { test, before, beforeEach } = require('node:test');
const assert = require('node:assert/strict');
const { initializeApp, getApps } = require('firebase-admin/app');
const { getFirestore, Timestamp } = require('firebase-admin/firestore');
const { deliverTicket, retryPending, buildEmail, markPending, errorCode, escapeHtml, stripTags, readableDate } = require('../src/support');
const { cleanupUser } = require('../src/cleanup');

let db;
before(() => {
  if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error('Run with the Firestore emulator (npm test)');
  if (!getApps().length) initializeApp({ projectId: 'demo-gps-cielo-functions' });
  db = getFirestore();
});
beforeEach(async () => {
  for (const c of ['support_tickets', 'support_messages', 'support_rate', 'users']) await db.recursiveDelete(db.collection(c));
});

const NOW = new Date('2026-11-28T12:00:00Z');
const CFG = { to: 'office@gaccchurch.org', from: 'GPS Para El Cielo <office@gaccchurch.org>' };
const ticket = (over = {}) => ({
  uid: 'alice', email: 'alice@example.com', name: 'Alice Test', message: 'The map does not load.\nPlease help.',
  subject: 'Map', platform: 'android', appVersion: '1.0.2', status: 'open', emailStatus: 'pending',
  createdAt: Timestamp.fromDate(NOW), ...over,
});
const fakeSmtp = (fail) => {
  const f = async (mail) => {
    f.sent.push(mail);
    if (fail) { const e = new Error('nope'); Object.assign(e, fail); throw e; }
    return { messageId: `<m${f.sent.length}@test>` };
  };
  f.sent = [];
  return f;
};
const add = async (data, col = 'support_tickets') => {
  const ref = db.collection(col).doc();
  await ref.set(data);
  return ref;
};

test('a ticket is emailed to office@gaccchurch.org once and marked sent', async () => {
  const ref = await add(ticket());
  const send = fakeSmtp();
  const r = await deliverTicket({ db, ref, send, config: CFG, now: NOW });
  assert.equal(r.outcome, 'sent');
  assert.equal(send.sent.length, 1);
  assert.equal(send.sent[0].to, 'office@gaccchurch.org');
  assert.deepEqual(send.sent[0].replyTo, { name: 'Alice Test', address: 'alice@example.com' });
  assert.match(send.sent[0].html, /New Support Request/);
  assert.match(send.sent[0].text, /The map does not load/);
  assert.match(send.sent[0].text, new RegExp(ref.id));
  const t = (await ref.get()).data();
  assert.equal(t.emailStatus, 'sent');
  assert.equal(t.emailAttempts, 1);
  assert.equal(t.emailMessageId, '<m1@test>');
  // The trigger firing again (at-least-once delivery) never sends twice.
  assert.equal((await deliverTicket({ db, ref, send, config: CFG, now: NOW })).outcome, 'skipped');
  assert.equal(send.sent.length, 1);
});

test('SMTP failure: the ticket is kept, marked failed with a code, retried later with backoff', async () => {
  const ref = await add(ticket());
  const bad = fakeSmtp({ code: 'EAUTH', responseCode: 535 });
  const r = await deliverTicket({ db, ref, send: bad, config: CFG, now: NOW });
  assert.deepEqual(r, { outcome: 'failed', error: 'smtp_auth' });
  let t = (await ref.get()).data();
  assert.equal(t.emailStatus, 'failed');
  assert.equal(t.message, ticket().message, 'ticket content untouched');
  assert.ok(t.emailNextAttemptAt.toMillis() > NOW.getTime());
  // Not due yet: the retry job skips it.
  const good = fakeSmtp();
  let out = await retryPending({ db, send: good, config: CFG, now: new Date(NOW.getTime() + 60000) });
  assert.equal(out.sent, 0);
  // Due: sent.
  out = await retryPending({ db, send: good, config: CFG, now: new Date(NOW.getTime() + 3 * 60000) });
  assert.equal(out.sent, 1);
  t = (await ref.get()).data();
  assert.equal(t.emailStatus, 'sent');
  assert.equal(t.emailAttempts, 2);
  assert.equal(t.emailError, undefined);
});

test('not configured (no SMTP password): never claimed as sent, kept for retry', async () => {
  const ref = await add(ticket());
  const r = await deliverTicket({ db, ref, send: null, config: CFG, now: NOW });
  assert.deepEqual(r, { outcome: 'failed', error: 'not_configured' });
  assert.equal((await ref.get()).get('emailStatus'), 'failed');
  // Many retry runs without a password never use up the attempts...
  for (let i = 0; i < 10; i++) await retryPending({ db, send: null, config: CFG, now: new Date(NOW.getTime() + i * 3600e3) });
  assert.equal((await ref.get()).get('emailAttempts') || 0, 0);
  // ...so once the password is set, the ticket is sent.
  const send = fakeSmtp();
  const out = await retryPending({ db, send, config: CFG, now: new Date(NOW.getTime() + 11 * 3600e3) });
  assert.equal(out.sent, 1);
  assert.equal((await ref.get()).get('emailStatus'), 'sent');
});

test('gives up after maxAttempts, ticket still stored', async () => {
  const ref = await add(ticket());
  const bad = fakeSmtp({ code: 'ETIMEDOUT' });
  let now = NOW.getTime();
  for (let i = 0; i < 3; i++) {
    await deliverTicket({ db, ref, send: bad, config: { ...CFG, maxAttempts: 3 }, now: new Date(now) });
    now += 24 * 3600e3;
  }
  const t = (await ref.get()).data();
  assert.equal(t.emailStatus, 'gave_up');
  assert.equal(t.emailError, 'smtp_unreachable');
  assert.equal(bad.sent.length, 3);
  assert.equal((await deliverTicket({ db, ref, send: bad, config: CFG, now: new Date(now) })).outcome, 'skipped');
});

test('two senders at once (trigger + retry job): exactly one email', async () => {
  const ref = await add(ticket());
  const send = fakeSmtp();
  const results = await Promise.all([
    deliverTicket({ db, ref, send, config: CFG, now: NOW }),
    deliverTicket({ db, ref, send, config: CFG, now: NOW }),
  ]);
  assert.equal(send.sent.length, 1);
  assert.deepEqual(results.map((r) => r.outcome).sort(), ['sent', 'skipped']);
});

test('a sender that crashed mid-send: retried after the lease expires', async () => {
  const ref = await add(ticket({ emailStatus: 'sending', emailAttempts: 1, emailLeaseUntil: Timestamp.fromMillis(NOW.getTime() + 60000) }));
  const send = fakeSmtp();
  assert.equal((await retryPending({ db, send, config: CFG, now: NOW })).sent, 0);
  assert.equal((await retryPending({ db, send, config: CFG, now: new Date(NOW.getTime() + 120000) })).sent, 1);
  assert.equal((await ref.get()).get('emailStatus'), 'sent');
});

test('older app messages (support_messages, no delivery fields) are delivered too', async () => {
  const ref = await add({ uid: 'bob', email: 'bob@example.com', message: 'Hi', status: 'open', createdAt: Timestamp.fromDate(NOW) }, 'support_messages');
  await markPending(ref);
  const send = fakeSmtp();
  assert.equal((await deliverTicket({ db, ref, send, config: CFG, now: NOW })).outcome, 'sent');
  assert.match(send.sent[0].subject, /New Support Request: Contact Support/);
  assert.equal(send.sent[0].replyTo, 'bob@example.com'); // no name: bare address
});

test('email content is safe: no header injection, no reply-to for a bad address', () => {
  const mail = buildEmail('abcdef123456', ticket({ subject: 'Hi\r\nBcc: evil@example.com', email: 'not-an-email' }), CFG);
  assert.doesNotMatch(mail.subject, /[\r\n]/);
  assert.equal(mail.replyTo, undefined);
  assert.match(mail.text, /no email address on file/);
});

test('error codes never carry credentials', () => {
  assert.equal(errorCode(Object.assign(new Error('535 auth failed for office@x pass=...'), { responseCode: 535 })), 'smtp_auth');
  assert.equal(errorCode(Object.assign(new Error('x'), { responseCode: 550 })), 'smtp_550');
  assert.equal(errorCode(new Error('weird')), 'smtp_error');
});

test('account deletion removes the user\'s tickets and rate counter only', async () => {
  await add(ticket());
  await add(ticket({ uid: 'other' }));
  await db.doc('support_rate/alice').set({ count: 1 });
  const out = await cleanupUser(db, 'alice');
  assert.equal(out.tickets, 1);
  assert.equal((await db.collection('support_tickets').get()).size, 1);
  assert.equal((await db.doc('support_rate/alice').get()).exists, false);
});

// ------------------------------------------------------------ the template
test('template: branded HTML with every field, readable date, plain-text fallback', () => {
  const mail = buildEmail('Xy7Kq2Lm9Pq', ticket({ phone: '+15551234567' }), CFG);
  assert.equal(mail.subject, 'New Support Request: Map (#XY7KQ2LM)');
  for (const part of ['GPS PARA EL CIELO', 'New Support Request', 'Alice Test', 'alice@example.com',
    '+15551234567', 'Xy7Kq2Lm9Pq', 'November 28, 2026 at 6:00 AM CST', 'Reply to Alice']) {
    assert.ok(mail.html.includes(part), `html has ${part}`);
    if (part !== 'Reply to Alice' && part !== 'GPS PARA EL CIELO') assert.ok(mail.text.includes(part), `text has ${part}`);
  }
  assert.match(mail.html, /The map does not load\.<br>Please help\./);
  assert.match(mail.text, /The map does not load\.\nPlease help\./);
  assert.match(mail.html, /<table role="presentation"/);
  assert.doesNotMatch(mail.html, /<style|<script|<link/i);
  assert.match(mail.html, /mailto:alice%40example\.com\?subject=Re%3A%20Map/);
  assert.equal(readableDate(new Date('2026-07-04T18:05:00Z')), 'July 4, 2026 at 1:05 PM CDT');
});

test('template: HTML tags typed by the user never show or run (stripped, rest escaped)', () => {
  const evil = ticket({
    name: '<img src=x onerror=alert(1)>Ana',
    subject: '"><script>alert(2)</script>Help',
    message: '<b>this should not be bold</b> & <a href="javascript:alert(3)">click</a>\n</div></td></tr></table>price < 5 > 3',
    phone: '<i>1</i>',
    uid: '<u>u</u>',
    platform: '<svg/onload=1>',
  });
  const mail = buildEmail('id<1>"&', evil, CFG);
  for (const part of [mail.html, mail.text]) {
    for (const raw of ['<img', '<script', 'alert(2)', '<b>', '</b>', '<a href="javascript', 'javascript:', '<i>', '<u>', '<svg', '</table>price']) {
      assert.ok(!part.includes(raw), `raw ${raw} must not appear`);
    }
  }
  // The words stay; leftover < > & are escaped in HTML, kept in text.
  assert.ok(mail.html.includes('this should not be bold &amp; click'));
  assert.ok(mail.html.includes('price &lt; 5 &gt; 3'));
  assert.ok(mail.text.includes('this should not be bold & click'));
  assert.ok(mail.text.includes('price < 5 > 3'));
  assert.equal(mail.subject, 'New Support Request: "&gt;Help (#ID<1>"&)'.replace('&gt;', '>'));
  assert.equal(stripTags('<b>hi</b> <script>x()</script><!-- c -->ok'), 'hi ok');
  assert.equal(escapeHtml(`<>&"'`), '&lt;&gt;&amp;&quot;&#39;');
});

test('template: Reply-To is the requester; none for a missing or bad address', () => {
  assert.deepEqual(buildEmail('a1', ticket(), CFG).replyTo, { name: 'Alice Test', address: 'alice@example.com' });
  assert.deepEqual(buildEmail('a1', ticket({ name: 'A <x> "y"' }), CFG).replyTo, { name: 'A y', address: 'alice@example.com' });
  assert.equal(buildEmail('a1', ticket({ name: '' }), CFG).replyTo, 'alice@example.com');
  for (const email of ['', 'not-an-email', 'a@b', 'x@y.z\r\nBcc: evil@example.com']) {
    const mail = buildEmail('a1', ticket({ email }), CFG);
    assert.equal(mail.replyTo, undefined, email);
    assert.doesNotMatch(mail.html, /mailto:/);
    assert.match(mail.html, /no email address on file/);
  }
  const m = buildEmail('a1', ticket(), CFG);
  assert.equal(m.to, CFG.to);
  assert.equal(m.from, CFG.from);
});

test('template: the retry path sends the same HTML template', async () => {
  const ref = await add(ticket());
  await deliverTicket({ db, ref, send: fakeSmtp({ code: 'ETIMEDOUT' }), config: CFG, now: NOW });
  const send = fakeSmtp();
  await retryPending({ db, send, config: CFG, now: new Date(NOW.getTime() + 3 * 60000) });
  assert.equal(send.sent.length, 1);
  assert.match(send.sent[0].html, /New Support Request/);
  assert.ok(send.sent[0].text.length > 0);
  assert.deepEqual(send.sent[0].replyTo, { name: 'Alice Test', address: 'alice@example.com' });
});
