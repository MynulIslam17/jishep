'use strict';
// Client requirement (2026-11-28): a neighborhood is AT MOST 10 homes, all
// within 150 m of the saved home (hard ceilings in src/owners.js). Firestore
// emulator + fake Melissa functions that count calls; owner names say
// "TEST": synthetic, never real people.
const { test, before, beforeEach } = require('node:test');
const assert = require('node:assert/strict');
const { initializeApp, getApps } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const { discoverOwners, checkNeighborhood, validateOwners, MAX_TARGET, MAX_SEARCH_METERS } = require('../src/owners');
const { buildReverseUrl } = require('../src/discover');
const { parsePropertyResponse } = require('../src/melissa');
const cache = require('../src/property_cache');

let db;
before(() => {
  if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error('Run with the Firestore emulator (npm test)');
  if (!getApps().length) initializeApp({ projectId: 'demo-gps-cielo-functions' });
  db = getFirestore();
});
beforeEach(async () => {
  for (const c of ['primary_locations', 'users', 'melissa_usage', 'owner_areas', 'owner_scans', 'owner_properties', 'discovery_jobs']) {
    await db.recursiveDelete(db.collection(c));
  }
});

const NOW = new Date('2026-11-28T12:00:00Z');
const HOME = { latitude: 32.6401, longitude: -117.0842 };
const ON = { enabled: true, allowOwnerNames: true, sharedCache: true, globalDailyCredits: 1e6 };
// A configuration asking for far more than the ceilings allow.
const GREEDY = { ...ON, maxMeters: 5000, maxMiles: 5, reverseRecords: 100, maxLookups: 80, perRequestMaxCredits: 920 };

// An address `m` meters north of the home (MAK 6000 + n).
const at = (n, m, over = {}) => ({
  id: `mel:${6000 + n}`, mak: String(6000 + n), suite: null, units: 0,
  line: `${100 + n} TEST ST`, city: 'Chula Vista', state: 'CA', zip: '91910',
  latitude: HOME.latitude + m / 111195, longitude: HOME.longitude, ...over,
});
const counted = (fn) => { const f = async (...a) => { f.calls.push(a); return fn(...a); }; f.calls = []; return f; };
const never = () => counted(async () => { throw new Error('Melissa must not be called'); });
const reverseWith = (records) => counted(async () => ({ status: 'ok', records }));
const body = (mak) => ({
  Version: 'test', TransmissionResults: '', TotalRecords: 1,
  Records: [{
    Results: 'YS01,YS02',
    Parcel: { FIPSCode: '06073', UnformattedAPN: `APN-${mak}` },
    PropertyAddress: { Address: 'X', City: 'Chula Vista', State: 'CA', Zip: '91910-1234', MAK: mak, Latitude: '32.64', Longitude: '-117.08' },
    PrimaryOwner: { Name1Full: `OWNER ${mak} TEST`, Name2Full: '', CompanyFlag: '', TrustFlag: '' },
    PropertyUseInfo: { YearBuilt: '1978', PropertyUseGroup: 'Residential', PropertyUseStandardized: '385' },
    PropertySize: {},
  }],
});
const property = () => counted(async (a, _k, opts) => parsePropertyResponse(body(a.mak), opts));
const maksOf = (fn) => fn.calls.map((c) => c[0].mak);
const setHome = (uid = 'alice') => db.doc(`users/${uid}`).set(HOME, { merge: true });
const ask = (over = {}) => discoverOwners({
  db, uid: 'alice', key: 'k', now: NOW, config: ON, verified: true, appVerified: true, data: {}, ...over,
});

