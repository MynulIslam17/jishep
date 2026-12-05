// Runs only against the Firestore emulator (demo- project id, no network).
const fs = require('fs');
const path = require('path');
const { test, before, after, beforeEach } = require('node:test');
const {
  initializeTestEnvironment, assertSucceeds, assertFails,
} = require('@firebase/rules-unit-testing');
const {
  doc, getDoc, setDoc, updateDoc, deleteDoc, addDoc, collection, getDocs,
  query, where, orderBy, startAt, endAt, runTransaction, serverTimestamp, GeoPoint,
} = require('firebase/firestore');

let env;
// ID-token claims like the real ones the app gets.
const passwordUser = (uid, email, emailVerified = true, extra = {}) =>
  env.authenticatedContext(uid, {
    email, email_verified: emailVerified,
    firebase: { sign_in_provider: 'password' }, ...extra,
  }).firestore();
const alice = () => passwordUser('alice', 'a@example.com');
const aliceUnverified = () => passwordUser('alice', 'a@example.com', false);
const bob = () => passwordUser('bob', 'b@example.com');
const guest = () => env.unauthenticatedContext().firestore();

// What HouseholdRepository.saveStatus writes.
const status = (over = {}) => ({
  isPrayed: true, isVisited: false, isInvited: false, hasFollowUp: false,
  followUpDate: null, notes: null, residentName: 'Demo Household 001',
  address: 'Demo', updatedAt: serverTimestamp(), ...over,
});

// The prayer day the rules use: the date in UTC-6 (US Central Standard).
const prayerDay = (ms = Date.now()) => new Date(ms - 6 * 3600e3).toISOString().slice(0, 10);

// What HouseholdRepository.saveStatus writes for a NEW prayer: status +
// prayer event + today's counter, in ONE batch.
async function pray(db, uid, householdId, { roundId = 'r0', day = prayerDay(), ids } = {}) {
  const { writeBatch } = require('firebase/firestore');
  const eventId = `${roundId}_${householdId}`;
  const dayRef = doc(db, `users/${uid}/prayer_days/${day}`);
  let before = ids;
  if (!before) {
    try { before = ((await getDoc(dayRef)).data() || {}).ids || []; } catch (_) { before = []; }
  }
  const b = writeBatch(db);
  b.set(doc(db, `users/${uid}/household_status/${householdId}`),
    status({ prayedAt: new Date(), prayerRoundId: roundId, prayerDay: day }), { merge: true });
  b.set(doc(db, `users/${uid}/prayer_log/${eventId}`),
    { householdId, roundId, prayedAt: new Date(), createdAt: serverTimestamp(), prayerDay: day });
  b.set(dayRef, { ids: [...before, eventId], updatedAt: serverTimestamp() });
  return b.commit();
}

// Undo of a prayer made today (event deleted, refunded from the counter).
async function unpray(db, uid, householdId, { roundId = 'r0', day = prayerDay() } = {}) {
  const { writeBatch, deleteField } = require('firebase/firestore');
  const eventId = `${roundId}_${householdId}`;
  const dayRef = doc(db, `users/${uid}/prayer_days/${day}`);
  const ids = ((await getDoc(dayRef)).data() || {}).ids || [];
  const b = writeBatch(db);
  b.set(doc(db, `users/${uid}/household_status/${householdId}`),
    status({ isPrayed: false, prayedAt: deleteField() }), { merge: true });
  b.delete(doc(db, `users/${uid}/prayer_log/${eventId}`));
  b.set(dayRef, { ids: ids.filter((x) => x !== eventId), updatedAt: serverTimestamp() });
  return b.commit();
}

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-gps-cielo-rules',
    firestore: { rules: fs.readFileSync(path.join(__dirname, '../../firestore.rules'), 'utf8') },
  });
});
after(() => env.cleanup());
beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    await setDoc(doc(db, 'users/alice'), { fullName: 'Alice', email: 'a@example.com' });
    await setDoc(doc(db, 'users/alice/household_status/h1'), { isPrayed: true });
    await setDoc(doc(db, 'users/alice/notifications/n1'), { title: 't', isRead: false });
    await setDoc(doc(db, 'households/h1'), {
      residentName: 'Demo Household 001', address: 'Demo', cityStateZip: '',
      geo: { geohash: 'wh0r82gby2', geopoint: new GeoPoint(23.82, 90.36) },
    });
  });
});

