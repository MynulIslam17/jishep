'use strict';
// Cloud Functions for GPS Para el Cielo (project gps-para-el-cielo).
//
// enrichHousehold: a signed-in user asks Melissa to check the address of one
// household they opened. The Melissa credit license lives in Secret Manager
// (MELISSA_CREDIT_LICENSE) and never reaches the app.
//
// Deploy (needs the Cloud Functions, Cloud Build, Artifact Registry, Secret
// Manager and Cloud Run APIs, and matching roles):
//   firebase functions:secrets:set MELISSA_CREDIT_LICENSE --project gps-para-el-cielo
//   firebase deploy --only functions --project gps-para-el-cielo

const { onCall, HttpsError } = require('firebase-functions/v2/https');
const { defineSecret, defineInt, defineBoolean } = require('firebase-functions/params');
const { logger } = require('firebase-functions');
const { initializeApp } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const { enrichHousehold, EnrichError } = require('./enrich');
const { discoverNearby, DiscoverError, reverseLookup } = require('./discover');
const { discoverOwners, checkNeighborhood, OwnerError, isVerifiedToken, isAppCheckVerified } = require('./owners');
const { checkAddress, lookupProperty } = require('./melissa');

initializeApp();

// Melissa spending guard (src/guard.js), fail closed:
//   deployed: the real fetch, used only when a feature switch is on;
//   Functions emulator: saved responses only (functions/.melissa-recordings,
//     git-ignored, real data). An unrecorded request is refused without any
//     network access unless MELISSA_EMULATOR_LIVE=true is set on purpose.
// installGlobalGuard() also catches code that uses the global fetch.
const { melissaFetchFor, installGlobalGuard } = require('./guard');
installGlobalGuard();
const emulatorFetch = () => melissaFetchFor();

const MELISSA_CREDIT_LICENSE = defineSecret('MELISSA_CREDIT_LICENSE');
const PER_USER_DAILY_LOOKUPS = defineInt('MELISSA_PER_USER_DAILY_LOOKUPS', { default: 20 });
// App-wide daily Melissa credits for ALL endpoints together (src/budget.js).
// 0 = no paid Melissa call at all; the default is 0 so a missing value
// fails closed.
const GLOBAL_DAILY_CREDITS = defineInt('MELISSA_GLOBAL_DAILY_CREDITS', { default: 0 });
// Freshness of stored Melissa answers (blueprint §4.3: 365 days). Expiry
// never deletes anything; a stale record is simply not served as fresh.
const CACHE_DAYS = defineInt('MELISSA_CACHE_DAYS', { default: 365 });
// Firebase App Check, two levels:
// - Soft (MELISSA_REQUIRE_APP_CHECK, default true): a call without a valid
//   App Check token (request.app) still gets stored data, but can never
//   start a paid Melissa lookup. App builds without App Check (1.0.0)
//   keep working on the cache.
// - Hard (ENFORCE_APP_CHECK=true): every call without a valid token is
//   rejected. Only after old app versions are retired
//   (docs/COMPATIBILITY_AUDIT.md). `enforceAppCheck` takes a plain boolean (a
//   params expression is an object and would always count as true), so it
//   is read from the functions .env file at deploy time.
const ENFORCE_APP_CHECK = process.env.ENFORCE_APP_CHECK === 'true';
const REQUIRE_APP_CHECK = defineBoolean('MELISSA_REQUIRE_APP_CHECK', { default: true });
const appVerified = (request) => isAppCheckVerified(request.app);
// Owner names from Melissa Property (public record): OFF until Melissa's
// license is confirmed to allow showing them (app owner, 2026-11-22).
const ALLOW_OWNER_NAMES = defineBoolean('MELISSA_ALLOW_OWNER_NAMES', { default: false });