/** Stores one scan at the home and (optionally) every address as named. */
async function seed(records, { recs = 100, miles = 1, named = true } = {}) {
  await db.collection('owner_scans').doc(cache.scanIdFor(HOME.latitude, HOME.longitude, cache.SCAN_OPTIONS))
    .set(cache.scanDoc({ ...HOME, records, recs, miles, now: NOW, days: 365 }));
  if (!named) return;
  for (const c of records) {
    await db.collection('owner_properties').doc(c.id).set(cache.propertyDoc({
      candidate: c, status: cache.NAMED, now: NOW, days: 365,
      property: { owner: { name: `OWNER ${c.mak} TEST` }, parcelId: `P-${c.mak}` }, classification: { kind: 'single_family' },
    }));
  }
}

test('ceilings are exported: 10 homes, 150 m', () => {
  assert.equal(MAX_TARGET, 10);
  assert.equal(MAX_SEARCH_METERS, 150);
});

test('validateOwners clamps an old app\'s target 50 to 10', () => {
  assert.equal(validateOwners({ target: 50 }).target, 10);
  assert.equal(validateOwners({}).target, 10);
  assert.equal(validateOwners({ target: 10 }).target, 10);
  assert.equal(validateOwners({ target: 3 }).target, 3);
});

test('never more than 10 homes, even when the configuration asks for 5000 m and the app for 50', async () => {
  await setHome();
  // 60 residential addresses every 5 m: 30 of them inside 150 m.
  const records = Array.from({ length: 60 }, (_, i) => at(i + 1, 5 * (i + 1)));
  const reverse = reverseWith(records);
  const prop = property();
  const r = await ask({ config: GREEDY, data: { target: 50 }, reverse, property: prop });
  assert.equal(r.records.length, 10);
  assert.ok(r.records.every((x) => x.distanceMeters <= 150));
  // The scan asked for 150 m whatever maxMeters said, and no lookup beyond.
  assert.ok(reverse.calls[0][0].miles <= 150 / cache.MILE_M + 1e-9);
  assert.ok(prop.calls.length <= 12, String(prop.calls.length));
  // Cache-only, same greedy settings: still 10.
  const again = await ask({ config: { ...GREEDY, enabled: false }, data: { target: 50 }, reverse: never(), property: never() });
  assert.equal(again.records.length, 10);
});

test('a home at 160 m is never returned nor looked up; one at 140 m is', async () => {
  await setHome();
  const near = at(1, 140);
  const far = at(2, 160);
  const prop = property();
  const r = await ask({ config: GREEDY, reverse: reverseWith([near, far]), property: prop });
  assert.deepEqual(r.records.map((x) => x.id), [near.id]);
  assert.deepEqual(maksOf(prop), [near.mak]); // the 160 m address was never bought
  assert.equal((await db.doc(`owner_properties/${far.id}`).get()).exists, false);
  // Even when the 160 m home is already stored as named, it is not shown.
  await db.collection('owner_properties').doc(far.id).set(cache.propertyDoc({
    candidate: far, status: cache.NAMED, now: NOW, days: 365,
    property: { owner: { name: 'OWNER FAR TEST' } }, classification: { kind: 'single_family' },
  }));
  const cached = await ask({ config: { ...GREEDY, enabled: false }, reverse: never(), property: never() });
  assert.deepEqual(cached.records.map((x) => x.id), [near.id]);
});

test('only 4 eligible homes within 150 m: exactly 4, complete, no padding, no duplicates', async () => {
  await setHome();
  const records = [
    at(1, 20), at(2, 50), at(3, 90), at(4, 130),
    at(1, 20), // the same address listed twice
    at(5, 60, { suite: 'APT 2' }), // a unit: skipped
    at(6, 100, { units: 8 }), // a multi-unit building: skipped
    at(7, 200), at(8, 400), at(9, 800), // beyond 150 m
  ];
  const prop = property();
  const r = await ask({ reverse: reverseWith(records), property: prop });
  const ids = r.records.map((x) => x.id);
  assert.deepEqual(ids, ['mel:6001', 'mel:6002', 'mel:6003', 'mel:6004']);
  assert.equal(new Set(ids).size, ids.length);
  assert.equal(r.completeness, 'complete');
  assert.equal(r.coverage, 'partial'); // fewer than 10 exist: shown as they are
  assert.deepEqual(maksOf(prop).sort(), ['6001', '6002', '6003', '6004']);
  // Asked again: the same 4, free.
  const again = await ask({ reverse: never(), property: never() });
  assert.deepEqual(again.records.map((x) => x.id), ids);
  assert.equal(again.completeness, 'complete');
});