test('profile: owner reads, creates (transaction) and updates own profile', async () => {
  await assertSucceeds(getDoc(doc(alice(), 'users/alice')));
  await assertSucceeds(updateDoc(doc(alice(), 'users/alice'), { address: 'x', latitude: 1, longitude: 2 }));
  // Sign up: the profile is created before the email is verified.
  const db = passwordUser('carol', 'Carol@Example.com', false);
  await assertSucceeds(runTransaction(db, async (tx) => {
    const ref = doc(db, 'users/carol');
    const snap = await tx.get(ref);
    if (!snap.exists()) {
      tx.set(ref, {
        fullName: 'Carol', email: 'carol@example.com', phone: null,
        avatarUrl: null, avatarBase64: null, address: '', churchAffiliation: '',
        dailyPrayerTarget: 2, prayerCycleTarget: 50, radiusHomes: 10,
        searchRadiusKm: 5, latitude: null, longitude: null,
        createdAt: serverTimestamp(), updatedAt: serverTimestamp(),
      });
    }
  }));
});

test('profile: other users and guests are denied', async () => {
  await assertFails(getDoc(doc(bob(), 'users/alice')));
  await assertFails(setDoc(doc(bob(), 'users/alice'), { fullName: 'hijack' }, { merge: true }));
  await assertFails(deleteDoc(doc(bob(), 'users/alice')));
  await assertFails(getDoc(doc(guest(), 'users/alice')));
});

test('profile: avatar larger than 300000 chars is rejected', async () => {
  await assertSucceeds(updateDoc(doc(alice(), 'users/alice'), { avatarBase64: 'a'.repeat(1000) }));
  await assertFails(updateDoc(doc(alice(), 'users/alice'), { avatarBase64: 'a'.repeat(300001) }));
});

test('household_status and notifications are private to their owner', async () => {
  await assertSucceeds(getDocs(collection(alice(), 'users/alice/household_status')));
  await assertSucceeds(setDoc(doc(alice(), 'users/alice/household_status/h2'), status(), { merge: true }));
  await assertSucceeds(getDocs(query(collection(alice(), 'users/alice/notifications'), orderBy('timestamp', 'desc'))));
  await assertSucceeds(updateDoc(doc(alice(), 'users/alice/notifications/n1'), { isRead: true }));
  await assertSucceeds(deleteDoc(doc(alice(), 'users/alice/notifications/n1')));

  await assertFails(getDocs(collection(bob(), 'users/alice/household_status')));
  await assertFails(setDoc(doc(bob(), 'users/alice/household_status/h1'), status({ isPrayed: false })));
  await assertFails(getDocs(collection(bob(), 'users/alice/notifications')));
  await assertFails(addDoc(collection(bob(), 'users/alice/notifications'), { title: 'spam' }));
});

test('households: signed-in users can read and geo-query; nobody can write', async () => {
  await assertSucceeds(getDoc(doc(alice(), 'households/h1')));
  await assertSucceeds(getDocs(query(
    collection(alice(), 'households'), orderBy('geo.geohash'), startAt('wh0r'), endAt('wh0r~'),
  )));
  await assertFails(getDoc(doc(guest(), 'households/h1')));
  await assertFails(setDoc(doc(alice(), 'households/h1'), { residentName: 'x' }, { merge: true }));
  await assertFails(addDoc(collection(alice(), 'households'), { residentName: 'x' }));
  await assertFails(deleteDoc(doc(alice(), 'households/h1')));
});

test('support_messages: create own; read and delete only own; no edits', async () => {
  const ok = { uid: 'alice', email: 'a@example.com', message: 'Help', status: 'open', createdAt: serverTimestamp() };
  const ref = await assertSucceeds(addDoc(collection(alice(), 'support_messages'), ok));
  await assertFails(addDoc(collection(alice(), 'support_messages'), { ...ok, uid: 'bob' }));
  await assertFails(addDoc(collection(alice(), 'support_messages'), { ...ok, message: 'x'.repeat(5001) }));
  await assertFails(addDoc(collection(alice(), 'support_messages'), { ...ok, message: 42 }));
  await assertFails(addDoc(collection(alice(), 'support_messages'), { ...ok, message: '' }));
  await assertFails(addDoc(collection(alice(), 'support_messages'), { ...ok, status: 'closed' }));
  await assertFails(addDoc(collection(alice(), 'support_messages'), { ...ok, extra: 1 }));
  await assertFails(addDoc(collection(guest(), 'support_messages'), ok));
  await assertFails(addDoc(collection(aliceUnverified(), 'support_messages'), ok));

  // Owner can list and delete their own (account deletion).
  await assertSucceeds(getDoc(doc(alice(), `support_messages/${ref.id}`)));
  await assertSucceeds(getDocs(query(collection(alice(), 'support_messages'), where('uid', '==', 'alice'))));
  await assertFails(updateDoc(doc(alice(), `support_messages/${ref.id}`), { status: 'closed' }));

  // Nobody else can read, list or delete it.
  await assertFails(getDoc(doc(bob(), `support_messages/${ref.id}`)));
  await assertFails(getDocs(collection(bob(), 'support_messages')));
  await assertFails(getDocs(query(collection(bob(), 'support_messages'), where('uid', '==', 'alice'))));
  await assertFails(deleteDoc(doc(bob(), `support_messages/${ref.id}`)));
  await assertFails(getDoc(doc(guest(), `support_messages/${ref.id}`)));

  await assertSucceeds(deleteDoc(doc(alice(), `support_messages/${ref.id}`)));
});

