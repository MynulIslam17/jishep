'use strict';
// The paid Rancho del Rey pilot, rebuilt from the SAVED Melissa recordings
// (functions/.melissa-recordings, git-ignored, real data), plus location
// scenarios. Zero network: the recorder replays only, the fetch under it
// throws, and test/no_network.js blocks every non-local host.
//
// The recordings exist only on the developer's machine; without them the
// real-data tests are skipped (the synthetic ones always run).
const { test, before, beforeEach } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const { initializeApp, getApps } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const { discoverOwnersAtHome: discoverOwners } = require('./support');
const geo = require('../src/property_cache');
const pilot = require('../tool/pilot_scenarios');

const NOW = new Date('2026-11-22T12:00:00Z');
const haveRecordings = fs.existsSync(pilot.RECORDINGS) && fs.readdirSync(pilot.RECORDINGS).length >= 53;
const real = haveRecordings ? test : test.skip;

let db;
before(() => {
  if (!getApps().length) initializeApp({ projectId: 'demo-gps-cielo-functions' });
  db = getFirestore();
});
beforeEach(async () => {
  for (const c of ['primary_locations', 'users', 'melissa_usage', 'owner_scans', 'owner_properties', 'owner_searches', 'address_points', 'discovery_jobs']) {
    await db.recursiveDelete(db.collection(c));
  }
});

// Old apps still send target 50: served the 10-home maximum.
const cacheOnly = (uid, latitude, longitude, over = {}) => discoverOwners({
  db, uid, data: { latitude, longitude, target: 50 }, key: 'none', now: NOW,
  config: { enabled: false, allowOwnerNames: true, sharedCache: true, ...over },
  reverse: async () => { throw new Error('Melissa must not be called'); },
  property: async () => { throw new Error('Melissa must not be called'); },
});

real('the pilot purchase is rebuilt from the recordings alone; its home gets only homes within 150 m (0 network, 0 unrecorded)', async () => {
  const { result, events, seeded } = await pilot.rebuildPilot(db, { now: NOW });
  assert.deepEqual(events, { replay: 53, not_recorded: 0, network: 0 });
  // The same Melissa answers as the original 1-mile run: 100 x 2 + 52 x 9.
  assert.equal(seeded.stats.addressesFound, 100);
  assert.equal(seeded.stats.lookups, 52);
  assert.equal(seeded.stats.notFound, 2);
  assert.equal(seeded.stats.named, 50);
  assert.equal(seeded.credits, 668);
  assert.equal(globalThis.__blockedFetches.length, 0);
  // Stored once: 1 scan, 52 property answers (50 named + 2 not found).
  assert.equal((await db.collection('owner_scans').get()).size, 1);
  const props = await db.collection('owner_properties').get();
  assert.equal(props.size, 52);
  assert.equal(props.docs.filter((p) => p.get('status') === 'named').length, 50);
  // Served from the stored 1-mile scan at 0 credits: only what lies within
  // 150 m of the pilot point (one named home there), never padded.
  const d = pilot.describe(result.records);
  assert.equal(d.records, 1);
  assert.equal(d.withOwner, 1);
  assert.equal(d.withAddress, 1);
  assert.equal(d.stableIds, 1);
  assert.deepEqual(d.classes, ['Single Family Residential']);
  assert.ok(d.farthestMeters <= 150);
  assert.equal(result.completeness, 'complete');
  assert.equal(result.credits, 0);
  assert.equal(result.cached, true);
});

