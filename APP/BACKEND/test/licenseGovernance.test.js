'use strict';

const assert = require('node:assert/strict');
const { test } = require('node:test');

const {
  DEFAULT_LICENSE,
  LICENSE_CLASSES,
  commercialApprovalBlockers,
  configWithLicense,
  licenseBlockers,
  licenseFromSource,
  normalizeLicense,
} = require('../src/discovery/license');

/* -------------------------------------------------------------------------- */
/* Normalisation and defaults                                                 */
/* -------------------------------------------------------------------------- */

test('missing or empty licence metadata defaults to unknown and not commercially approved', () => {
  for (const raw of [undefined, null, {}]) {
    const { license, errors } = normalizeLicense(raw);
    assert.deepEqual(errors, []);
    assert.equal(license.license_class, 'unknown');
    assert.equal(license.commercial_approved, false);
    assert.equal(license.attribution_required, false);
    assert.equal(license.permission_reference, null);
    assert.equal(license.last_license_review, null);
  }
  assert.equal(DEFAULT_LICENSE.commercial_approved, false);
});

test('sources without governance metadata read as unknown', () => {
  assert.equal(licenseFromSource({ config: {} }).license_class, 'unknown');
  assert.equal(licenseFromSource({}).license_class, 'unknown');
  assert.equal(licenseFromSource(null).license_class, 'unknown');
});

test('a valid open licence round-trips through config storage', () => {
  const { license, errors } = normalizeLicense({
    license_class: 'open',
    commercial_approved: true,
    attribution_required: true,
    attribution_text: 'Republished from SETA X with attribution',
    allowed_usage: 'Listing only',
    content_storage: 'link_only',
    permission_reference: 'Email ref 2026-01',
    last_license_review: '2026-11-16',
  });
  assert.deepEqual(errors, []);

  const config = configWithLicense({ type: 'opportunity', itemPath: 'items' }, license);
  assert.equal(config.type, 'opportunity');
  assert.deepEqual(licenseFromSource({ config }), license);
  assert.ok(LICENSE_CLASSES.includes(license.license_class));
});

/* -------------------------------------------------------------------------- */
/* Invalid configurations                                                     */
/* -------------------------------------------------------------------------- */

test('unsupported licence classifications are rejected', () => {
  const { license, errors } = normalizeLicense({ license_class: 'proprietary' });
  assert.equal(license, null);
  assert.equal(errors.length, 1);
  assert.match(errors[0], /license_class must be one of/);
});

test('non-boolean governance flags are rejected', () => {
  const { license, errors } = normalizeLicense({
    license_class: 'open',
    commercial_approved: 'yes',
  });
  assert.equal(license, null);
  assert.match(errors.join(' '), /commercial_approved must be a boolean/);
});

test('over-long and non-string licence fields are rejected', () => {
  const long = 'x'.repeat(1001);
  const { license, errors } = normalizeLicense({
    license_class: 'open',
    permission_reference: long,
  });
  assert.equal(license, null);
  assert.match(errors.join(' '), /permission_reference must be a string/);

  const badType = normalizeLicense({ attribution_text: 42 });
  assert.equal(badType.license, null);
  assert.match(badType.errors.join(' '), /attribution_text must be a string/);
});

test('invalid review dates are rejected', () => {
  for (const date of ['16/11/2026', '2026-13-01', 'not-a-date', '2026-11-16T00:00:00Z']) {
    const { license, errors } = normalizeLicense({ last_license_review: date });
    assert.equal(license, null, date);
    assert.match(errors.join(' '), /last_license_review must be a YYYY-MM-DD date/);
  }
});

/* -------------------------------------------------------------------------- */
/* Enabling prohibited sources                                                */
/* -------------------------------------------------------------------------- */

test('restricted and unknown sources can never be enabled', () => {
  assert.ok(licenseBlockers(licenseFromSource({ config: {} })).length > 0);
  assert.ok(
    licenseBlockers(normalizeLicense({ license_class: 'restricted' }).license).some((blocker) =>
      /restricted/i.test(blocker),
    ),
  );
  assert.ok(
    licenseBlockers(normalizeLicense({ license_class: 'unknown' }).license).some((blocker) =>
      /unknown|classified/i.test(blocker),
    ),
  );
});

test('permission_required sources need a documented permission reference', () => {
  const without = normalizeLicense({ license_class: 'permission_required' }).license;
  assert.ok(licenseBlockers(without).some((blocker) => /permission/i.test(blocker)));

  const withReference = normalizeLicense({
    license_class: 'permission_required',
    permission_reference: 'Email from data owner, 2 Nov 2026',
    last_license_review: '2026-11-16',
  }).license;
  assert.deepEqual(licenseBlockers(withReference), []);
});

test('open and documented non-commercial sources may be enabled', () => {
  assert.deepEqual(licenseBlockers(normalizeLicense({ license_class: 'open' }).license), []);
  assert.deepEqual(
    licenseBlockers(normalizeLicense({ license_class: 'non_commercial_only' }).license),
    [],
  );
});

/* -------------------------------------------------------------------------- */
/* Commercial approval rules                                                  */
/* -------------------------------------------------------------------------- */

test('non-commercial-only sources need a documented review before commercial approval', () => {
  const undocumented = normalizeLicense({
    license_class: 'non_commercial_only',
    commercial_approved: true,
  }).license;
  assert.ok(commercialApprovalBlockers(undocumented).some((blocker) => /documented/i.test(blocker)));

  const documented = normalizeLicense({
    license_class: 'non_commercial_only',
    commercial_approved: true,
    permission_reference: 'Signed licence agreement ref 14/2026',
    last_license_review: '2026-11-16',
  }).license;
  assert.deepEqual(commercialApprovalBlockers(documented), []);
});

test('commercial approval is impossible for unknown and restricted licences', () => {
  for (const license_class of ['unknown', 'restricted']) {
    const license = normalizeLicense({ license_class, commercial_approved: true }).license;
    assert.ok(
      commercialApprovalBlockers(license).some((blocker) =>
        new RegExp(license_class, 'i').test(blocker),
      ),
    );
  }
  // Without the flag there is nothing to block.
  assert.deepEqual(
    commercialApprovalBlockers(normalizeLicense({ license_class: 'restricted' }).license),
    [],
  );
});