test('email verification: unverified password accounts cannot record activity', async () => {
  await assertFails(setDoc(doc(aliceUnverified(), 'users/alice/household_status/h2'), status()));
  await assertSucceeds(setDoc(doc(alice(), 'users/alice/household_status/h2'), status()));
  // Google and phone sign-ins are verified by their provider.
  const google = env.authenticatedContext('alice', {
    email: 'a@example.com', firebase: { sign_in_provider: 'google.com' },
  }).firestore();
  await assertSucceeds(setDoc(doc(google, 'users/alice/household_status/h3'), status()));
  // The unverified user can still finish their profile and location.
  await assertSucceeds(updateDoc(doc(aliceUnverified(), 'users/alice'), { address: 'x', latitude: 1, longitude: 2 }));
});

test('Sign in with Apple: hidden email, no name, verified by Apple', async () => {
  // Apple may hide the address (private relay) and send no name; the token
  // may lack email_verified. The account is still verified by Apple.
  const relay = 'x7k2p9@privaterelay.appleid.com';
  const apple = env.authenticatedContext('ann', {
    email: relay, firebase: { sign_in_provider: 'apple.com' },
  }).firestore();
  await assertSucceeds(setDoc(doc(apple, 'users/ann'), { fullName: '', email: relay }));
  await assertSucceeds(setDoc(doc(apple, 'users/ann/household_status/h1'), status()));
  // The relay address cannot be swapped for someone else's email.
  await assertFails(updateDoc(doc(apple, 'users/ann'), { email: 'b@example.com' }));
  // Another user's data stays closed.
  await assertFails(setDoc(doc(apple, 'users/alice/household_status/h9'), status()));
});

test('household_status: only the fields and types the app writes', async () => {
  const ref = (db) => doc(db, 'users/alice/household_status/h2');
  await assertFails(setDoc(ref(alice()), status({ isPrayed: 'yes' })));
  await assertFails(setDoc(ref(alice()), status({ notes: 'x'.repeat(2001) })));
  await assertFails(setDoc(ref(alice()), status({ score: 99 })));
  await assertFails(setDoc(ref(alice()), status({ updatedAt: new Date(2000, 1, 1) })));
  await assertSucceeds(setDoc(ref(alice()), status({ notes: 'Call back Sunday', hasFollowUp: true, followUpDate: '2026-11-20' })));
  // Un-pray removes prayedAt (merge + delete).
  const { deleteField } = require('firebase/firestore');
  await assertSucceeds(setDoc(ref(alice()), status({ isPrayed: false, prayedAt: deleteField() }), { merge: true }));
});

test('profile: unknown fields, bad types and out-of-range values are rejected', async () => {
  const me = doc(alice(), 'users/alice');
  await assertFails(updateDoc(me, { isAdmin: true }));
  await assertFails(updateDoc(me, { dailyPrayerTarget: 0 }));
  await assertFails(updateDoc(me, { dailyPrayerTarget: '15' }));
  await assertFails(updateDoc(me, { radiusHomes: 5000 }));
  await assertFails(updateDoc(me, { latitude: 123 }));
  await assertFails(updateDoc(me, { fullName: 'x'.repeat(101) }));
  await assertSucceeds(updateDoc(me, {
    dailyPrayerTarget: 2, radiusHomes: 10, searchRadiusKm: 5,
    prayerCycleStartedAt: new Date(), updatedAt: serverTimestamp(),
  }));
});

test('prayer preferences: the app\'s values (1 or 2 a day; 5 or 10 homes) save', async () => {
  const me = doc(alice(), 'users/alice');
  await assertSucceeds(updateDoc(me, { dailyPrayerTarget: 1, radiusHomes: 5 }));
  await assertSucceeds(updateDoc(me, { dailyPrayerTarget: 2, radiusHomes: 10 }));
  await assertFails(updateDoc(me, { dailyPrayerTarget: 0 }));
  await assertFails(updateDoc(me, { radiusHomes: 0 }));
});

test('daily prayer limit: a daily goal of 1 allows 1 new prayer a day (server)', async () => {
  await env.withSecurityRulesDisabled(async (ctx) => {
    await updateDoc(doc(ctx.firestore(), 'users/alice'), { dailyPrayerTarget: 1 });
  });
  await assertSucceeds(pray(alice(), 'alice', 'h1'));
  await assertFails(pray(alice(), 'alice', 'h2'));
  // Undo stays allowed and frees the place.
  await assertSucceeds(unpray(alice(), 'alice', 'h1'));
  await assertSucceeds(pray(alice(), 'alice', 'h2'));
  // Goal back to 2 (Settings): a second prayer today is accepted.
  await assertSucceeds(updateDoc(doc(alice(), 'users/alice'), { dailyPrayerTarget: 2 }));
  await assertSucceeds(pray(alice(), 'alice', 'h3'));
  await assertFails(pray(alice(), 'alice', 'h4'));
});