real('scenarios A–F around the pilot: reuse, honest completeness, zero Melissa calls', async () => {
  await pilot.rebuildPilot(db, { now: NOW });
  const rows = Object.fromEntries((await pilot.runScenarios(db, { now: NOW })).map((r) => [r.scenario[0], r]));
  for (const r of Object.values(rows)) {
    assert.equal(r.melissaCallsNow, 0);
    assert.equal(r.creditsUsedNow, 0);
    assert.ok(r.namedReturned <= 10);
    assert.ok(r.fillEstimatedCredits <= 240); // one 30-address scan + 20 lookups
  }
  // A: same point, another user: everything within 150 m, provably, free.
  assert.equal(rows.A.namedReturned, 1);
  assert.equal(rows.A.completeness, 'complete');
  assert.equal(rows.A.fillEstimatedCredits, 0);
  // B (50 m): the stored scan covers its whole 150 m disc and no home lies
  // there: provably empty, nothing to buy (no new scan).
  assert.equal(rows.B.completeness, 'empty');
  assert.equal(rows.B.coveredMeters, 150);
  assert.equal(rows.B.fillEstimatedCredits, 0);
  // C, D: stored addresses reach in only partly: honest "partial".
  for (const k of ['C', 'D']) {
    assert.equal(rows[k].completeness, 'partial', k);
    assert.ok(rows[k].fillEstimatedCredits > 0, k);
  }
  assert.equal(rows.C.namedReturned, 4);
  assert.ok(rows.C.coveredMeters > rows.D.coveredMeters);
  // E, F: nothing stored there: a cache miss, never a call.
  for (const k of ['E', 'F']) {
    assert.equal(rows[k].namedReturned, 0, k);
    assert.equal(rows[k].completeness, 'unknown', k);
    assert.equal(rows[k].fillReverseGeoCoder, 1, k);
  }
});

real('restart / repeat visit by the same user: identical result, 0 credits, no calls', async () => {
  await pilot.rebuildPilot(db, { uid: 'alice', shared: false, now: NOW });
  const a = await cacheOnly('alice', pilot.PILOT.latitude, pilot.PILOT.longitude, { sharedCache: false });
  const b = await cacheOnly('alice', pilot.PILOT.latitude, pilot.PILOT.longitude, { sharedCache: false });
  assert.equal(a.records.length, 1);
  assert.deepEqual(a.records, b.records);
  assert.equal(b.completeness, 'complete');
  // Without the licensed shared cache another user gets nothing from Alice.
  const bob = await cacheOnly('bob', pilot.PILOT.latitude, pilot.PILOT.longitude, { sharedCache: false });
  assert.equal(bob.records.length, 0);
});

// ---- Synthetic fixtures (always run) -----------------------------------

const P = { latitude: 32.6435, longitude: -117.0185 };
const ON = { enabled: true, allowOwnerNames: true, sharedCache: true, perUserDaily: 50, globalDailyCredits: 1e6 };
/** n addresses on a ring grid around (lat, lon), ids from `base`. */
function grid(lat, lon, n, base, spacing = 30) {
  const out = [];
  for (let i = 0; out.length < n; i++) {
    const ring = Math.floor(Math.sqrt(i));
    const [a, o] = geo.offset(lat, lon, spacing * (ring + 1), i * 2.399963);
    out.push({
      id: `mel:${base + out.length}`, mak: String(base + out.length), suite: null, units: 0,
      line: `${base + out.length} TEST ST`, city: 'Chula Vista', state: 'CA', zip: '91910',
      latitude: a, longitude: o, distanceMeters: null,
    });
  }
  return out;
}
const namedProperty = (calls) => async (a) => {
  calls.push(a.mak);
  return {
    status: 'found', mak: a.mak, parcelId: `06073:${a.mak}`, useCode: '385', useGroup: 'Residential',
    address: { line: a.line, zip: a.zip }, owner: { name: `OWNER ${a.mak} TEST`, secondName: null },
  };
};

