# AgriOpportunity — Supabase database

This folder contains the additive migration set for the authoritative
`AgriOpportunity_Supabase` project plus SQL verification tests and optional demo
seeds.

> **Status:** migrations `001`–`016` and all four SQL test suites were executed
> successfully on a throwaway local PostgreSQL 18 cluster. They have **not** been
> pushed to the hosted Supabase project because no service-role credentials were
> supplied. Treat the hosted push as pending approval. The hosted project does
> answer REST requests with the publishable key (published categories and
> opportunities are readable; private tables correctly return `401`).

Nothing is dropped or rewritten. Every migration uses `IF NOT EXISTS` /
`ADD COLUMN IF NOT EXISTS` or creates new objects, so existing users, profiles,
opportunities, organisations, relationships and IDs are preserved. Back up the
hosted database before `db push`.

## Folder layout

```
supabase/
  config.toml                         local Supabase CLI configuration
  migrations/
    001_user_management.sql           profiles extensions, user_interests
    002_company_management.sql        organizations, organization_members
    003_opportunity_management.sql    categories (seeded), opportunities, opportunity_views
    004_student_management.sql        applications, bookmarks, notifications
    005_admin_roles.sql               admin_roles, admin_logs, system_settings, helpers
    006_company_api.sql               company_api_keys, api_submissions, api_logs,
                                      api_rate_limits, sync configs
    007_realtime.sql                  realtime publication + REPLICA IDENTITY FULL
    008_rls_policies.sql              RLS for every existing table
    009_database_functions.sql        review/API-key/submission/stats functions
    010_database_triggers.sql         status sync, audits, notification guards
    011_platform_extensions.sql       profile fields, saved searches, reports,
                                      application history, reminders, org/search fields
    012_extended_functions.sql        matching, search, reminder, admin RPCs
    013_extended_rls_triggers.sql     RLS for new tables, search/history triggers
    014_discovery.sql                 discovery sources/runs/companies/opportunities,
                                      admin RPCs and audit logging
    015_company_portal.sql            company profile fields, submission source,
                                      company-owned listing and applicant RPCs
    016_license_governance.sql        licence-aware discovery source rules mirroring
                                      BACKEND/src/discovery/license.js
  tests/
    verify_setup.sql                  schema, policy and workflow smoke test
    extended_features_test.sql        end-to-end feature/RLS/workflow test
    discovery_test.sql                discovery lifecycle + licence governance test
    company_portal_test.sql           company listing/applicant ownership test
  seed/
    demo_data.sql                     FAKE companies + opportunities (dev only)
    remove_demo_data.sql              removes those rows
    demo_admins.sql                   3 FAKE admin logins, one per role (dev only)
    remove_demo_admins.sql            removes them
    demo_users.sql                    10 FAKE students + activity (dev only)
    remove_demo_users.sql             removes them
    DEMO_LOGINS.md                    demo credentials
```

All seed files are strictly development fixtures. The integrated app never
loads them at runtime.

## Apply the migrations

### Hosted Supabase (after approval)

```bash
supabase link --project-ref <project-ref>
supabase migration list          # see what is already applied
supabase db push                 # applies 001-016 in order
```

Then run the verification SQL in the Supabase SQL editor:

```
supabase/tests/verify_setup.sql        -- expect: ALL CHECKS PASSED
supabase/tests/extended_features_test.sql
supabase/tests/discovery_test.sql      -- expect: ALL DISCOVERY CHECKS PASSED
supabase/tests/company_portal_test.sql
```

### Local PostgreSQL

The migrations only need a minimal `auth` schema stub because they reference
`auth.users`. On a real Supabase database that schema already exists.

## Data model additions

- **Students:** `profiles` gains optional personal fields, JSON `preferences` and
  `notification_preferences`, completion tracking and `last_active_at`.
- **Discovery:** `saved_searches`, `deadline_reminders`, `opportunity_reports`.
- **Applications:** `application_status_history` is append-only and written by
  trigger whenever an application status changes.
- **Organisations:** verification fields (`is_verified`, `verified_at`,
  `verified_by`) and presentation fields (`logo_url`, `cover_url`, `tags`, …).
- **Opportunities:** `is_featured`, moderation timestamps, `quality_score` and a
  stored `search_vector` with a GIN index.