test('daily prayer limit: an older saved goal (5) still means at most 2', async () => {
  await env.withSecurityRulesDisabled(async (ctx) => {
    await updateDoc(doc(ctx.firestore(), 'users/alice'), { dailyPrayerTarget: 5 });
  });
  await assertSucceeds(pray(alice(), 'alice', 'h1'));
  await assertSucceeds(pray(alice(), 'alice', 'h2'));
  await assertFails(pray(alice(), 'alice', 'h3'));
});

test('profile: email must be the account email; phone must be the verified one', async () => {
  const me = doc(alice(), 'users/alice');
  await assertFails(updateDoc(me, { email: 'someone-else@example.com' }));
  await assertSucceeds(updateDoc(me, { email: 'A@Example.com' }));

  // Not linked to a phone yet: cannot claim a number.
  await assertFails(updateDoc(me, { phone: '+8801700000000' }));
  // After SMS verification the token carries phone_number.
  const linked = passwordUser('alice', 'a@example.com', true, { phone_number: '+8801700000000' });
  await assertSucceeds(updateDoc(doc(linked, 'users/alice'), { phone: '+8801700000000' }));
  await assertFails(updateDoc(doc(linked, 'users/alice'), { phone: '+8801799999999' }));
  // Unchanged phone does not block other edits.
  await assertSucceeds(updateDoc(doc(alice(), 'users/alice'), { fullName: 'Alice B' }));
});

test('notifications: well-formed create; clients only mark read', async () => {
  const col = collection(alice(), 'users/alice/notifications');
  const ok = { title: 'Pray today', message: '15 neighbors', type: 'prayerReminder', isRead: false, actionRoute: null, timestamp: serverTimestamp() };
  await assertSucceeds(addDoc(col, ok));
  await assertFails(addDoc(col, { ...ok, type: 'phishing' }));
  await assertFails(addDoc(col, { ...ok, extra: 1 }));
  await assertFails(updateDoc(doc(alice(), 'users/alice/notifications/n1'), { title: 'changed' }));
  await assertSucceeds(updateDoc(doc(alice(), 'users/alice/notifications/n1'), { isRead: true }));
});

test('devices: owner registers and removes own push tokens only', async () => {
  const token = 'fcm-token:APA91b_abc-123';
  const device = (over = {}) => ({
    token, platform: 'ios', updatedAt: serverTimestamp(), ...over,
  });
  await assertSucceeds(setDoc(doc(alice(), `users/alice/devices/${token}`), device()));
  // Re-registering the same token overwrites the one document.
  await assertSucceeds(setDoc(doc(alice(), `users/alice/devices/${token}`), device({ platform: 'ios' })));
  await assertSucceeds(getDocs(collection(alice(), 'users/alice/devices')));
  await assertSucceeds(deleteDoc(doc(alice(), `users/alice/devices/${token}`)));

  // The document id must be the token; known platforms and fields only.
  await assertFails(setDoc(doc(alice(), 'users/alice/devices/other'), device()));
  await assertFails(setDoc(doc(alice(), `users/alice/devices/${token}`), device({ platform: 'web' })));
  await assertFails(setDoc(doc(alice(), `users/alice/devices/${token}`), device({ extra: 1 })));
  await assertFails(setDoc(doc(alice(), `users/alice/devices/${token}`), device({ updatedAt: new Date(0) })));

  // Nobody else can read or add devices for Alice.
  await assertFails(getDocs(collection(bob(), 'users/alice/devices')));
  await assertFails(setDoc(doc(bob(), `users/alice/devices/${token}`), device()));
  await assertFails(getDocs(collection(guest(), 'users/alice/devices')));
});

test('profile: optional prayer intention, a string of at most 120 chars', async () => {
  await assertSucceeds(updateDoc(doc(alice(), 'users/alice'), { prayerIntention: 'Peace and safety' }));
  await assertFails(updateDoc(doc(alice(), 'users/alice'), { prayerIntention: 'x'.repeat(121) }));
  await assertFails(updateDoc(doc(alice(), 'users/alice'), { prayerIntention: 7 }));
  await assertFails(updateDoc(doc(bob(), 'users/alice'), { prayerIntention: 'Healing' }));
});

