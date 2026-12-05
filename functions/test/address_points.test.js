'use strict';
// 2026-11-29: the same full address must never buy a second neighborhood
// search because the address search geocoded it to another point. Real
// case: "2130 Fulton Street, San Francisco, CA 94117" was geocoded to
// 37.778997,-122.447555 (10 homes, 240 credits) and, 26 minutes later, to
// 37.779363,-122.451447 (345 m away): a new scan + 14 lookups, 154 credits.
// Firestore emulator + fake Melissa functions that count calls; owner
// names say "TEST": synthetic, never real people.
const { test, before, beforeEach } = require('node:test');
const assert = require('node:assert/strict');
const { initializeApp, getApps } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const { discoverOwners, checkNeighborhood } = require('../src/owners');
const { parsePropertyResponse } = require('../src/melissa');
const { addressKey, addressId } = require('../src/address_key');
const cache = require('../src/property_cache');

let db;
before(() => {
  if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error('Run with the Firestore emulator (npm test)');
  if (!getApps().length) initializeApp({ projectId: 'demo-gps-cielo-functions' });
  db = getFirestore();
});
beforeEach(async () => {
  for (const c of ['primary_locations', 'users', 'melissa_usage', 'owner_areas', 'owner_scans', 'owner_properties',
    'owner_searches', 'address_points', 'discovery_jobs']) {
    await db.recursiveDelete(db.collection(c));
  }
});

const NOW = new Date('2026-11-29T06:30:00Z');
const DAY = 864e5;
const ON = { enabled: true, allowOwnerNames: true, sharedCache: true, globalDailyCredits: 1e6 };
// The two geocodes of the same address (production, 2026-11-29).
const FIRST = { latitude: 37.778997, longitude: -122.447555 };
const SECOND = { latitude: 37.779363, longitude: -122.451447 };
const ADDRESS = '2130 Fulton Street, North of Panhandle, San Francisco, CA 94117, United States';
const ADDRESS_AGAIN = '2130 Fulton St, San Francisco, CA 94117';

const at = (n, m, base = FIRST, over = {}) => ({
  id: `mel:${7000 + n}`, mak: String(7000 + n), suite: null, units: 0,
  line: `${2100 + n} TEST ST`, city: 'San Francisco', state: 'CA', zip: '94117',
  latitude: base.latitude + m / 111195, longitude: base.longitude, ...over,
});
const counted = (fn) => { const f = async (...a) => { f.calls.push(a); return fn(...a); }; f.calls = []; return f; };
const never = () => counted(async () => { throw new Error('Melissa must not be called'); });
const reverseWith = (records) => counted(async () => ({ status: 'ok', records }));
const body = (mak, use = '385', group = 'Residential') => ({
  Version: 'test', TransmissionResults: '', TotalRecords: 1,
  Records: [{
    Results: 'YS01,YS02',
    Parcel: { FIPSCode: '06075', UnformattedAPN: `APN-${mak}` },
    PropertyAddress: { Address: 'X', City: 'San Francisco', State: 'CA', Zip: '94117-1080', MAK: mak, Latitude: '37.77', Longitude: '-122.44' },
    PrimaryOwner: { Name1Full: `OWNER ${mak} TEST`, Name2Full: '', CompanyFlag: '', TrustFlag: '' },
    PropertyUseInfo: { YearBuilt: '1910', PropertyUseGroup: group, PropertyUseStandardized: use },
    PropertySize: {},
  }],
});
const property = () => counted(async (a, _k, opts) => parsePropertyResponse(body(a.mak), opts));
const commercial = () => counted(async (a, _k, opts) => parsePropertyResponse(body(a.mak, '200', 'Commercial'), opts));
const houses = (base = FIRST) => Array.from({ length: 30 }, (_, i) => at(i + 1, 8 + i * 4, base));

const check = (over = {}) => checkNeighborhood({
  db, uid: 'mynul', key: 'k', now: NOW, config: ON, verified: true, appVerified: true,
  data: { ...FIRST, address: ADDRESS }, ...over,
});

// ---------------------------------------------------------------------------
// Address keys

test('address key: spelling, suffixes, ZIP+4, country and neighborhood do not matter', () => {
  const k = addressKey(ADDRESS);
  assert.equal(k, '2130|FULTON ST||94117');
  assert.equal(addressKey(ADDRESS_AGAIN), k);
  assert.equal(addressKey('2130 FULTON ST., SAN FRANCISCO, CA 94117-1080, USA'), k);
  assert.equal(addressKey('10 West First Street, Austin, Texas 78701'), '10|W 1ST ST||78701');
  assert.equal(addressKey('126 Clement St, San Francisco, California'), '126|CLEMENT ST||SAN FRANCISCO|CA');
});

