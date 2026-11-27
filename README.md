# AgriOpportunities

AgriOpportunities helps South African learners, students and graduates find
agricultural bursaries, learnerships, internships, graduate programmes and jobs.
This repository contains the Expo app, the company API, the discovery worker and
the authoritative Supabase database migration set.

## Repository layout

```
APP/
  FRONTEND/   Expo Router app (React Native + web)
  BACKEND/    Express company API (service-role Supabase client)
  Database/
    AgriOpportunity_Supabase/   authoritative migrations, tests and demo seeds
    AgriOpportunity_Database/   legacy local database assets
ADDITIONAL_FEATURES.md          every feature/change made during integration
graphify-out/                   code graph output (analysis aid)
```

## How the pieces fit

- **Expo app** → Supabase Auth + anon key + RLS for all student data and
  published opportunities.
- **Company API** → service-role key, company API keys, validation, rate limits,
  then `submit_company_opportunity` in the database. Companies can never publish
  directly; submissions start as `pending`.
- **Discovery worker** → service-role worker that reads configured JSON, RSS or
  HTML sources, imports companies and opportunities as **pending and
  unpublished**, and records every run. Sources are disabled by default and
  cannot be enabled without a licence classification.
- **Database** → source of truth. `opportunities.status` drives
  `pending → approved → published` or `pending → rejected`; legacy columns are
  synchronised by trigger. Admin roles, company-portal ownership, discovery
  governance and RLS are enforced in SQL.

## Quick start

1. **Database** — apply migrations `001`–`016` to the Supabase project (after
   approval), then run the verification SQL:

   ```powershell
   supabase link --project-ref <project-ref>
   supabase db push
   ```

   In the SQL editor run
   `APP/Database/AgriOpportunity_Supabase/supabase/tests/verify_setup.sql`
   and expect `ALL CHECKS PASSED`, then run
   `supabase/tests/extended_features_test.sql`,
   `supabase/tests/discovery_test.sql` and
   `supabase/tests/company_portal_test.sql`.

2. **Frontend**

   ```powershell
   Set-Location APP\FRONTEND
   Copy-Item .env.example .env      # fill in Supabase URL + anon key
   cmd /c "npm install"
   cmd /c "npx expo start"
   ```

3. **Backend**

   ```powershell
   Set-Location APP\BACKEND
   Copy-Item .env.example .env      # fill in Supabase URL + service-role key
   cmd /c "npm install"
   cmd /c "npm start"
   ```

   Then check `http://localhost:3000/health` and `/ready`.

4. **Discovery worker** (optional, after sources are approved and enabled)

   ```powershell
   Set-Location APP\BACKEND
   cmd /c "npm run discovery:once"       # one sweep of due sources
   cmd /c "npm run discovery:worker"     # long-running scheduler
   ```

   Newly discovered records always land as `pending`/unpublished and require
   admin review. See `APP/BACKEND/README.md` for the source adapters and
   licence rules.

Sign in through **Auth → Administrator** with an account that has a row in
`admin_roles`; the dashboard re-verifies the role with Supabase on every open
and fails closed if the role cannot be confirmed.

The complete Windows PowerShell walkthrough, including how to create the first
administrator and a company API key, is provided with the integration report.

## Documentation

- [ADDITIONAL_FEATURES.md](ADDITIONAL_FEATURES.md) — every added feature,
  migration, security control and known limitation.
- [APP/FRONTEND/README.md](APP/FRONTEND/README.md) — frontend setup and data flow.
- [APP/BACKEND/README.md](APP/BACKEND/README.md) — company API, admin discovery
  endpoints and discovery worker.
- [APP/Database/AgriOpportunity_Supabase/README.md](APP/Database/AgriOpportunity_Supabase/README.md)
  — migrations, roles, workflow, discovery governance and tests.

## Status

Migrations `001`–`016` and all four SQL suites pass on local PostgreSQL 18;
frontend type checking and the web export pass; backend syntax checks and the
discovery/licence unit tests pass. Hosted Supabase already answers with the
publishable key, but pushing migrations and exercising real Auth/RLS/discovery
still requires service-role credentials and approved discovery sources. See the
report for the exact completed / tested / pending split.