exports.enrichHousehold = onCall(
  {
    region: 'us-central1',
    secrets: [MELISSA_CREDIT_LICENSE],
    enforceAppCheck: ENFORCE_APP_CHECK,
    timeoutSeconds: 30,
    memory: '256MiB',
    maxInstances: 5,
  },
  async (request) => {
    const fetchImpl = emulatorFetch();
    try {
      return await enrichHousehold({
        db: getFirestore(),
        uid: request.auth && request.auth.uid,
        appVerified: appVerified(request),
        data: request.data,
        key: MELISSA_CREDIT_LICENSE.value(),
        config: {
          requireAppCheck: REQUIRE_APP_CHECK.value(),
          perUserDailyLookups: PER_USER_DAILY_LOOKUPS.value(),
          globalDailyCredits: GLOBAL_DAILY_CREDITS.value(),
          cacheDays: CACHE_DAYS.value(),
          allowOwnerNames: ALLOW_OWNER_NAMES.value(),
        },
        check: (a, k, o) => checkAddress(a, k, { ...o, fetchImpl }),
        property: (a, k, o) => lookupProperty(a, k, { ...o, fetchImpl }),
        // No uid, address or key in logs: outcome and Melissa codes only.
        log: (entry) => logger.info(entry),
      });
    } catch (e) {
      if (e instanceof EnrichError) throw new HttpsError(e.code, e.reason);
      logger.error({ event: 'enrich', outcome: 'crash', message: String(e && e.message) });
      throw new HttpsError('internal', 'internal');
    }
  },
);

// Gap-filler: Melissa Reverse GeoCoder addresses where Overture has fewer
// than 50 homes. OFF until production spending is approved:
//   MELISSA_GAP_FILL_ENABLED=true (functions/.env.gps-para-el-cielo)
const GAP_FILL_ENABLED = defineBoolean('MELISSA_GAP_FILL_ENABLED', { default: false });
const GAP_PER_USER_DAILY = defineInt('MELISSA_GAP_PER_USER_DAILY', { default: 3 });
const GAP_DAILY_CREDITS = defineInt('MELISSA_GAP_DAILY_CREDITS', { default: 300 });
const GAP_VERIFY_RESIDENTIAL = defineBoolean('MELISSA_GAP_VERIFY_RESIDENTIAL', { default: false });

exports.discoverNearby = onCall(
  {
    region: 'us-central1',
    secrets: [MELISSA_CREDIT_LICENSE],
    enforceAppCheck: ENFORCE_APP_CHECK,
    timeoutSeconds: 60,
    memory: '256MiB',
    maxInstances: 3,
  },
  async (request) => {
    const fetchImpl = emulatorFetch();
    try {
      return await discoverNearby({
        db: getFirestore(),
        uid: request.auth && request.auth.uid,
        appVerified: appVerified(request),
        data: request.data,
        key: MELISSA_CREDIT_LICENSE.value(),
        config: {
          requireAppCheck: REQUIRE_APP_CHECK.value(),
          enabled: GAP_FILL_ENABLED.value(),
          perUserDaily: GAP_PER_USER_DAILY.value(),
          dailyCredits: GAP_DAILY_CREDITS.value(),
          globalDailyCredits: GLOBAL_DAILY_CREDITS.value(),
          verifyResidential: GAP_VERIFY_RESIDENTIAL.value(),
          cacheDays: CACHE_DAYS.value(),
        },
        reverse: (params, k) => reverseLookup(params, k, { fetchImpl }),
        check: (a, k, o) => checkAddress(a, k, { ...o, fetchImpl }),
        log: (entry) => logger.info(entry),
      });
    } catch (e) {
      if (e instanceof DiscoverError) throw new HttpsError(e.code, e.reason);
      logger.error({ event: 'gap', outcome: 'crash', message: String(e && e.message) });
      throw new HttpsError('internal', 'internal');
    }
  },
);