test('B. address key: different house numbers, streets, units or ZIP codes never match', () => {
  const k = addressKey(ADDRESS);
  for (const other of [
    '2140 Fulton Street, San Francisco, CA 94117', // next house
    '2130 Fulton Avenue, San Francisco, CA 94117', // another street type
    '2130 Grove Street, San Francisco, CA 94117', // another street
    '2130 Fulton St Apt 3, San Francisco, CA 94117', // a unit
    '2130 Fulton Street, Sacramento, CA 95825', // another city / ZIP
  ]) assert.notEqual(addressKey(other), k, other);
  assert.notEqual(addressKey('2130 Fulton St Apt 3, San Francisco, CA 94117'),
    addressKey('2130 Fulton St, Apt 4, San Francisco, CA 94117'));
  // Not a full address: no key, never merged with anything.
  for (const vague of ['Fulton Street, San Francisco, CA', 'San Francisco, CA, United States', '94117', '', null, 'x'.repeat(301)]) {
    assert.equal(addressKey(vague), null, String(vague));
  }
});

// ---------------------------------------------------------------------------
// Checks

test('A. same address, geocoded 345 m away: the first point is reused, same 10 homes, 0 credits', async () => {
  assert.ok(cache.haversineMeters(FIRST.latitude, FIRST.longitude, SECOND.latitude, SECOND.longitude) > 300);
  const first = await check({ reverse: reverseWith(houses()), property: property() });
  assert.equal(first.status, 'homes');
  assert.equal(first.homes, 10);
  assert.ok(first.credits > 0);
  assert.equal(first.addressReused, false);
  assert.deepEqual([first.latitude, first.longitude], [FIRST.latitude, FIRST.longitude]);

  const again = await check({ data: { ...SECOND, address: ADDRESS_AGAIN }, reverse: never(), property: never() });
  assert.equal(again.status, 'homes');
  assert.equal(again.homes, 10);
  assert.equal(again.nearestHomeMeters, first.nearestHomeMeters);
  assert.equal(again.credits, 0);
  assert.equal(again.addressReused, true);
  assert.deepEqual([again.latitude, again.longitude], [FIRST.latitude, FIRST.longitude]);

  // The app saves that point: the home screen serves the same homes, free.
  await db.doc('users/mynul').set({ ...FIRST });
  const home = await discoverOwners({ db, uid: 'mynul', key: 'k', now: NOW, config: ON, verified: true,
    appVerified: true, data: {}, reverse: never(), property: never() });
  assert.equal(home.records.length, 10);
  assert.equal(home.credits, 0);
});

test('B. a different house (2140 Fulton) at the second point is searched on its own', async () => {
  await check({ reverse: reverseWith(houses()), property: property() });
  const reverse = reverseWith(houses(SECOND).map((c) => ({ ...c, id: `${c.id}b`, mak: `${c.mak}9` })));
  const other = await check({ data: { ...SECOND, address: '2140 Fulton Street, San Francisco, CA 94117' },
    reverse, property: property() });
  assert.equal(other.addressReused, false);
  assert.deepEqual([other.latitude, other.longitude], [SECOND.latitude, SECOND.longitude]);
  assert.equal(reverse.calls.length, 1);
  assert.equal((await db.collection('address_points').get()).size, 2);
});

test('C. reused across users: another account checking the same address pays nothing', async () => {
  await check({ uid: 'alice', reverse: reverseWith(houses()), property: property() });
  const r = await check({ uid: 'bob', data: { ...SECOND, address: ADDRESS_AGAIN }, reverse: never(), property: never() });
  assert.equal(r.status, 'homes');
  assert.equal(r.credits, 0);
  assert.equal(r.addressReused, true);
});

