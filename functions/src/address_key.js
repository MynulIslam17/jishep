'use strict';
// One key per physical US address, whatever spelling or geocoder produced
// the text: "2130 Fulton Street, North of Panhandle, San Francisco, CA
// 94117, United States" and "2130 FULTON ST, San Francisco, CA 94117-1080"
// are both "2130|FULTON ST||94117".
//
// Used to give the same address the same point (address_points), so
// different coordinates from the address search never buy a second
// neighborhood search. Different house numbers, streets, units or ZIP codes
// always give different keys; text without a house number, a street and a
// ZIP (or city + state) gives no key at all (never merged).

const crypto = require('crypto');

const WORDS = {
  STREET: 'ST', STR: 'ST', AVENUE: 'AVE', AV: 'AVE', BOULEVARD: 'BLVD', ROAD: 'RD', DRIVE: 'DR',
  LANE: 'LN', COURT: 'CT', PLACE: 'PL', TERRACE: 'TER', PARKWAY: 'PKWY', HIGHWAY: 'HWY',
  CIRCLE: 'CIR', SQUARE: 'SQ', TRAIL: 'TRL', ALLEY: 'ALY', EXPRESSWAY: 'EXPY', FREEWAY: 'FWY',
  NORTH: 'N', SOUTH: 'S', EAST: 'E', WEST: 'W',
  NORTHEAST: 'NE', NORTHWEST: 'NW', SOUTHEAST: 'SE', SOUTHWEST: 'SW',
  FIRST: '1ST', SECOND: '2ND', THIRD: '3RD', FOURTH: '4TH', FIFTH: '5TH', SIXTH: '6TH',
  SEVENTH: '7TH', EIGHTH: '8TH', NINTH: '9TH', TENTH: '10TH',
};
const UNIT = /^(APT|APARTMENT|UNIT|STE|SUITE|#|NO)\.?\s*#?\s*([A-Z0-9-]+)$/;
const STATES = new Set(('AL AK AZ AR CA CO CT DE DC FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE ' +
  'NV NH NJ NM NY NC ND OH OK OR PA PR RI SC SD TN TX UT VT VA WA WV WI WY').split(' '));
const STATE_NAMES = {
  CALIFORNIA: 'CA', 'NEW JERSEY': 'NJ', 'NEW YORK': 'NY', TEXAS: 'TX', MASSACHUSETTS: 'MA', FLORIDA: 'FL',
  'DISTRICT OF COLUMBIA': 'DC', ILLINOIS: 'IL', 'PUERTO RICO': 'PR',
};

const clean = (s) => String(s || '').toUpperCase().replace(/[.']/g, '').replace(/\s+/g, ' ').trim();
const words = (s) => clean(s).split(' ').map((w) => WORDS[w] || w).join(' ');

/** The address key, or null when the text is not a full US street address. */
function addressKey(text) {
  if (typeof text !== 'string' || text.length > 300) return null;
  const parts = text.split(',').map(clean).filter(Boolean)
    .filter((p) => !/^(UNITED STATES|USA|US)$/.test(p));
  if (!parts.length) return null;
  // "2130 FULTON ST" (a unit may follow on the same line or the next part)
  let first = parts[0];
  let unit = '';
  const inline = first.match(/^(.*?)\s+(APT|APARTMENT|UNIT|STE|SUITE|#)\.?\s*#?\s*([A-Z0-9-]+)$/);
  if (inline) { first = inline[1]; unit = inline[3]; }
  const m = first.match(/^(\d+[A-Z]?(?:-\d+)?)\s+(.+)$/);
  if (!m) return null;
  const number = m[1];
  const street = words(m[2]);
  if (!street) return null;
  let zip = '';
  let state = '';
  let city = '';
  for (let i = 1; i < parts.length; i++) {
    const p = parts[i];
    const u = p.match(UNIT);
    if (u && !unit && i === 1) { unit = u[2]; continue; }
    const z = p.match(/\b(\d{5})(?:-\d{4})?$/);
    if (z) zip = z[1];
    const st = p.replace(/\b\d{5}(?:-\d{4})?$/, '').trim();
    const code = STATES.has(st) ? st : STATE_NAMES[st];
    if (code) { state = code; if (!city && i > 1) city = parts[i - 1]; }
  }
  if (zip) return `${number}|${street}|${unit}|${zip}`;
  if (state && city) return `${number}|${street}|${unit}|${city}|${state}`;
  return null;
}

/** Firestore-safe document id for a key. */
const addressId = (key) => crypto.createHash('sha256').update(key).digest('hex').slice(0, 40);

module.exports = { addressKey, addressId };