test('G: geohash boundary: a scan just across a cell edge is found and reused', async () => {
  // Precision-5 cells are 0.0439453125° tall; this latitude is an edge.
  const edge = Math.ceil(P.latitude / 0.0439453125) * 0.0439453125;
  const south = { latitude: edge - 0.0003, longitude: P.longitude };
  const north = { latitude: edge + 0.0003, longitude: P.longitude };
  assert.notEqual(geo.geohash(south.latitude, south.longitude, 5), geo.geohash(north.latitude, north.longitude, 5));
  const calls = [];
  const homes = grid(south.latitude, south.longitude, 100, 7000, 15);
  await discoverOwners({ db, uid: 'a', data: south, key: 'k', now: NOW, config: ON,
    reverse: async () => ({ status: 'ok', records: homes }), property: namedProperty(calls) });
  const before = calls.length;
  const r = await cacheOnly('b', north.latitude, north.longitude);
  assert.equal(r.stats.scans, 1);
  assert.equal(r.records.length, 10);
  assert.equal(calls.length, before);
});

test('I: overlapping areas: shared addresses counted once, no property ever paid twice', async () => {
  const calls = [];
  const reverses = [];
  // B is 60 m east of A: A's 10+ named homes lie inside B's 150 m disc, but
  // A's capped scan (30 addresses, complete to ~149 m around A) covers only
  // ~89 m around B, less than the distance of B's 10th home.
  const [bLat, bLon] = geo.offset(P.latitude, P.longitude, 60, Math.PI / 2);
  const areaA = grid(P.latitude, P.longitude, 30, 8000, 25); // capped scan (recs 30)
  // B's scan: the 10 of A's addresses nearest to B, plus 20 new ones.
  const dB = (x) => geo.haversineMeters(bLat, bLon, x.latitude, x.longitude);
  const nearB = [...areaA].sort((x, y) => dB(x) - dB(y)).slice(0, 10);
  const areaB = [...nearB, ...grid(bLat, bLon, 20, 9000, 25)];
  const reverse = async (p) => {
    reverses.push(p);
    return { status: 'ok', records: reverses.length === 1 ? areaA : areaB };
  };
  await discoverOwners({ db, uid: 'a', data: P, key: 'k', now: NOW, config: ON, reverse, property: namedProperty(calls) });
  assert.equal(calls.length, 12); // 3 batches of 4, then 10 named
  // B, default (fill only): 10 stored names reused, nothing paid.
  const fill = await discoverOwners({ db, uid: 'b', data: { latitude: bLat, longitude: bLon }, key: 'k', now: NOW,
    config: ON, reverse, property: namedProperty(calls) });
  assert.equal(fill.records.length, 10);
  assert.equal(fill.cached, true);
  assert.equal(reverses.length, 1);
  assert.equal(calls.length, 12);
  assert.equal(fill.completeness, 'partial');
  // B again, paying to PROVE the nearest 10: one scan at B, and only
  // addresses never looked up before are paid for.
  const prove = await discoverOwners({ db, uid: 'c', data: { latitude: bLat, longitude: bLon }, key: 'k', now: NOW,
    config: { ...ON, completeCoverage: true }, reverse, property: namedProperty(calls) });
  assert.equal(reverses.length, 2);
  assert.equal(new Set(calls).size, calls.length);
  assert.ok(prove.stats.duplicateAddresses >= 10, String(prove.stats.duplicateAddresses));
  assert.equal(prove.records.length, 10);
  assert.ok(calls.slice(12).every((m) => !calls.slice(0, 12).includes(m)));
});

test('M: unmatched addresses are remembered (negative cache) and not retried', async () => {
  const homes = grid(P.latitude, P.longitude, 10, 6000);
  const calls = [];
  const property = async (a) => { calls.push(a.mak); return { status: 'not_found' }; };
  await discoverOwners({ db, uid: 'a', data: P, key: 'k', now: NOW, config: ON,
    reverse: async () => ({ status: 'ok', records: homes }), property });
  assert.equal(calls.length, 10);
  const again = await discoverOwners({ db, uid: 'b', data: P, key: 'k', now: NOW, config: ON,
    reverse: async () => { throw new Error('no'); }, property });
  assert.equal(calls.length, 10);
  assert.equal(again.completeness, 'empty'); // the whole radius is known: no homes
});
