'use strict';
// Rebuilds the Rancho del Rey pilot into the cache-first property index FROM
// THE SAVED MELISSA RECORDINGS ONLY, then runs the location scenarios
// against it. Zero network: the fetch under the recorder throws.
//
//   FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 node tool/pilot_scenarios.js [projectId] [--shared|--uid=<uid>]
//
// Prints COUNTS ONLY (no owner names, no addresses).
const path = require('path');
const { melissaFetch } = require('../src/recorder');
const { reverseLookup } = require('../src/discover');
const { lookupProperty } = require('../src/melissa');
const owners = require('../src/owners');

// discoverOwners searches only around the caller's SAVED home: each simulated
// user gets users/{uid} at the point it represents (local/emulator only).
async function discoverOwners(args) {
  const { db, uid, data } = args;
  const home = { latitude: data.latitude, longitude: data.longitude };
  await db.doc(`users/${uid}`).set(home, { merge: true });
  await db.doc(`primary_locations/${uid}`).set(home);
  return owners.discoverOwners({ verified: true, appVerified: true, ...args });
}
const geo = require('../src/property_cache');

const PILOT = { latitude: 32.6435, longitude: -117.0185 };
const RECORDINGS = path.join(__dirname, '..', '.melissa-recordings');

function replayOnly(dir = RECORDINGS) {
  const events = { replay: 0, not_recorded: 0, network: 0 };
  const fetchImpl = melissaFetch({
    dir,
    replayOnly: true,
    realFetch: async () => { events.network++; throw new Error('network forbidden'); },
    onEvent: (e) => { events[e] = (events[e] || 0) + 1; },
  });
  return { fetchImpl, events };
}

/**
 * Rebuilds the pilot from recordings (Reverse + Property replays) exactly as
 * it was bought on 2026-11-22: ONE 1-mile, 100-address Reverse GeoCoder scan
 * and the 52 nearest Property lookups (50 named + 2 not found), stored in the
 * cache-first index. The live code no longer makes 1-mile scans (150 m / 10
 * homes ceiling, src/owners.js), so the stored answers are written here from
 * the replays with the same helpers discoverOwners uses; then discoverOwners
 * serves the pilot point from that cache (0 calls, 0 credits).
 *
 * Returns {result, events, seeded} where `seeded` counts the replayed
 * purchase (credits, lookups, stats) and `result` is the served neighborhood.
 */
async function rebuildPilot(db, { uid = 'pilot-rebuild', shared = true, now = new Date(), dir, days = 365 } = {}) {
  const { fetchImpl, events } = replayOnly(dir);
  const cfg = { ...owners.OWNER_DEFAULTS, includeMultiFamily: false };
  const scope = geo.scopeOf(db, { shared, uid });
  const found = await reverseLookup({ ...PILOT, recs: 100, miles: 1, apartments: false }, 'replay-only', { fetchImpl });
  if (found.status === 'error') throw Object.assign(new Error(found.error), { code: 'unavailable', reason: found.error });
  await scope.scans.doc(geo.scanIdFor(PILOT.latitude, PILOT.longitude, geo.SCAN_OPTIONS)).set(geo.scanDoc({
    ...PILOT, records: found.records, recs: 100, miles: 1, now, days,
  }));
  const queue = found.records
    .filter((c) => !c.suite && !(c.units > 0))
    .map((c) => ({ ...c, d: geo.haversineMeters(PILOT.latitude, PILOT.longitude, c.latitude, c.longitude) }))
    .sort((a, b) => a.d - b.d);
  const stats = { addressesFound: found.records.length, lookups: 0, notFound: 0, mismatch: 0, excluded: 0, named: 0 };
  const store = (c, status, p, cls) => scope.properties.doc(c.id).set(geo.propertyDoc({
    candidate: c, status, property: p, classification: cls, now, days,
  }));
  // Nearest first, 4 at a time, until 50 named: the original run's order.
  for (let next = 0; next < queue.length && stats.named < 50; next += 4) {
    const batch = queue.slice(next, next + 4);
    stats.lookups += batch.length;
    await Promise.all(batch.map(async (c) => {
      const p = await lookupProperty({ mak: c.mak, line: c.line, city: c.city, state: c.state, zip: c.zip, requestId: c.id },
        'replay-only', { includeOwner: true, fetchImpl, retries: 0 });
      if (p.status === 'error') throw Object.assign(new Error(p.error), { code: 'unavailable', reason: p.error });
      if (p.status !== 'found') { stats.notFound++; return store(c, 'not_found', null, null); }
      if (!owners.sameAddress(c, p)) { stats.mismatch++; return store(c, 'mismatch', null, null); }
      const cls = owners.classify(p);
      if (!owners.accepts(cls.kind, cfg)) {
        stats.excluded++;
        const status = ['multi_family', 'unclassified'].includes(cls.kind) ? cls.kind : 'non_residential';
        return store(c, status, p, cls);
      }
      if (!p.owner || !p.owner.name) { stats.excluded++; return store(c, 'no_owner', p, cls); }
      stats.named++;
      return store(c, geo.NAMED, p, cls);
    }));
  }
  const seeded = { stats, credits: found.records.length * 2 + stats.lookups * 9 };
  // Served like any user's request: cache only, nothing can be called.
  const result = await discoverOwners({
    db, uid, data: { ...PILOT }, key: 'replay-only', now,
    config: { enabled: false, allowOwnerNames: true, sharedCache: shared, legacyCache: false },
    reverse: async () => { events.network++; throw new Error('network forbidden'); },
    property: async () => { events.network++; throw new Error('network forbidden'); },
  });
  return { result, events, seeded };
}