// Melissa-first neighborhood: nearby residential properties with their
// recorded owner (Reverse GeoCoder + Property). OFF until the pilot is
// approved AND Melissa confirms owner names may be shown:
//   MELISSA_OWNER_DISCOVERY_ENABLED=true and MELISSA_ALLOW_OWNER_NAMES=true
// Neighborhood = at most 10 homes within 150 m (hard ceilings in
// src/owners.js). Cost per new area: up to MELISSA_OWNER_REVERSE_RECORDS x 2
// (Reverse GeoCoder, 150 m) + up to MELISSA_OWNER_MAX_LOOKUPS x 9 (Property)
// credits; unused credits are given back to the counters.
const OWNER_ENABLED = defineBoolean('MELISSA_OWNER_DISCOVERY_ENABLED', { default: false });
const OWNER_PER_USER_DAILY = defineInt('MELISSA_OWNER_PER_USER_DAILY', { default: 5 });
const OWNER_DAILY_CREDITS = defineInt('MELISSA_OWNER_DAILY_CREDITS', { default: 2000 });
const OWNER_MAX_LOOKUPS = defineInt('MELISSA_OWNER_MAX_LOOKUPS', { default: 20 });
// Search radius in meters; the code never goes above 150 whatever is set.
const OWNER_RADIUS_METERS = defineInt('MELISSA_OWNER_RADIUS_METERS', { default: 150 });
const OWNER_REVERSE_RECORDS = defineInt('MELISSA_OWNER_REVERSE_RECORDS', { default: 30 });
const OWNER_SHARED_CACHE = defineBoolean('MELISSA_OWNER_SHARED_CACHE', { default: false });
const OWNER_MONTHLY_CREDITS = defineInt('MELISSA_OWNER_MONTHLY_CREDITS', { default: 20000 });
const OWNER_REQUEST_MAX_CREDITS = defineInt('MELISSA_OWNER_REQUEST_MAX_CREDITS', { default: 240 });
// Same as the scans (365): never re-buy an address a fresh scan still lists.
const OWNER_NEGATIVE_CACHE_DAYS = defineInt('MELISSA_OWNER_NEGATIVE_CACHE_DAYS', { default: 365 });
// Client coordinates farther than this from the saved home are refused
// (the server always searches around users/{uid}.latitude/longitude).
const OWNER_LOCATION_TOLERANCE_M = defineInt('MELISSA_OWNER_LOCATION_TOLERANCE_M', { default: 250 });
// Paid discovery only for verified accounts (email verified, Google, Apple, phone).
const OWNER_REQUIRE_VERIFIED = defineBoolean('MELISSA_OWNER_REQUIRE_VERIFIED', { default: true });
// Pending discovery queue (src/queue.js): budget refusals of verified,
// genuine requests are recorded per area and resumed by
// processDiscoveryQueue. Caps: new jobs per UTC day, open jobs at once.
const QUEUE_ENABLED = defineBoolean('MELISSA_OWNER_QUEUE_ENABLED', { default: true });
const QUEUE_DAILY_NEW = defineInt('MELISSA_OWNER_QUEUE_DAILY_NEW', { default: 50 });
const QUEUE_MAX_OPEN = defineInt('MELISSA_OWNER_QUEUE_MAX_OPEN', { default: 200 });
const QUEUE_JOBS_PER_RUN = defineInt('MELISSA_OWNER_QUEUE_JOBS_PER_RUN', { default: 5 });

// The same owner configuration for the callable and the queue processor.
const ownerConfig = () => ({
  locationToleranceMeters: OWNER_LOCATION_TOLERANCE_M.value(),
  requireVerified: OWNER_REQUIRE_VERIFIED.value(),
  requireAppCheck: REQUIRE_APP_CHECK.value(),
  enabled: OWNER_ENABLED.value(),
  allowOwnerNames: ALLOW_OWNER_NAMES.value(),
  perUserDaily: OWNER_PER_USER_DAILY.value(),
  dailyCredits: OWNER_DAILY_CREDITS.value(),
  globalDailyCredits: GLOBAL_DAILY_CREDITS.value(),
  maxLookups: OWNER_MAX_LOOKUPS.value(),
  maxMeters: OWNER_RADIUS_METERS.value(),
  reverseRecords: OWNER_REVERSE_RECORDS.value(),
  sharedCache: OWNER_SHARED_CACHE.value(),
  monthlyCredits: OWNER_MONTHLY_CREDITS.value(),
  perRequestMaxCredits: OWNER_REQUEST_MAX_CREDITS.value(),
  negativeCacheDays: OWNER_NEGATIVE_CACHE_DAYS.value(),
  cacheDays: CACHE_DAYS.value(),
  queueEnabled: QUEUE_ENABLED.value(),
  queueDailyNew: QUEUE_DAILY_NEW.value(),
  queueMaxOpen: QUEUE_MAX_OPEN.value(),
  queueJobsPerRun: QUEUE_JOBS_PER_RUN.value(),
});