test('a stored 1-mile capped scan that covers 150 m is reused: 0 Melissa calls', async () => {
  await setHome();
  // The pilot-era scan: 100 addresses (Melissa's cap) every 5 m → complete
  // up to ~499 m, which covers the whole 150 m disc.
  const records = Array.from({ length: 100 }, (_, i) => at(i + 1, 5 * (i + 1)));
  await seed(records, { recs: 100, miles: 1 });
  const reverse = never();
  const prop = never();
  const r = await ask({ reverse, property: prop });
  assert.equal(reverse.calls.length + prop.calls.length, 0);
  assert.equal(r.records.length, 10);
  assert.equal(r.credits, 0);
  assert.equal(r.cached, true);
  assert.equal(r.completeness, 'complete');
  assert.equal(r.coveredMeters, 150);
});

test('a stored scan covering 150 m with unresolved addresses: lookups only, never a new scan', async () => {
  await setHome();
  const records = Array.from({ length: 100 }, (_, i) => at(i + 1, 5 * (i + 1)));
  await seed(records, { recs: 100, miles: 1, named: false });
  const reverse = never();
  const prop = property();
  const r = await ask({ reverse, property: prop });
  assert.equal(reverse.calls.length, 0);
  assert.equal(r.records.length, 10);
  assert.ok(maksOf(prop).every((m) => (Number(m) - 6000) * 5 <= 150));
});

test('a new area: the Reverse GeoCoder is asked for 150 m (~0.094 mi) and 30 records', async () => {
  await setHome();
  const reverse = reverseWith([at(1, 10)]);
  await ask({ config: GREEDY, reverse, property: property() });
  assert.equal(reverse.calls.length, 1);
  const p = reverse.calls[0][0];
  assert.ok(Math.abs(p.miles - 150 / 1609.344) < 1e-9, String(p.miles));
  // Default records per scan (GREEDY's 100 is a setting; the default is 30).
  const def = reverseWith([at(1, 10)]);
  await setHome('bob');
  await db.recursiveDelete(db.collection('owner_scans'));
  await ask({ uid: 'bob', reverse: def, property: property() });
  assert.equal(def.calls[0][0].recs, 30);
  assert.ok(Math.abs(def.calls[0][0].miles - 150 / 1609.344) < 1e-9);
  // The URL rounds the radius UP to 0.001 mi so the scan reaches 150 m.
  const url = new URL(buildReverseUrl({ ...HOME, recs: 30, miles: def.calls[0][0].miles }, 'KEY'));
  assert.equal(url.searchParams.get('dist'), '0.094');
  assert.equal(url.searchParams.get('recs'), '30');
  assert.ok(Number(url.searchParams.get('dist')) * 1609.344 >= 150);
});