test('D. reused for 365 days; after that the new geocode is used and stored homes are not bought again', async () => {
  // Property answers stored for 2 years (still valid when the point expires).
  const cfg = { ...ON, cacheDays: 730, scanCacheDays: 365 };
  await check({ config: cfg, reverse: reverseWith(houses()), property: property() });
  const day200 = await check({ config: cfg, now: new Date(NOW.getTime() + 200 * DAY),
    data: { ...SECOND, address: ADDRESS_AGAIN }, reverse: never(), property: never() });
  assert.equal(day200.addressReused, true);
  assert.equal(day200.credits, 0);

  // Day 366: the address point (and the scan) expired. A geocode 30 m north
  // claims the address again; one new scan, no property bought twice.
  const near = { latitude: FIRST.latitude + 30 / 111195, longitude: FIRST.longitude };
  const reverse = reverseWith(houses());
  const day366 = await check({ config: cfg, now: new Date(NOW.getTime() + 366 * DAY),
    data: { ...near, address: ADDRESS }, reverse, property: never() });
  assert.equal(day366.addressReused, false);
  assert.deepEqual([day366.latitude, day366.longitude], [near.latitude, near.longitude]);
  assert.equal(day366.status, 'homes');
  assert.equal(reverse.calls.length, 1);
  const doc = (await db.collection('address_points').doc(addressId(addressKey(ADDRESS))).get()).data();
  assert.equal(doc.latitude, near.latitude);
});

test('E. eligibility is unchanged: a business-only spot stays "no_homes" when reused by address', async () => {
  const shops = houses().slice(0, 8); // the whole 150 m disc, none a home
  const first = await check({ reverse: reverseWith(shops), property: commercial() });
  assert.equal(first.status, 'no_homes');
  const again = await check({ data: { ...SECOND, address: ADDRESS_AGAIN }, reverse: never(), property: never() });
  assert.equal(again.status, 'no_homes');
  assert.equal(again.homes, 0);
  assert.equal(again.credits, 0);
});

test('F. two simultaneous checks of the same address from different points: one paid search', async () => {
  // Houses around whichever point wins the race.
  const reverse = counted(async (p) => ({ status: 'ok', records: houses(p) }));
  const prop = property();
  const [a, b] = await Promise.all([
    check({ uid: 'alice', reverse, property: prop }),
    check({ uid: 'bob', data: { ...SECOND, address: ADDRESS_AGAIN }, reverse, property: prop }),
  ]);
  assert.equal(reverse.calls.length, 1);
  assert.deepEqual([a.latitude, a.longitude], [b.latitude, b.longitude]);
  assert.ok(['homes', 'pending'].includes(a.status) && ['homes', 'pending'].includes(b.status),
    `${a.status} ${b.status}`);
  assert.equal(new Set(prop.calls.map((c) => c[0].mak)).size, prop.calls.length, 'no property bought twice');
  assert.equal((await db.collection('address_points').get()).size, 1);
});

test('a saved point too far from the new geocode (> 600 m) is not trusted: the new point is used', async () => {
  await check({ reverse: reverseWith(houses()), property: property() });
  const far = { latitude: FIRST.latitude + 0.01, longitude: FIRST.longitude }; // ~1.1 km
  const reverse = reverseWith([]);
  const r = await check({ data: { ...far, address: ADDRESS_AGAIN }, reverse, property: never() });
  assert.equal(r.addressReused, false);
  assert.deepEqual([r.latitude, r.longitude], [far.latitude, far.longitude]);
  assert.ok(reverse.calls.length >= 1, 'searched as a new point');
});

test('no address, a vague address or an unverified account: coordinates as sent, nothing stored', async () => {
  const a = await check({ data: { ...FIRST }, reverse: reverseWith(houses()), property: property() });
  assert.equal(a.latitude, undefined);
  const b = await check({ data: { ...SECOND, address: 'San Francisco, CA, United States' }, reverse: reverseWith([]), property: never() });
  assert.equal(b.latitude, undefined);
  const c = await check({ verified: false, data: { latitude: 37.80, longitude: -122.41, address: ADDRESS }, reverse: never(), property: never() });
  assert.equal(c.status, 'limited');
  assert.equal((await db.collection('address_points').get()).size, 0);
  await assert.rejects(check({ data: { ...FIRST, address: 42 } }), (e) => e.reason === 'bad_address');
});

test('an account whose home is already pinned keeps its own point (no "already set" refusal)', async () => {
  await check({ uid: 'alice', reverse: reverseWith(houses()), property: property() });
  // bob's home was pinned at the second geocode before address points existed.
  await check({ uid: 'bob', data: { ...SECOND }, reverse: reverseWith(houses(SECOND).map((c) => ({ ...c, id: `${c.id}b`, mak: `${c.mak}9` }))), property: property() });
  await db.doc('primary_locations/bob').set({ ...SECOND, version: 1 });
  const r = await check({ uid: 'bob', data: { ...SECOND, address: ADDRESS_AGAIN }, reverse: never(), property: never() });
  assert.equal(r.status, 'homes');
  assert.equal(r.credits, 0);
  assert.equal(r.latitude, undefined, 'own point, not the address point');
});
