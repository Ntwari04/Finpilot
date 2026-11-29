# FinPilot mobile

Flutter app (Android-first, iOS-compatible architecture). This is the Phase 1 shell: sign-up, sign-in, password reset, onboarding, a placeholder home, and settings with sign-out and account deletion. Accounts, transactions and budgets come in later phases.

## Run against a local Supabase

1. From the repo root start the local backend and note the **API URL** and **anon key**:

   ```powershell
   supabase start
   supabase status
   ```

2. Run the app. On the Android emulator the host machine is `10.0.2.2`:

   ```powershell
   cd mobile
   flutter run --dart-define=SUPABASE_URL=http://10.0.2.2:54321 --dart-define=SUPABASE_ANON_KEY=<anon key from supabase status>
   ```

Only the anon / publishable key belongs in the app. The app refuses to start with a `service_role` or `sb_secret_` key, and CI fails if such a reference appears in the app source.

Local email confirmation is off (`supabase/config.toml`), so sign-up signs you straight in. With confirmations on, the app shows a neutral "check your email" message that does not reveal whether an address is registered.

## Checks

```powershell
dart format --output=none --set-exit-if-changed lib test
flutter analyze --fatal-infos
flutter test
```

## Layout (per the TDS)

```
lib/
  app/        router, redirect rules (pure + tested), theme, app widget
  core/       config (dart-define, key safety), secure session storage
  shared/     Money (integer RWF), form validators
  features/
    auth/        domain (AuthRepository) / data (Supabase) / presentation
    profile/     domain / data / presentation (profile + deletion lifecycle)
    onboarding/  splash + three explanation pages
    dashboard/   placeholder home
    settings/    sign out, delete account, pending-deletion banner
test/         unit, widget and whole-app flow tests against in-memory fakes
```

Screens depend on repository interfaces, never on Supabase directly; `main()` wires the real implementations and tests wire fakes.

## Decisions worth knowing

- **Session tokens** are stored in the platform keystore (`flutter_secure_storage`), not SharedPreferences.
- **Android**: `minSdk 24`, `allowBackup=false`, `INTERNET` permission, cleartext HTTP only in the debug manifest (for the local emulator). No SMS permission is requested; SMS detection is a later, opt-in, policy-gated feature.
- **Account deletion** calls the database lifecycle in migration 008: read-only for 30 days, cancellable, then permanently deleted.
- **Not yet done**: localisation (strings are inline English), password-reset deep link handling, offline queue, and everything in Phase 2 onward.