test('enrichment: owner reads and deletes; only the server writes', async () => {
  await env.withSecurityRulesDisabled(async (ctx) => {
    await setDoc(doc(ctx.firestore(), 'users/alice/enrichment/h1'), { status: 'verified' });
  });
  await assertSucceeds(getDoc(doc(alice(), 'users/alice/enrichment/h1')));
  await assertFails(setDoc(doc(alice(), 'users/alice/enrichment/h2'), { status: 'verified' }));
  await assertFails(updateDoc(doc(alice(), 'users/alice/enrichment/h1'), { status: 'x' }));
  await assertFails(getDoc(doc(bob(), 'users/alice/enrichment/h1')));
  await assertFails(getDoc(doc(guest(), 'users/alice/enrichment/h1')));
  await assertSucceeds(deleteDoc(doc(alice(), 'users/alice/enrichment/h1')));
  await env.withSecurityRulesDisabled(async (ctx) => {
    await setDoc(doc(ctx.firestore(), 'users/alice/gap_areas/36.170_-115.140'), { records: [] });
  });
  await assertSucceeds(getDoc(doc(alice(), 'users/alice/gap_areas/36.170_-115.140')));
  await assertFails(setDoc(doc(alice(), 'users/alice/gap_areas/x'), { records: [] }));
  await assertFails(getDoc(doc(bob(), 'users/alice/gap_areas/36.170_-115.140')));
  // Budgets and the shared cache are server-only.
  await assertFails(getDoc(doc(alice(), 'melissa_usage/2026-11-21')));
  await assertFails(setDoc(doc(alice(), 'melissa_usage/2026-11-21'), { credits: 0 }));
});

test('unknown collections are denied by default', async () => {
  await assertFails(getDoc(doc(alice(), 'admin/config')));
  await assertFails(setDoc(doc(alice(), 'anything/x'), { a: 1 }));
});

test('prayer_log: owner appends events (counted today); id must match; private; bad fields rejected', async () => {
  await assertSucceeds(pray(alice(), 'alice', 'mel:1'));
  const day = prayerDay();
  const event = (over = {}) => ({ householdId: 'mel:1', roundId: 'r0', prayedAt: new Date(), createdAt: serverTimestamp(), prayerDay: day, ...over });
  // An event not counted in today's list is refused (no bypass of the limit).
  await assertFails(setDoc(doc(alice(), 'users/alice/prayer_log/r9_mel:1'), event({ roundId: 'r9' })));
  await assertFails(setDoc(doc(alice(), 'users/alice/prayer_log/r0_mel:2'), event()));
  await assertFails(setDoc(doc(alice(), 'users/alice/prayer_log/r0_mel:1'), event({ extra: 1 })));
  await assertFails(setDoc(doc(alice(), 'users/alice/prayer_log/r0_mel:1'), event({ prayedAt: 'today' })));
  await assertFails(pray(aliceUnverified(), 'alice', 'mel:3'));
  await assertFails(getDoc(doc(bob(), 'users/alice/prayer_log/r0_mel:1')));
  await assertFails(setDoc(doc(bob(), 'users/alice/prayer_log/r1_mel:1'), event({ roundId: 'r1' })));
  await assertFails(deleteDoc(doc(bob(), 'users/alice/prayer_log/r0_mel:1')));
  await assertSucceeds(deleteDoc(doc(alice(), 'users/alice/prayer_log/r0_mel:1')));
});

test('daily prayer limit: 2 per prayer day, enforced by the server', async () => {
  await assertSucceeds(pray(alice(), 'alice', 'h1'));
  await assertSucceeds(pray(alice(), 'alice', 'h2'));
  // A third prayer the same day, in any form, is refused.
  await assertFails(pray(alice(), 'alice', 'h3'));
  // Forged counter: dropping earlier ids to make room.
  await assertFails(pray(alice(), 'alice', 'h3', { ids: [] }));
  await assertFails(pray(alice(), 'alice', 'h3', { ids: ['r0_h1'] }));
  // Status alone with a new prayedAt (no counted event).
  await assertFails(setDoc(doc(alice(), 'users/alice/household_status/h3'),
    status({ prayedAt: new Date(), prayerRoundId: 'r0', prayerDay: prayerDay() }), { merge: true }));
  await assertFails(setDoc(doc(alice(), 'users/alice/household_status/h3'), status({ prayedAt: new Date() }), { merge: true }));
  // Another day key (tomorrow / yesterday) chosen by the client.
  const tomorrow = prayerDay(Date.now() + 24 * 3600e3);
  const yesterday = prayerDay(Date.now() - 24 * 3600e3);
  await assertFails(pray(alice(), 'alice', 'h3', { day: tomorrow, ids: [] }));
  await assertFails(pray(alice(), 'alice', 'h3', { day: yesterday, ids: [] }));
  // A "second device" is the same account: same counter, still refused.
  await assertFails(pray(passwordUser('alice', 'a@example.com'), 'alice', 'h4'));
  // The counter cannot be deleted or reset.
  await assertFails(deleteDoc(doc(alice(), `users/alice/prayer_days/${prayerDay()}`)));
  await assertFails(setDoc(doc(alice(), `users/alice/prayer_days/${prayerDay()}`), { ids: [], updatedAt: serverTimestamp() }));
  // Others cannot read or write it.
  await assertFails(getDoc(doc(bob(), `users/alice/prayer_days/${prayerDay()}`)));
  await assertSucceeds(getDoc(doc(alice(), `users/alice/prayer_days/${prayerDay()}`)));
  // Edits that are not new prayers still work (notes, visits).
  await assertSucceeds(setDoc(doc(alice(), 'users/alice/household_status/h1'), { notes: 'Called', isPrayed: true, isVisited: true, isInvited: false, hasFollowUp: false, updatedAt: serverTimestamp() }, { merge: true }));
});

