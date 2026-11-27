'use strict';

/**
 * Licensing-aware source governance.
 *
 * Licence metadata is stored inside the existing `discovery_sources.config`
 * JSONB under a `license` key, so no schema change is required:
 *
 *   config: {
 *     ...adapter configuration...,
 *     "license": {
 *       "license_class": "open" | "permission_required" | "non_commercial_only"
 *                      | "restricted" | "unknown",
 *       "commercial_approved": false,
 *       "attribution_required": false,
 *       "attribution_text": null,
 *       "allowed_usage": null,
 *       "content_storage": null,
 *       "permission_reference": null,
 *       "last_license_review": "YYYY-MM-DD" | null
 *     }
 *   }
 *
 * Licensing decisions are deliberately kept separate from opportunity
 * verification: this module never inspects discovered or published content.
 */

const LICENSE_CLASSES = [
  'open',
  'permission_required',
  'non_commercial_only',
  'restricted',
  'unknown',
];

/** Classes under which a source may be enabled at all. */
const ENABLEABLE_LICENSE_CLASSES = ['open', 'non_commercial_only'];

const STRING_FIELDS = [
  'attribution_text',
  'allowed_usage',
  'content_storage',
  'permission_reference',
];

const DEFAULT_LICENSE = Object.freeze({
  license_class: 'unknown',
  commercial_approved: false,
  attribution_required: false,
  attribution_text: null,
  allowed_usage: null,
  content_storage: null,
  permission_reference: null,
  last_license_review: null,
});

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function cleanString(value, maxLength) {
  if (value === undefined || value === null) return null;
  if (typeof value !== 'string') return undefined;
  const trimmed = value.trim();
  if (!trimmed) return null;
  return trimmed.length > maxLength ? undefined : trimmed;
}

function isIsoDate(value) {
  if (typeof value !== 'string') return false;
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const parsed = new Date(`${value}T00:00:00Z`);
  if (Number.isNaN(parsed.getTime())) return false;
  return parsed.toISOString().slice(0, 10) === value;
}

/**
 * Validate and normalise a licence payload. Returns `{ license, errors }`;
 * `license` is null when validation failed. Unknown keys are ignored so that
 * older configs and forward-compatible fields do not break the API.
 */
function normalizeLicense(raw) {
  if (raw === undefined || raw === null) {
    return { license: { ...DEFAULT_LICENSE }, errors: [] };
  }
  if (!isPlainObject(raw)) {
    return { license: null, errors: ['license must be a JSON object.'] };
  }

  const errors = [];
  const license = { ...DEFAULT_LICENSE };

  if (raw.license_class === undefined || raw.license_class === null || raw.license_class === '') {
    license.license_class = 'unknown';
  } else if (!LICENSE_CLASSES.includes(raw.license_class)) {
    errors.push(
      `license.license_class must be one of: ${LICENSE_CLASSES.join(', ')}.`,
    );
  } else {
    license.license_class = raw.license_class;
  }

  for (const [key, boolDefault] of [
    ['commercial_approved', false],
    ['attribution_required', false],
  ]) {
    const value = raw[key];
    if (value === undefined || value === null) license[key] = boolDefault;
    else if (typeof value !== 'boolean') errors.push(`license.${key} must be a boolean.`);
    else license[key] = value;
  }

  for (const field of STRING_FIELDS) {
    const value = cleanString(raw[field], 1000);
    if (value === undefined) errors.push(`license.${field} must be a string of at most 1000 characters.`);
    else license[field] = value;
  }

  const review = raw.last_license_review;
  if (review === undefined || review === null || review === '') license.last_license_review = null;
  else if (!isIsoDate(review)) errors.push('license.last_license_review must be a YYYY-MM-DD date.');
  else license.last_license_review = review;

  if (errors.length > 0) return { license: null, errors };
  return { license, errors: [] };
}

/** Read the normalised licence from a discovery source row. */
function licenseFromSource(source) {
  return normalizeLicense(source?.config?.license).license;
}

/** Return `config` with `license` stored under the governance key. */
function configWithLicense(config, license) {
  return { ...(isPlainObject(config) ? config : {}), license };
}

/**
 * Reasons why a source may not be *enabled* with this licence. An empty array
 * means enabling is allowed.
 */
function licenseBlockers(license) {
  const blockers = [];
  if (!license) return ['The source has no licence classification yet (unknown).'];
  if (license.license_class === 'restricted') {
    blockers.push('This source is classified as restricted; collection is not allowed.');
  }
  if (license.license_class === 'unknown') {
    blockers.push('This source has not been licence-classified yet (unknown).');
  }
  if (
    license.license_class === 'permission_required' &&
    !license.permission_reference
  ) {
    blockers.push(
      'Permission-required sources need a documented permission reference before enabling.',
    );
  }
  return blockers;
}

/**
 * Reasons why the source may not be marked *commercially approved* under its
 * current licence. An empty array means the flag is acceptable.
 */
function commercialApprovalBlockers(license) {
  const blockers = [];
  if (!license) return ['The source has no licence classification yet (unknown).'];
  if (!license.commercial_approved) return blockers;
  if (license.license_class === 'non_commercial_only') {
    if (!license.last_license_review || !license.permission_reference) {
      blockers.push(
        'Marking a non-commercial-only source as commercially approved requires a documented ' +
          'licence review (permission_reference and last_license_review).',
      );
    }
  }
  if (license.license_class === 'unknown' || license.license_class === 'restricted') {
    blockers.push(
      `Commercial use cannot be approved while the licence is ${license.license_class}.`,
    );
  }
  return blockers;
}

module.exports = {
  DEFAULT_LICENSE,
  ENABLEABLE_LICENSE_CLASSES,
  LICENSE_CLASSES,
  commercialApprovalBlockers,
  configWithLicense,
  licenseBlockers,
  licenseFromSource,
  normalizeLicense,
};