- **Discovery (014–016):** `discovery_sources`, `discovery_runs`,
  `discovered_companies`, `discovered_opportunities` plus admin RPCs
  (`upsert_discovery_source`, `set_discovery_source_enabled`,
  `promote_*`/`reject_*`/`update_*`/`merge_discovered_company`,
  `discovery_admin_stats`). Admin-readable only; authenticated users have no
  direct write policy. Licence metadata lives in
  `discovery_sources.config->'license'`.
- **Company portal (015):** optional `registered_business_name` and
  `contact_person` fields, the `company_portal` submission source, and
  `SECURITY DEFINER` RPCs so owners/managers can manage only their own
  organisation’s listings and applicants. Applicants in the private `interested`
  state are not exposed as applications.

## Opportunity workflow

```
pending ──approve──> approved ──publish──> published
   └────reject─────> rejected
```

`opportunities.status` is the single source of truth. The legacy columns
`published` and `verification_status` are kept for compatibility and synchronised
by trigger in both directions. Published rows are stored as
`verification_status = 'verified'`.

Administrators use:

```sql
select public.review_opportunity(
  '<opportunity-uuid>',
  'approve' | 'reject' | 'publish' | 'unpublish',
  'optional reason'
);
```

Company API submissions always start as `pending`.

## Roles

| Role | Capabilities |
|---|---|
| `super_admin` | everything: users, admins, companies, API keys, categories, settings, logs, review/publish |
| `opportunity_admin` | view submissions, approve/reject/publish, edit opportunities |
| `content_admin` | categories, organisation information, edit **published** opportunities (cannot change status) |

Enforced by RLS and guard triggers in the database, not only in the UI.

Create the first administrators in the SQL editor:

```sql
select public.bootstrap_admin('super@yourdomain.co.za',   'super_admin');
select public.bootstrap_admin('opps@yourdomain.co.za',    'opportunity_admin');
select public.bootstrap_admin('content@yourdomain.co.za', 'content_admin');
```

Only a Super Admin can subsequently change roles (`assign_admin_role`), and the
last active Super Admin cannot be removed.

## Company API contract

The Express service in `APP/BACKEND` uses the service-role key and calls the
database functions below for every request:

1. `verify_company_api_key(key)` → `{ key_id, organization_id, scopes }` or `null`
2. `check_api_rate_limit(key_id)` → allowance + reset time
3. validate the payload, then
   `submit_company_opportunity(org_id, key_id, event, payload, source, opportunity_id)`
4. best-effort insert into `api_logs`

| Endpoint | Event | Notes |
|---|---|---|
| `POST /api/company/opportunities` | `created` | repeated `external_reference` is treated as an update / `unchanged` |
| `GET /api/company/opportunities` | — | scoped to the key's organisation; supports `status`, `limit`, `offset` |
| `PUT /api/company/opportunities/:id` | `updated` | ownership enforced in SQL; material changes return to review |
| `DELETE /api/company/opportunities/:id` | `withdrawn` | soft delete with reason and audit history |
| webhook | `created` / `updated` / `withdrawn` | same key, `p_source = 'webhook'` |
| scheduled pull | `created` / `updated` | `due_sync_organizations()` + `mark_sync_result()` |

Payload fields: `external_reference`, `title`, `description`, `category`,
`opportunity_type`, `location`, `province`, `is_remote`, `requirements`,
`eligibility_criteria`, `application_url`, `closing_date` (`YYYY-MM-DD`),
`tags`.

Returned `action`: `created`, `updated`, `returned_to_review`, `unchanged`,
`withdrawn`. Changes to title, description, application URL, requirements,
eligibility or category on an approved/published record send it back to
`pending`; closing date, location and tags update in place.

Duplicate rule: unique per **(`organization_id`, `external_reference`)** across
all channels, so the same opportunity arriving by API, webhook and sync stays one
record. `submission_source` records the channel that last touched it.

API keys are shown once by `generate_company_api_key` (Super Admin), stored only
as a SHA-256 hash, and formatted `agri_<8hex>_<48hex>`. Revoke with
`revoke_company_api_key`. Scheduled-sync credentials belong in Supabase Vault
(`vault_secret_id`), never in a table column.

## Discovery subsystem (014–016)