test('daily prayer limit: undoing a prayer made today frees its place', async () => {
  await assertSucceeds(pray(alice(), 'alice', 'h1'));
  await assertSucceeds(pray(alice(), 'alice', 'h2'));
  await assertSucceeds(unpray(alice(), 'alice', 'h2'));
  await assertSucceeds(pray(alice(), 'alice', 'h3'));
  await assertFails(pray(alice(), 'alice', 'h4'));
  // A refund without deleting the event is refused.
  const { writeBatch } = require('firebase/firestore');
  const db = alice();
  const b = writeBatch(db);
  b.set(doc(db, `users/alice/prayer_days/${prayerDay()}`), { ids: ['r0_h1'], updatedAt: serverTimestamp() });
  await assertFails(b.commit());
});

test('support_tickets: own ticket with rate limit; private; server-only delivery fields', async () => {
  const { writeBatch, getDoc: get } = require('firebase/firestore');
  const ticket = (over = {}) => ({
    uid: 'alice', email: 'a@example.com', name: 'Alice', subject: 'Help', message: 'The map does not load for me.',
    platform: 'android', appVersion: '1.0.2', status: 'open', emailStatus: 'pending', createdAt: serverTimestamp(), ...over,
  });
  const send = async (db, id, t, rate) => {
    const b = writeBatch(db);
    b.set(doc(db, `support_tickets/${id}`), t);
    if (rate !== null) b.set(doc(db, 'support_rate/alice'), rate || { lastAt: serverTimestamp(), day: new Date().toISOString().slice(0, 10), count: 1 });
    return b.commit();
  };
  // Without the rate counter in the same batch: refused.
  await assertFails(send(alice(), 't0', ticket(), null));
  // Bad shapes.
  await assertFails(send(alice(), 't0', ticket({ uid: 'bob' })));
  await assertFails(send(alice(), 't0', ticket({ message: 'short' })));
  await assertFails(send(alice(), 't0', ticket({ message: 'x'.repeat(5001) })));
  await assertFails(send(alice(), 't0', ticket({ emailStatus: 'sent' })));
  await assertFails(send(alice(), 't0', ticket({ emailSentAt: new Date() })));
  await assertFails(send(aliceUnverified(), 't0', ticket()));
  await assertFails(send(guest(), 't0', ticket()));
  // Good.
  await assertSucceeds(send(alice(), 't1', ticket()));
  // Duplicate submission of the same ticket id: refused (no update).
  await assertFails(send(alice(), 't1', ticket(), { lastAt: serverTimestamp(), day: new Date().toISOString().slice(0, 10), count: 2 }));
  // A second ticket within a minute: refused (spam).
  await assertFails(send(alice(), 't2', ticket(), { lastAt: serverTimestamp(), day: new Date().toISOString().slice(0, 10), count: 2 }));
  // Privacy.
  await assertSucceeds(get(doc(alice(), 'support_tickets/t1')));
  await assertFails(get(doc(bob(), 'support_tickets/t1')));
  await assertFails(getDocs(collection(bob(), 'support_tickets')));
  await assertFails(getDocs(collection(alice(), 'support_tickets')));
  await assertSucceeds(getDocs(query(collection(alice(), 'support_tickets'), where('uid', '==', 'alice'))));
  await assertFails(updateDoc(doc(alice(), 'support_tickets/t1'), { emailStatus: 'sent' }));
  await assertFails(deleteDoc(doc(bob(), 'support_tickets/t1')));
  await assertFails(deleteDoc(doc(alice(), 'support_rate/alice')));
  await assertSucceeds(deleteDoc(doc(alice(), 'support_tickets/t1')));
});

test('support_rate: at most 5 tickets per UTC day', async () => {
  const day = new Date().toISOString().slice(0, 10);
  await env.withSecurityRulesDisabled(async (ctx) => {
    await setDoc(doc(ctx.firestore(), 'support_rate/alice'), { lastAt: new Date(Date.now() - 3600e3), day, count: 5 });
  });
  const { writeBatch } = require('firebase/firestore');
  const db = alice();
  const b = writeBatch(db);
  b.set(doc(db, 'support_tickets/t9'), { uid: 'alice', message: 'Another long enough message', status: 'open', emailStatus: 'pending', createdAt: serverTimestamp() });
  b.set(doc(db, 'support_rate/alice'), { lastAt: serverTimestamp(), day, count: 6 });
  await assertFails(b.commit());
});