const SCENARIOS = [
  ['A same location', 0, 0],
  ['B 50 m', 50, Math.PI / 4],
  ['C 200 m', 200, Math.PI / 4],
  ['D 400 m', 400, Math.PI / 4],
  ['E 2 km', 2000, Math.PI / 4],
  ['F 5 km', 5000, Math.PI / 4],
];

/** Cache-only reads at each scenario point (discovery OFF: nothing can be called). */
async function runScenarios(db, { uid = 'user-b', shared = true, now = new Date() } = {}) {
  const rows = [];
  for (const [name, meters, bearing] of SCENARIOS) {
    const [latitude, longitude] = meters ? geo.offset(PILOT.latitude, PILOT.longitude, meters, bearing) : [PILOT.latitude, PILOT.longitude];
    const calls = { reverse: 0, property: 0 };
    const r = await discoverOwners({
      db, uid, data: { latitude, longitude }, key: 'none', now,
      config: { enabled: false, allowOwnerNames: true, sharedCache: shared },
      reverse: async () => { calls.reverse++; throw new Error('forbidden'); },
      property: async () => { calls.property++; throw new Error('forbidden'); },
    });
    rows.push({
      scenario: name,
      cachedAddressesNearby: r.stats.candidates,
      namedReturned: r.records.length,
      duplicatesEliminated: (r.stats.duplicateAddresses || 0) + (r.stats.duplicateParcel || 0),
      coveredMeters: r.coveredMeters,
      completeness: r.completeness,
      provablyNearest10: r.completeness === 'complete' && r.records.length === owners.MAX_TARGET,
      fillReverseGeoCoder: r.missing.scanNeeded ? 1 : 0,
      fillPropertyLookups: r.missing.lookupsNeeded,
      fillEstimatedCredits: r.missing.estimatedCredits,
      proveReverseGeoCoder: r.missing.toProve.scanNeeded ? 1 : 0,
      provePropertyLookups: r.missing.toProve.lookupsNeeded,
      proveEstimatedCredits: r.missing.toProve.estimatedCredits,
      creditsUsedNow: r.credits,
      melissaCallsNow: calls.reverse + calls.property,
      firestoreReads: r.firestoreReads,
    });
  }
  return rows;
}

/** Counts that describe the recovered pilot records (no names). */
function describe(records) {
  return {
    records: records.length,
    withOwner: records.filter((r) => r.owner && r.owner.name).length,
    withSecondOwner: records.filter((r) => r.owner && r.owner.secondName).length,
    trusts: records.filter((r) => r.owner && r.owner.isTrust).length,
    companies: records.filter((r) => r.owner && r.owner.isCompany).length,
    withAddress: records.filter((r) => r.line && r.zip).length,
    stableIds: records.filter((r) => /^mel:\d+$/.test(r.id)).length,
    classes: [...new Set(records.map((r) => r.classification && r.classification.label))],
    farthestMeters: Math.max(...records.map((r) => r.distanceMeters)),
  };
}

module.exports = { PILOT, RECORDINGS, rebuildPilot, runScenarios, describe, replayOnly };

if (require.main === module) {
  (async () => {
    const { initializeApp } = require('firebase-admin/app');
    const { getFirestore } = require('firebase-admin/firestore');
    if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error('emulator only (FIRESTORE_EMULATOR_HOST)');
    const projectId = process.argv[2] || 'demo-gps-cielo-functions';
    const uidArg = process.argv.find((a) => a.startsWith('--uid='));
    const shared = !uidArg;
    initializeApp({ projectId });
    const db = getFirestore();
    const uid = uidArg ? uidArg.slice(6) : 'pilot-rebuild';
    const { result, events, seeded } = await rebuildPilot(db, { uid, shared });
    // The rebuild replayed saved answers and wrote them directly: no
    // credits were reserved or counted (nothing was billed); note the replay.
    const { FieldValue } = require('firebase-admin/firestore');
    const now = new Date();
    await db.collection('melissa_usage').doc(now.toISOString().slice(0, 10)).set({
      replayedCredits: FieldValue.increment(seeded.credits), replayedRequests: FieldValue.increment(events.replay),
    }, { merge: true });
    console.log(JSON.stringify({ projectId, shared, uid: shared ? null : '(given)', events, replayed: seeded,
      completeness: result.completeness, credits: result.credits, pilot: describe(result.records) }, null, 1));
    if (shared) console.table(await runScenarios(db));
  })().catch((e) => { console.error(e.message); process.exit(1); });
}