| Table | Purpose |
|---|---|
| `discovery_sources` | JSON/RSS/HTML source configuration, schedule, enabled flag and licence metadata in `config->'license'` |
| `discovery_runs` | one row per sweep: status, counts, duration, error, actor |
| `discovered_companies` | pending import candidates matched against `organizations` by name/website |
| `discovered_opportunities` | pending import candidates with raw payload and normalised fields |

Rules enforced in SQL and mirrored by `BACKEND/src/discovery/license.js`:

- New sources are created **disabled**. Changing source configuration or licence
  requires `super_admin`.
- `license_class` must be one of `open`, `permission_required`,
  `non_commercial_only`, `restricted` or `unknown`.
- `restricted` and unclassified (`unknown`) sources can never be enabled.
- `permission_required` needs `config.license.permission_reference`;
  `non_commercial_only` cannot be commercially approved without a documented
  permission reference.
- Promotion/rejection/edits are audited RPCs. Promotion is the only path from a
  discovered row into `organizations`/`opportunities`; the frontend never
  auto-verifies or auto-publishes.
- Discovered content stays `pending`, `published = false` and
  `verification_status = 'pending'` until an authorised admin promotes and then
  reviews it through the normal workflow.

The service-role discovery worker writes these tables directly because
`auth.uid()` is `null` for service-role requests; admin content actions use the
authenticated user's session and the audited RPCs.

## Company self-service portal (015)

- Company members can list, create, edit and withdraw only their own
  organisation's opportunities through `SECURITY DEFINER` RPCs.
- Company-owned submissions use `submission_source = 'company_portal'` and still
  start as `pending`.
- Applicant review is restricted to the company's own opportunities. Contact
  details are returned only to approved owners/managers, and only through the
  narrow RPC field list — there is no broad profile SELECT policy for companies.
- `company_portal_test.sql` covers ownership, cross-company denial, applicant
  visibility and withdrawal.

## Realtime

Tables in the `supabase_realtime` publication: `opportunities`,
`notifications`, `applications`, `organizations`, `categories` and
`opportunity_reports`. `REPLICA IDENTITY FULL` is set for the tables that need
full row payloads.

The app also refetches on foreground and pull-to-refresh, because Realtime only
delivers a row when the subscriber is allowed to see the new version. An
unpublish may therefore not reach anonymous clients through Realtime alone.

Bookmarks are deliberately excluded from the publication; they are cheap to
refetch and would multiply events.

## Row-level security

- Students can only read/write their own bookmarks, applications, saved
  searches, reminders, notifications and application history.
- Published opportunities are readable by everyone; non-published rows only by
  the owning organisation and appropriate administrators.
- Admin RPCs check `admin_roles` and raise `42501` for unauthorised callers.
- Company API keys cannot be selected by browser clients; only privileged
  functions expose key metadata.

## Testing

`tests/verify_setup.sql` checks tables, columns, policies, role helpers, status
synchronisation and the review workflow inside a rolled-back transaction.

`tests/extended_features_test.sql` exercises, end to end:

- profile creation and completion;
- transparent matching scores;
- full-text search;
- saved searches and reminders;
- opportunity reports and moderation;
- application history;
- admin analytics/quality reports/user listing;
- company API key generation and submission;
- RLS denials for cross-user access.

`tests/discovery_test.sql` exercises the discovery lifecycle: source creation,
licence defaults, enabling only allowed sources, importing pending/unpublished
companies and opportunities, promotion/rejection, audit rows and student
denials. `tests/company_portal_test.sql` covers company owns/does-not-own
listing and applicant access.

All four suites completed successfully on local PostgreSQL 18. They must be
re-run against the hosted project after `db push`.

## Environment

The database itself needs no custom environment variables. The clients use:

**Frontend (`APP/FRONTEND/.env`)**

```env
EXPO_PUBLIC_SUPABASE_URL=https://<project-ref>.supabase.co
EXPO_PUBLIC_SUPABASE_ANON_KEY=<anon-key>
EXPO_PUBLIC_API_URL=http://<your-lan-ip>:3000
```

**Backend (`APP/BACKEND/.env`)**

```env
PORT=3000
SUPABASE_URL=https://<project-ref>.supabase.co
SUPABASE_SERVICE_ROLE_KEY=<service-role-key>
CORS_ORIGINS=*
DISCOVERY_SCHEDULER_ENABLED=false
DISCOVERY_SCHEDULER_INTERVAL_SECONDS=900
```

Never place the service-role key in the Expo app or commit any `.env` file.