test('prayer_rounds: owner records round membership; others denied', async () => {
  const round = { startedAt: new Date(), householdIds: ['mel:1', 'mel:2'], size: 2, updatedAt: serverTimestamp() };
  await assertSucceeds(setDoc(doc(alice(), 'users/alice/prayer_rounds/r1'), round));
  await assertSucceeds(setDoc(doc(alice(), 'users/alice/prayer_rounds/r0'), { completedAt: new Date(), updatedAt: serverTimestamp() }, { merge: true }));
  await assertFails(setDoc(doc(alice(), 'users/alice/prayer_rounds/r2'), { ...round, householdIds: Array(201).fill('x') }));
  await assertFails(setDoc(doc(alice(), 'users/alice/prayer_rounds/r2'), { ...round, other: true }));
  await assertFails(getDoc(doc(bob(), 'users/alice/prayer_rounds/r1')));
  await assertFails(setDoc(doc(bob(), 'users/alice/prayer_rounds/r3'), round));
});

test('prayer_rounds: fixed members (point, street, city), center and count', async () => {
  const member = (i) => ({ i: `mel:${i}`, a: 32.64, o: -117.0, l: `${i} TEST ST`, c: 'CHULA VISTA, CA 91910' });
  const fixed = {
    startedAt: new Date(),
    members: Array.from({ length: 50 }, (_, i) => member(i)),
    householdIds: Array.from({ length: 50 }, (_, i) => `mel:${i}`),
    size: 50,
    target: 50,
    center: new GeoPoint(32.64, -117.0),
    updatedAt: serverTimestamp(),
  };
  await assertSucceeds(setDoc(doc(alice(), 'users/alice/prayer_rounds/r7'), fixed));
  // Re-fixing the same round (moved home) merges new members.
  await assertSucceeds(setDoc(doc(alice(), 'users/alice/prayer_rounds/r7'),
    { members: [member(1)], householdIds: ['mel:1'], size: 1, target: 5, center: new GeoPoint(32.7, -117.0), updatedAt: serverTimestamp() }, { merge: true }));
  await assertFails(setDoc(doc(alice(), 'users/alice/prayer_rounds/r8'), { ...fixed, members: Array.from({ length: 201 }, (_, i) => member(i)) }));
  await assertFails(setDoc(doc(alice(), 'users/alice/prayer_rounds/r8'), { ...fixed, center: 'here' }));
  await assertFails(setDoc(doc(alice(), 'users/alice/prayer_rounds/r8'), { ...fixed, target: 1.5 }));
  await assertFails(setDoc(doc(bob(), 'users/alice/prayer_rounds/r8'), fixed));
  await assertFails(getDoc(doc(bob(), 'users/alice/prayer_rounds/r7')));
});

test('existing client data: old-shape documents still validate on update', async () => {
  // Documents written by the app before this change, updated by the new app.
  await env.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    await setDoc(doc(db, 'users/alice/prayer_rounds/r0'), { householdIds: ['mel:1'], size: 1, startedAt: new Date(), updatedAt: new Date() });
  });
  await assertSucceeds(setDoc(doc(alice(), 'users/alice/prayer_rounds/r0'),
    { members: [{ i: 'mel:1', a: 1, o: 2, l: 'x' }], target: 50, center: new GeoPoint(1, 2), updatedAt: serverTimestamp() }, { merge: true }));
});

test('Melissa owner data, locks and credit counters: no client access at all', async () => {
  await env.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    for (const p of ['owner_scans/s1', 'owner_properties/mel:1', 'owner_areas/a1', 'discovery_jobs/j1', 'discovery_queue/q1',
      'melissa_usage/2026-11-22', 'melissa_usage/2026-11-22/users/alice',
      'users/alice/owner_areas/a1', 'users/alice/owner_scans/s1', 'users/alice/owner_properties/mel:1']) {
      await setDoc(doc(db, p), { x: 1 });
    }
  });
  for (const p of ['owner_scans/s1', 'owner_properties/mel:1', 'owner_areas/a1', 'discovery_jobs/j1', 'discovery_queue/q1',
    'melissa_usage/2026-11-22', 'melissa_usage/2026-11-22/users/alice',
    'users/alice/owner_areas/a1', 'users/alice/owner_scans/s1', 'users/alice/owner_properties/mel:1']) {
    await assertFails(getDoc(doc(alice(), p)));
    await assertFails(setDoc(doc(alice(), p), { x: 2 }));
    await assertFails(deleteDoc(doc(alice(), p)));
  }
});