test('a fractional-radius scan that answers nothing (or an error) is asked once more at 1 mile, never stored as empty', async () => {
  await setHome();
  // First answer: no records (as if 0.094 were read as 0); second: real homes.
  const reverse = counted(async (p) => (p.miles < 1
    ? { status: 'ok', records: [] }
    : { status: 'ok', records: [at(1, 20), at(2, 60), at(3, 400)] }));
  const r = await ask({ reverse, property: property() });
  assert.equal(reverse.calls.length, 2);
  assert.equal(reverse.calls[1][0].miles, 1);
  assert.equal(reverse.calls[1][0].recs, 30);
  // Only the homes inside 150 m are shown.
  assert.deepEqual(r.records.map((x) => x.id), ['mel:6001', 'mel:6002']);
  assert.notEqual(r.completeness, 'empty');

  // An error on the fractional call: same single retry.
  await db.recursiveDelete(db.collection('owner_scans'));
  await setHome('bob');
  const errFirst = counted(async (p) => (p.miles < 1
    ? { status: 'error', error: 'melissa_error', records: [] }
    : { status: 'ok', records: [at(4, 30)] }));
  await ask({ uid: 'bob', reverse: errFirst, property: property() });
  assert.equal(errFirst.calls.length, 2);

  // A licence / credit error stops at once (no second call).
  await db.recursiveDelete(db.collection('owner_scans'));
  await setHome('carol');
  const out = counted(async () => ({ status: 'error', error: 'out_of_credits', records: [] }));
  await assert.rejects(ask({ uid: 'carol', reverse: out, property: property() }));
  assert.equal(out.calls.length, 1);
});

// Production 2026-11-28/29: downtown San Francisco (shops, hotels) spent
// 240 credits for 0 homes, then 81 more when the app was opened again.
const notHome = (kind) => counted(async () => kind === 'not_found' ? { status: 'not_found' } : parsePropertyResponse({
  ...body('x'), Records: [{ ...body('x').Records[0], PropertyUseInfo: { PropertyUseGroup: 'Commercial', PropertyUseStandardized: '200' } }],
}, { includeOwner: true }));

test('dead area: the nearest 6 addresses are not homes -> stop at 6 lookups (114 credits), "empty", reopening is free', async () => {
  await setHome();
  const records = Array.from({ length: 30 }, (_, i) => at(i + 1, 3 + i * 2));
  const prop = notHome('not_found');
  const r = await ask({ reverse: reverseWith(records), property: prop });
  assert.equal(prop.calls.length, 6);
  assert.equal(r.credits, 30 * 2 + 6 * 9);
  assert.equal(r.records.length, 0);
  assert.equal(r.completeness, 'empty');
  // Closing and reopening the app: no scan, no lookups, still "empty".
  for (let i = 0; i < 3; i++) {
    const again = await ask({ reverse: never(), property: never() });
    assert.equal(again.completeness, 'empty');
    assert.equal(again.credits || 0, 0);
  }
});

test('dead area stored by the old code (20 of 30 resolved, 0 homes) is "empty": nothing more is bought', async () => {
  await setHome();
  const records = Array.from({ length: 30 }, (_, i) => at(i + 1, 3 + i * 2));
  await seed(records, { recs: 30, miles: 150 / 1609.344, named: false });
  for (const c of records.slice(0, 20)) {
    await db.collection('owner_properties').doc(c.id).set(cache.propertyDoc({
      candidate: c, status: 'non_residential', property: null, classification: null, now: NOW, days: 365,
    }));
  }
  const r = await ask({ reverse: never(), property: never() });
  assert.equal(r.completeness, 'empty');
  assert.equal(r.records.length, 0);
});

test('a mixed block: a shop first, then houses -> keeps looking up and finds the homes', async () => {
  await setHome();
  const records = Array.from({ length: 30 }, (_, i) => at(i + 1, 3 + i * 2));
  const shop = notHome('commercial');
  const house = property();
  const prop = counted(async (a, k, o) => (a.mak === '6001' || a.mak === '6002' ? shop(a, k, o) : house(a, k, o)));
  const r = await ask({ reverse: reverseWith(records), property: prop });
  assert.equal(r.records.length, 10);
  assert.equal(r.completeness, 'complete');
});

// Signup spot check ("Yes, pray here") before the location is saved.
const check = (over = {}) => checkNeighborhood({
  db, uid: 'newbie', key: 'k', now: NOW, config: ON, verified: true, appVerified: true,
  data: { ...HOME }, ...over,
});
const houses = () => Array.from({ length: 30 }, (_, i) => at(i + 1, 8 + i * 4));

