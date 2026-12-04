# FinPilot security model

Status at 2026-12-03: designed and tested locally. **No external security review has been done yet**, and nothing here has been tested against the hosted Supabase project. This document says what is enforced, where, how it is tested, and what is still open.

## Principles
1. **The database is the security boundary.** The app can be modified or replaced by anyone; the database must still refuse. Every rule below lives in Postgres (row level security, privileges, functions), not in Flutter.
2. **Clients read their own rows and call functions.** Signed-in users have `SELECT` on their own rows. They cannot insert, update or delete ledger, balance, budget, goal, debt, notification or audit rows directly. Every change goes through a `SECURITY DEFINER` function that checks `auth.uid()`.
3. **Least privilege, by default closed.** Signed-out callers (`anon`) have no table privilege and cannot run any function. Nothing is open to `PUBLIC`. Trigger functions and internal helpers cannot be run by clients at all.
4. **Money is computed by the database.** Balances, budgets, reports and the weekly review are calculated from the ledger by SQL; the client cannot supply a figure that is stored as a balance.
5. **Append-only history.** Ledger entries, category changes, audit rows and reconciliation runs cannot be edited or deleted by clients; corrections are new, linked entries (reversals, adjustments).

## What is enforced
| Area | Rule | Where |
|---|---|---|
| Isolation | Every public table has RLS; every read policy is `user_id = auth.uid()` (profiles: `id`; system categories readable by all) | policies, migrations 001–020 |
| Writes | Only: create/delete own custom categories, rename a category, create an account, edit an account's name/provider/active flag, edit own profile name/timezone/onboarding flag. Nothing else is writable, at table or column level | grants (tested) |
| Functions | `SECURITY DEFINER` functions pin `search_path = ''`; client functions are revoked from `public` and `anon` and granted to `authenticated`; helpers are revoked from all three; the list of client-callable functions is fixed in a test | migrations, `016_security_audit.test.sql` |
| Views | Views run with the caller's rights (`security_invoker`) | tested |
| Idempotency | Every money-moving call carries an operation id; replays return the first result, a reused id with different content is refused (`IDEMPOTENCY_KEY_REUSED`); verified under 12-way concurrency | `concurrency.sh` |
| Pending data | Anything not confirmed (pending SMS, AI suggestions) cannot change balances; suggestions apply only through the approval function, one decision per suggestion | pgTAP |
| Deletion | A person can ask for deletion; for 30 days the plan is read-only and they can cancel; after that the purge removes everything they own, leaving only a one-way hash and timestamps | migration 008 |
| Audit | Sensitive actions write `audit_logs` (actor type user/system/admin); users can read their own, never change them | pgTAP |
| Push | Device tokens and deliveries are unreadable by clients; only the app's own register/unregister functions and a service-role sender touch them; lock-screen text is generic; a phone changing hands drops the previous person's unsent reminders. FCM key lives only in Supabase secrets; the sender endpoint needs a shared secret. See `PUSH.md` | pgTAP `017_push_delivery`, audit |
| Storage | The app uses no file storage. Storage tables have RLS and no policy, so no bucket is reachable. **Any future bucket needs policies and a test before use.** | tested |
| Secrets | No secret is in the repo or the app. Only the Supabase URL and anon key ship in the app (the anon key is public by design; protection is RLS). The service-role key and any OpenAI key stay server-side | by design, see below |

## How it is tested
- `supabase/tests/database/016_security_audit.test.sql` reads the catalog, so a new table or function cannot slip through: RLS on every table, nothing for `anon`, nothing open to `PUBLIC`, fixed `search_path` everywhere, an explicit allowlist of client-callable functions (a new function fails the test until it is added on purpose), an explicit allowlist of writable tables/columns and policies, then a **generic cross-user test**: person A uses every feature once (entries, transfer, reconciliation, CSV import, budget, bill and payment, goal and contribution, debt and payment, reminders, suggestions, deletion request), and person B must see none of A's rows in any of the 23 tables. The test also asserts A has rows in every readable table, so it cannot pass by testing empty tables.
- Per-feature pgTAP files test the same rules in more depth (refusals, cross-user calls to each function, replays).
- `supabase/tests/concurrency.sh`: parallel replays of the same operation post once; transfers write both entries or neither.
- The suite was mutation-checked: opening a function to `anon`, replacing a policy with `using (true)`, and exposing a trigger function each make the audit fail.

## Findings so far (Phase 7 audit)
| # | Finding | Status |
|---|---|---|
| F1 | Seven trigger functions were executable by signed-in users (they cannot do anything outside a trigger, but least privilege says no) | Fixed, migration 021, tested |
| F2 | No test failed when a new table, function or grant was added carelessly | Fixed, `016_security_audit.test.sql` |
| F3 | Isolation was tested per feature, not across every table at once | Fixed, generic cross-user test |
| F4 | `FORCE ROW LEVEL SECURITY` is not set | Accepted: the table owner is the migration/service role, and `SECURITY DEFINER` functions rely on owner access; clients never act as the owner |

## Open items (need people or infrastructure, not code)
1. **External security review** before real money or real users. Hand the reviewer this file, `DATABASE.md`, and the audit test. Scope: RLS and function privileges on the hosted project, Supabase Auth settings (email confirmation, rate limits, OTP expiry, password rules), mobile app storage and transport.
2. **Hosted-project settings, not in migrations:** Auth rate limits and CAPTCHA, leaked-password protection, JWT expiry, network restrictions on the database, PITR/backups on, log retention. Check each in the dashboard and record the value here.
3. **`pg_cron` for the purge** (`DATABASE.md`, account deletion) and, later, for scheduled notifications. Until scheduled, deleted accounts are not purged after 30 days.
4. **Backup retention window** for purged data and any legal record-keeping requirement: a privacy-owner decision for the notice.
5. **Mobile:** session storage uses the Supabase SDK defaults; no certificate pinning, no root detection, no screenshot blocking. Decide whether these are needed for a finance app at launch.
6. **Push:** the sender's shared secret and the Firebase service-account key must be created, stored only as Supabase secrets and rotated if exposed; `send-push` is deployed with JWT verification off, so its secret is its only protection.
7. **AI model layer** (built, not yet run against a real provider): `supabase/functions/review-model`. The key lives only in the Edge Function; the caller is the signed-in person (JWT verified, review read under their identity); only each finding's kind, label, amount and count are sent (no ids, text, names, dates or descriptions); the answer must be JSON of one shape, every sentence must name an existing finding, every number must be that finding's own amount or count, forecasts must read as forecasts and possible mistakes as things to check, no links. Anything else, or any provider failure, falls back to the database's own sentences. It writes nothing. Unit-tested with a fake provider (8 tests, the figure check mutation-checked).
8. **SMS detection and provider integrations** (optional tracks): each needs its own review before any of it ships; SMS detection is pending-only by design.

## Reporting and incidents
See `RUNBOOK.md` for what to do when something goes wrong.