exports.discoverOwners = onCall(
  {
    region: 'us-central1',
    secrets: [MELISSA_CREDIT_LICENSE],
    enforceAppCheck: ENFORCE_APP_CHECK,
    timeoutSeconds: 120,
    memory: '256MiB',
    maxInstances: 5,
  },
  async (request) => {
    const fetchImpl = emulatorFetch();
    // Share of real traffic with a valid App Check token: decides when hard
    // enforcement is safe (Logs Explorer: jsonPayload.event="app_check").
    logger.info({
      event: 'app_check', fn: 'discoverOwners', verified: appVerified(request),
      // ios / android from the verified Firebase app id (no user data).
      platform: appVerified(request) ? (/:ios:/.test(request.app.appId) ? 'ios' : 'android') : null,
    });
    try {
      return await discoverOwners({
        db: getFirestore(),
        uid: request.auth && request.auth.uid,
        verified: isVerifiedToken(request.auth && request.auth.token),
        appVerified: appVerified(request),
        data: request.data,
        key: MELISSA_CREDIT_LICENSE.value(),
        config: ownerConfig(),
        reverse: (params, k) => reverseLookup(params, k, { fetchImpl }),
        property: (a, k, o) => lookupProperty(a, k, { ...o, fetchImpl }),
        // Counts only: no uid, address or name in logs.
        log: (entry) => logger.info(entry),
      });
    } catch (e) {
      if (e instanceof OwnerError) throw new HttpsError(e.code, e.reason);
      logger.error({ event: 'owners', outcome: 'crash', message: String(e && e.message) });
      throw new HttpsError('internal', 'internal');
    }
  },
);

// Signup "Yes, pray here": are there eligible houses within 150 m of the
// spot being chosen? Same cache, limits and App Check as discoverOwners;
// counts only. What it finds is cached for the home screen.
exports.checkNeighborhood = onCall(
  {
    region: 'us-central1',
    secrets: [MELISSA_CREDIT_LICENSE],
    enforceAppCheck: ENFORCE_APP_CHECK,
    timeoutSeconds: 120,
    memory: '256MiB',
    maxInstances: 5,
  },
  async (request) => {
    const fetchImpl = emulatorFetch();
    try {
      const r = await checkNeighborhood({
        db: getFirestore(),
        uid: request.auth && request.auth.uid,
        verified: isVerifiedToken(request.auth && request.auth.token),
        appVerified: appVerified(request),
        data: request.data,
        key: MELISSA_CREDIT_LICENSE.value(),
        config: ownerConfig(),
        reverse: (params, k) => reverseLookup(params, k, { fetchImpl }),
        property: (a, k, o) => lookupProperty(a, k, { ...o, fetchImpl }),
        log: (entry) => logger.info({ ...entry, fn: 'checkNeighborhood' }),
      });
      logger.info({ event: 'spot_check', status: r.status, homes: r.homes, credits: r.credits });
      return r;
    } catch (e) {
      if (e instanceof OwnerError) throw new HttpsError(e.code, e.reason);
      logger.error({ event: 'spot_check', outcome: 'crash', message: String(e && e.message) });
      throw new HttpsError('internal', 'internal');
    }
  },
);

// Pending discovery queue: resumes owner lookups that were refused for
// budget reasons, oldest first, once the budget allows. With paid
// discovery off (MELISSA_OWNER_DISCOVERY_ENABLED=false or
// MELISSA_GLOBAL_DAILY_CREDITS=0) it returns at once without any read.
// Every job goes through discoverOwners: cache, the requester's account
// and App Check flag, home and every credit limit are checked again.
const { onSchedule } = require('firebase-functions/v2/scheduler');
const { getAuth } = require('firebase-admin/auth');
const { processQueue } = require('./queue');
exports.processDiscoveryQueue = onSchedule(
  {
    schedule: 'every 30 minutes',
    region: 'us-central1',
    secrets: [MELISSA_CREDIT_LICENSE],
    timeoutSeconds: 540,
    memory: '256MiB',
    maxInstances: 1,
    retryCount: 0,
  },
  async () => {
    const fetchImpl = emulatorFetch();
    const out = await processQueue({
      db: getFirestore(),
      key: MELISSA_CREDIT_LICENSE.value(),
      config: ownerConfig(),
      getUser: (uid) => getAuth().getUser(uid),
      reverse: (params, k) => reverseLookup(params, k, { fetchImpl }),
      property: (a, k, o) => lookupProperty(a, k, { ...o, fetchImpl }),
      log: (entry) => logger.info(entry),
    });
    // Counts only.
    logger.info({ event: 'queue_run', ...out });
  },
);