test('primary location: set once at setup, then locked for the client', async () => {
  const me = doc(alice(), 'users/alice');
  // First save (location setup): allowed, with a server-time confirmation.
  await assertSucceeds(updateDoc(me, {
    address: '1 Test St, Chula Vista, CA', latitude: 32.64, longitude: -117.08,
    locationConfirmedAt: serverTimestamp(), locationVersion: 1, searchRadiusKm: 5,
  }));
  // Any later change of a location field is refused …
  await assertFails(updateDoc(me, { latitude: 33.0 }));
  await assertFails(updateDoc(me, { address: 'Elsewhere' }));
  await assertFails(updateDoc(me, { latitude: 33.0, longitude: -117.0, address: 'Elsewhere' }));
  await assertFails(updateDoc(me, { locationVersion: 2 }));
  await assertFails(setDoc(me, { latitude: 40.7, longitude: -74.0 }, { merge: true }));
  // … while other profile fields still save, and re-sending the same values is a no-op.
  await assertSucceeds(updateDoc(me, { fullName: 'Alice B', dailyPrayerTarget: 7, updatedAt: serverTimestamp() }));
  await assertSucceeds(setDoc(me, { latitude: 32.64, longitude: -117.08, fullName: 'Alice C' }, { merge: true }));
});

test('primary location: a client-chosen confirmation time is refused', async () => {
  await assertFails(updateDoc(doc(alice(), 'users/alice'), {
    latitude: 32.64, longitude: -117.08, locationConfirmedAt: new Date('2020-01-01'),
  }));
});

test('primary location: existing users with saved coordinates are locked with no migration', async () => {
  await env.withSecurityRulesDisabled(async (ctx) => {
    await setDoc(doc(ctx.firestore(), 'users/bob'), { fullName: 'Bob', email: 'b@example.com', address: 'Old', latitude: 32.6, longitude: -117.0 });
  });
  await assertFails(updateDoc(doc(bob(), 'users/bob'), { address: 'New', latitude: 32.7, longitude: -117.1 }));
  await assertSucceeds(updateDoc(doc(bob(), 'users/bob'), { dailyPrayerTarget: 9 }));
});

test('server-only location records: no client access', async () => {
  await env.withSecurityRulesDisabled(async (ctx) => {
    await setDoc(doc(ctx.firestore(), 'primary_locations/alice'), { latitude: 1, longitude: 2 });
    await setDoc(doc(ctx.firestore(), 'location_corrections/c1'), { uid: 'alice' });
  });
  for (const p of ['primary_locations/alice', 'location_corrections/c1']) {
    await assertFails(getDoc(doc(alice(), p)));
    await assertFails(setDoc(doc(alice(), p), { latitude: 3 }));
    await assertFails(deleteDoc(doc(alice(), p)));
  }
});

// ---- Compatibility with app builds already installed (1.0.0, before the
// fixed location). The exact writes those builds make (git HEAD
// lib/core/data/user_repository.dart updateFields/updateLocation and
// AuthService.updateLocation): set(..., merge) + updatedAt server time.
test('old app: location setup write (no saved home yet) still succeeds', async () => {
  await assertSucceeds(setDoc(doc(alice(), 'users/alice'), {
    address: '1 Test St, Chula Vista, CA', latitude: 32.64, longitude: -117.08,
    searchRadiusKm: 5, dailyPrayerTarget: 10, updatedAt: serverTimestamp(),
  }, { merge: true }));
});

test('old app: the removed "Change home address" editor write is refused once a home exists', async () => {
  await env.withSecurityRulesDisabled(async (ctx) => {
    await setDoc(doc(ctx.firestore(), 'users/bob'), { fullName: 'Bob', email: 'b@example.com',
      address: '1 Test St, Chula Vista, CA', latitude: 32.64, longitude: -117.08 });
  });
  const me = doc(bob(), 'users/bob');
  // HomeAddressService.save → UserRepository.updateLocation (no radiusHomes).
  await assertFails(setDoc(me, {
    address: '9 Other Ave, San Diego, CA', latitude: 32.75, longitude: -117.15, updatedAt: serverTimestamp(),
  }, { merge: true }));
  // Old setup screen reopened by a user who already has a home: also refused.
  await assertFails(setDoc(me, {
    address: '9 Other Ave, San Diego, CA', latitude: 32.75, longitude: -117.15,
    searchRadiusKm: 5, dailyPrayerTarget: 10, updatedAt: serverTimestamp(),
  }, { merge: true }));
  // Everything else the old app writes keeps working.
  await assertSucceeds(setDoc(me, { dailyPrayerTarget: 12, updatedAt: serverTimestamp() }, { merge: true }));
  await assertSucceeds(setDoc(me, { radiusHomes: 25, updatedAt: serverTimestamp() }, { merge: true }));
  await assertSucceeds(setDoc(doc(bob(), 'users/bob/household_status/h1'), status(), { merge: true }));
});