test('spot check: houses found -> counts only (no names), stored for the home screen at 0 credits', async () => {
  const prop = property();
  const r = await check({ reverse: reverseWith(houses()), property: prop });
  assert.equal(r.status, 'homes');
  assert.equal(r.homes, 10);
  assert.equal(r.nearestHomeMeters, 8);
  assert.ok(!JSON.stringify(r).includes('OWNER'), 'no owner names in the answer');
  assert.ok(!('records' in r));
  // The user saves the spot: the home screen reads the same 10 houses, free.
  await db.doc('users/newbie').set(HOME);
  const home = await discoverOwners({ db, uid: 'newbie', key: 'k', now: NOW, config: ON, verified: true,
    appVerified: true, data: {}, reverse: never(), property: never() });
  assert.equal(home.records.length, 10);
  assert.equal(home.credits, 0);
});

test('spot check: no houses within 150 m -> "no_homes" (never saved by the app), at most 114 credits', async () => {
  const r = await check({ reverse: reverseWith(houses()), property: notHome('not_found') });
  assert.equal(r.status, 'no_homes');
  assert.equal(r.homes, 0);
  assert.ok(r.credits <= 114, String(r.credits));
  // Checking the same spot again is free and gives the same answer.
  const again = await check({ reverse: never(), property: never() });
  assert.equal(again.status, 'no_homes');
  assert.equal(again.credits, 0);
});

test('spot check: Melissa down -> an error to retry, never "no homes"', async () => {
  await assert.rejects(
    check({ reverse: counted(async () => ({ status: 'error', error: 'network' })), property: never() }),
    (e) => e.reason === 'network',
  );
  const lookupsFail = counted(async () => ({ status: 'error', error: 'network' }));
  const r = await check({ reverse: reverseWith(houses()), property: lookupsFail });
  assert.notEqual(r.status, 'no_homes');
  assert.equal(r.status, 'incomplete');
});

test('spot check: 5 new spots a day per user; cached spots stay free and unlimited', async () => {
  // Cache one spot first (another user).
  await check({ uid: 'other', reverse: reverseWith(houses()), property: property() });
  const cfg = { ...ON, perUserDaily: 5 };
  for (let i = 1; i <= 5; i++) {
    const far = { latitude: HOME.latitude + i * 0.01, longitude: HOME.longitude };
    const recs = houses().map((c) => ({ ...c, id: `${c.id}-${i}`, mak: `${c.mak}${i}`, latitude: c.latitude + i * 0.01 }));
    const r = await check({ config: cfg, data: far, reverse: reverseWith(recs), property: property() });
    assert.equal(r.status, 'homes', `spot ${i}`);
  }
  const sixth = await check({ config: cfg, data: { latitude: HOME.latitude + 0.07, longitude: HOME.longitude },
    reverse: never(), property: never() });
  assert.equal(sixth.status, 'limited');
  assert.equal(sixth.reason, 'user_daily_limit');
  // The cached spot is still answered, for free.
  const cached = await check({ config: cfg, reverse: never(), property: never() });
  assert.equal(cached.status, 'homes');
  assert.equal(cached.credits, 0);
});

test('spot check: unverified account or no App Check -> limited, no Melissa call', async () => {
  const a = await check({ verified: false, reverse: never(), property: never() });
  assert.equal(a.status, 'limited');
  assert.equal(a.reason, 'unverified');
  const b = await check({ appVerified: false, reverse: never(), property: never() });
  assert.equal(b.reason, 'app_check');
});

test('spot check: location is chosen at signup only (a saved home far away -> refused)', async () => {
  await db.doc('primary_locations/newbie').set({ ...HOME, version: 1 });
  await assert.rejects(
    check({ data: { latitude: HOME.latitude + 0.05, longitude: HOME.longitude }, reverse: never(), property: never() }),
    (e) => e.reason === 'location_already_set',
  );
  // The saved spot itself may still be checked.
  const r = await check({ reverse: reverseWith(houses()), property: property() });
  assert.equal(r.status, 'homes');
});