// Account deleted (Firebase Auth): remove every per-user document the app
// cannot delete itself (server-written Melissa results, usage counters).
// The app deletes the rest (statuses, prayer history, notifications) first.
const { cleanupUser } = require('./cleanup');
const functionsV1 = require('firebase-functions/v1');
exports.cleanupDeletedUser = functionsV1.region('us-central1').auth.user().onDelete(async (user) => {
  const removed = await cleanupUser(getFirestore(), user.uid);
  logger.info({ event: 'cleanup', outcome: 'done', ...removed });
});

// Contact Support (src/support.js): the app saves a ticket in Firestore;
// these functions email it to the church office and retry failures. The
// SMTP password is a Secret Manager secret (never in the app or the repo):
//   firebase functions:secrets:set SUPPORT_SMTP_PASSWORD --project gps-para-el-cielo
// Host / user / sender / recipient are plain settings (.env.<project>).
const { onDocumentCreated } = require('firebase-functions/v2/firestore');
const { defineString } = require('firebase-functions/params');
const { deliverTicket, retryPending, markPending } = require('./support');
const SUPPORT_SMTP_PASSWORD = defineSecret('SUPPORT_SMTP_PASSWORD');
const SUPPORT_SMTP_HOST = defineString('SUPPORT_SMTP_HOST', { default: 'smtp.titan.email' });
const SUPPORT_SMTP_PORT = defineInt('SUPPORT_SMTP_PORT', { default: 465 });
const SUPPORT_SMTP_USER = defineString('SUPPORT_SMTP_USER', { default: 'office@gaccchurch.org' });
const SUPPORT_EMAIL_FROM = defineString('SUPPORT_EMAIL_FROM', { default: 'GPS Para El Cielo <office@gaccchurch.org>' });
const SUPPORT_EMAIL_TO = defineString('SUPPORT_EMAIL_TO', { default: 'office@gaccchurch.org' });

let supportTransport = null;
function supportSend() {
  const pass = SUPPORT_SMTP_PASSWORD.value();
  // Placeholder until the office mailbox password is set: tickets are kept
  // (emailStatus failed: not_configured) and sent by the retry job later.
  if (!pass || pass.trim() === 'NOT_SET') return null;
  if (!supportTransport) {
    const nodemailer = require('nodemailer');
    const port = SUPPORT_SMTP_PORT.value();
    supportTransport = nodemailer.createTransport({
      host: SUPPORT_SMTP_HOST.value(), port, secure: port === 465,
      auth: { user: SUPPORT_SMTP_USER.value(), pass },
      connectionTimeout: 15000, greetingTimeout: 15000, socketTimeout: 30000,
    });
  }
  return (mail) => supportTransport.sendMail(mail);
}
const supportConfig = () => ({ to: SUPPORT_EMAIL_TO.value(), from: SUPPORT_EMAIL_FROM.value() });
const supportOptions = {
  region: 'us-central1', secrets: [SUPPORT_SMTP_PASSWORD], timeoutSeconds: 60,
  memory: '256MiB', maxInstances: 3, retry: false,
};

const onTicket = (collection) => onDocumentCreated(
  { ...supportOptions, document: `${collection}/{ticketId}` },
  async (event) => {
    const snap = event.data;
    if (!snap) return;
    if (!snap.get('emailStatus')) await markPending(snap.ref); // pre-1.0.2 apps
    await deliverTicket({
      db: getFirestore(), ref: snap.ref, send: supportSend(), config: supportConfig(),
      log: (entry) => logger.info(entry),
    });
  },
);
exports.emailSupportTicket = onTicket('support_tickets');
exports.emailSupportMessage = onTicket('support_messages');

exports.retrySupportEmails = onSchedule(
  { ...supportOptions, schedule: 'every 15 minutes', maxInstances: 1, retryCount: 0, timeoutSeconds: 300 },
  async () => {
    const out = await retryPending({
      db: getFirestore(), send: supportSend(), config: supportConfig(),
      log: (entry) => logger.info(entry),
    });
    logger.info({ event: 'support_retry_run', ...out });
  },
);
