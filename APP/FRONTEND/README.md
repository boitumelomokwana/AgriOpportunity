# AgriOpportunities — Expo frontend

Expo Router app (React Native + web) for discovering agricultural bursaries,
learnerships, internships, graduate programmes and jobs. All runtime data comes
from the authoritative `AgriOpportunity_Supabase` project through Supabase Auth,
the anon key and row-level security.

## Requirements

- Node.js 20+
- Expo Go on a device, or an Android/iOS simulator, or a browser
- A Supabase project with migrations `001`–`016` applied

## Setup

1. Copy the environment template and fill in the project values:

   ```powershell
   Copy-Item .env.example .env
   ```

   ```env
   EXPO_PUBLIC_SUPABASE_URL=https://<project-ref>.supabase.co
   EXPO_PUBLIC_SUPABASE_ANON_KEY=<anon-key>
   EXPO_PUBLIC_API_URL=http://<your-lan-ip>:3000
   ```

   `EXPO_PUBLIC_API_URL` is the backend origin without `/api`; values that still
   end in `/api` are accepted for backwards compatibility. Only the **anon** key
   belongs here. Never put the service-role key in an Expo app. If the Supabase
   variables are missing the app shows a configuration error; it does not fall
   back to mock data.

2. Install dependencies (PowerShell execution policy blocks bare `npm`, so wrap
   it):

   ```powershell
   cmd /c "npm install"
   ```

3. Start:

   ```powershell
   cmd /c "npx expo start"
   ```

   Then press `a` for Android, `i` for iOS, `w` for web, or scan the QR code
   with Expo Go. For a physical device, `EXPO_PUBLIC_API_URL` must use the
   computer's LAN IP, not `localhost`.

## Structure

```
src/
  app/                 expo-router routes
    (tabs)/            home, explore, saved, alerts, profile
    auth.tsx           login / register / password reset
    search.tsx         search + saved searches
    filters.tsx        filter modal
    opportunity/[id].tsx
    applications.tsx   application tracker
    deadlines.tsx      closing-date reminders
    organization.tsx   company registration and listings
    admin.tsx          role-aware admin dashboard
  components/          design system + admin/company panels
  constants/           theme, categories
  lib/                 Supabase client, mappers, error messages
  services/            all database, admin and discovery access
  state/               AuthProvider + AppProvider
  types/               shared UI types
  utils/               date/number/text helpers
```

The legacy `src/data/` fixtures are retained for type reference only and are not
imported by runtime code.

## Data flow

- `AuthProvider` owns the Supabase session and profile, listens for auth changes,
  loads the user's admin role, and persists profile edits with a 700 ms debounce.
- `AppProvider` is the only opportunity store. It loads published opportunities,
  refetches on realtime events (debounced), refreshes on app foreground, and
  exposes optimistic bookmark/application/reminder/saved-search actions with
  rollback and error toasts.
- Services map database rows into the existing UI types (`lib/mappers.ts`), so
  the visual layer stayed unchanged.
- Realtime is an enhancement. If the WebSocket is blocked, the app still works
  through pull-to-refresh and foreground refresh.

## Matching

Scores are deterministic and match the database function
`public.match_opportunity_score`:

| Signal | Points |
|---|---|
| Interest / category | 35 |
| Field-of-study keyword | 25 |
| Province or National | 20 |
| Qualification / education | 10 |
| Still open | 10 |

The opportunity detail screen shows the reasons behind the score.

## Auth notes

- Sign-up creates the auth user; a database trigger creates the profile row.
- The sign-in screen has three audiences: **Student / User**, **Company** and
  **Administrator**. Administrator login uses the same Supabase Auth users; the
  role comes from `admin_roles`. The admin screen re-checks the role on open and
  signs the user out on denial or verification failure.
- Company login resolves the user's membership in `organization_members` and
  refuses accounts with no linked company.
- Email confirmation may be required depending on the Supabase project’s Auth
  settings.
- Password reset sends the Supabase reset email. Deep-link handling for the
  mobile reset flow is not implemented yet; use the web/Supabase flow until it
  is.
- Admin access is read from `admin_roles`; UI actions are also hidden for roles
  that cannot use them, but the database enforces every action.

## Admin dashboard

The dashboard reads real Supabase data and only exposes controls the signed-in
role may use:

- **Overview** — platform, quality and discovery statistics.
- **Review / Reports** — opportunity review, publish/unpublish and report
  moderation (`opportunity_admin`/`super_admin`).
- **Companies** — organisation details and verification.
- **Users / Audit log** — user search, suspension, role assignment and the
  `admin_logs` trail (`super_admin` only).
- **Discovery** — sources, runs, discovered companies and opportunities.
  Licence review and source configuration are Super Admin only; content edits
  use `can_manage_content`; promotion/rejection uses
  `can_review_opportunities`.

Discovery content actions call audited `SECURITY DEFINER` RPCs from the signed-in
session. Manual runs and source/licence updates call the JWT-protected backend
at `EXPO_PUBLIC_API_URL`; the Expo app never holds the service-role key.

## Validation

```powershell
node node_modules/typescript/bin/tsc --noEmit
cmd /c "npx expo export --platform web"
```

The project has no unit-test runner configured. Database behaviour is covered by
the SQL suites in `APP/Database/AgriOpportunity_Supabase/supabase/tests/`.

The Supabase client uses a non-persistent in-memory auth store during Node/web
server rendering and AsyncStorage/localStorage in the browser, so `expo export`
does not crash on `window is not defined`.

## Known limitations

- No push notifications; notifications and deadline reminders are in-app.
- `npx expo install` fails under the current npm policy (`EALLOWSCRIPTS`); use
  plain `npm install`.
- The reset-password deep link is pending.
- Typed routes are generated by Expo. After adding a route, restart the dev
  server or run the Expo type generation so `.expo/types/router.d.ts` updates.
