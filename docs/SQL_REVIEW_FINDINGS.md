# Database foundation: apply and review results

Date: 2026-11-28. Postgres 15 container with a stub of Supabase `auth`, `anon`/`authenticated` roles and default privileges. **Not yet run on a real Supabase project.** Reproduce with `supabase/tests/smoke_test.sql`.

## Applied
All 5 migrations apply cleanly in order. Profile trigger fires on user creation.

## Passed
Balance maths (income, expense, transfer, reversal, reconciliation); idempotent replay of `post_transaction`; double reversal blocked; SMS reconciliation rejected; direct INSERT/UPDATE/DELETE on `transactions` denied; user B cannot see or act on user A's data.

## Status: items 1-6 and the race/lock/limits items below were fixed in `006_hardening.sql` and are covered by `supabase/tests/hardening_test.sql` (all pass; 12-way concurrent replays of the same operation return one result and one posting). Still open: see the end of this file.

## Defects confirmed by test

| # | Severity | Finding | Fix |
|---|---|---|---|
| 1 | High | Client can `UPDATE financial_accounts.opening_balance` directly. Balance changed from 125,000 to 1,024,999 with no ledger entry or audit record. Defeats the ledger-immutability rule. | Column-level grants (client may update only `name`, `is_active`, `provider`) or a trigger blocking `opening_balance`/`currency` changes once transactions exist; move account creation to an RPC. |
| 2 | High | `post_transaction` lets the client claim `source = 'provider'` or `'csv'`. Spoofs trusted-source provenance. | Client RPC accepts `manual` only; csv/provider posting via a server-only function (service role). |
| 3 | High | `anon` role retains EXECUTE on all RPCs (default privileges; `revoke ... from public` does not remove them). Blocked in practice only by the `auth.uid()` check. | `revoke execute ... from anon` for every RPC, and set default privileges to not grant functions to `anon`. |
| 4 | Medium | `transactions.category_id` has no foreign key. Deleting a category left 1 dangling reference. | Composite FK `(category_id)`; restrict delete (or soft-archive categories). |
| 5 | Medium | Duplicate external records not blocked: two posts with the same `source`/`source_reference` both succeed. | Partial unique index on `(user_id, source, source_reference)` where not null. |
| 6 | Medium | An `operation_id` used on one RPC is accepted by another: `reverse_transaction` replaying a `post_transaction` id returned the original posting's id. | Store operation type with the key; error if the replay's type or parameters differ. |

## Defects found by reading, not yet tested
- **Concurrent replay race:** the idempotency lookup happens before the account lock, so two simultaneous calls with the same `operation_id` can raise a unique violation instead of returning the original. Re-check after locking or catch `23505`.
- **Reversal does not lock the account**, so it can interleave with `reconcile_account` (TDS §9 requires one serialisation point). Lock the account row in `reverse_transaction`.
- **No insufficient-balance policy** for expenses/transfers (PRD §12 asks for one to be defined).
- **`reconcile_account` adjusts immediately**, with no preview or user confirmation of the difference (PRD §6.4 / TDS §9 say "if accepted").
- No length limits on `description`, `source_reference`; no bounds on `transaction_date`.
- Ledger tables are not protected against UPDATE/DELETE for roles that bypass grants (owner, service role); add a trigger.
- `auth.users` ON DELETE CASCADE removes ledger history; needs a retention decision.
- Reversal date is `now()`, not the original date; confirm reporting intent.
- ~~Known gaps (TDS §18): paired-transfer reversal, profile backfill~~ done in 011.
- `scripts/verification.sql` only inspects (it is not a test; it lives outside `supabase/tests/` because `supabase test db` runs every `.sql` file there and expects a TAP plan).

## Fixed in 006 (beyond items 1-6)
Concurrent-replay race (account lock taken before the idempotency check); reversal now locks the account; ledger/audit tables are append-only for all roles (cascade from auth.users still works); length limits and date bounds; new `operation_log` table. Source posting for `csv`/`provider` is now blocked on the client RPC; a server-only path is needed in Phase 3.

## Found while building the pgTAP suite
Supabase default privileges give `anon` and `authenticated` ALL on new public tables, including `TRUNCATE`. Row triggers and RLS do not stop TRUNCATE, so a direct database connection as `authenticated` could have emptied the ledger despite the append-only triggers. Fixed in `007_least_privilege_table_grants.sql`; covered by tests (verified to fail when the grants are restored).

## Still open
- ~~Insufficient-balance policy~~ decided: allow and flag (see DATABASE.md).
- ~~`reconcile_account` adjusts immediately~~ fixed in 009 (preview, then confirm against the previewed balance).
- ~~Retention for `auth.users` cascade~~ decided: 30-day grace then hard delete (see DATABASE.md). Still to do: enable pg_cron schedule, state backup retention window.
- ~~Paired-transfer reversal; profile backfill~~ done in 011.
- Run on a hosted (non-local) Supabase project; the local Supabase stack has now been verified (below).
- Confirm the CI workflow runs green on GitHub (its steps were exercised locally but never executed by GitHub Actions).

## Recommended next step
Add migration `006_hardening.sql` for items 1-6 plus the lock/race fixes, then convert `smoke_test.sql` into pgTAP tests that must pass in CI.

## Also found while testing 008
The original `account_balances` view (004) never exposed `opening_balance`, so the balance query in `verification.sql` was broken. Fixed in 008 by appending the column.

## Verified on the real local Supabase stack (2026-11-30)
`npx supabase db reset` applied migrations 001-009 with no errors. `npx supabase test db` ran real pgTAP: 4 files, 216 tests, all `ok` (same count as the local shim run, so the shim hid nothing). The only failure was `verification.sql` being picked up as a test; it was moved to `scripts/`.
