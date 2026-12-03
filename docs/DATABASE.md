# FinPilot Database Foundation — v1

This package implements the first database foundation for FinPilot:

- User profiles and RWF-only financial accounts
- System and user-defined categories
- An append-only posted transaction ledger
- Atomic transfers and transaction reversals
- Account balance calculation from the ledger
- Trusted-source reconciliation with auditable adjustment entries
- Row Level Security (RLS)
- Basic verification queries and seed categories

## Important scope boundary

This is the **foundation migration package**, not the complete FinPilot database. It deliberately does not yet implement budgets, recurring income, bills, debt repayment, savings goals, SMS ingestion, offline sync queues, provider connections, or AI tables. Those should be added after this ledger foundation has been reviewed and tested.

The package treats PostgreSQL as the authoritative store. It does not grant the mobile client direct write access to posted transactions. Financial writes go through narrowly scoped database functions.

## Prerequisites

- A Supabase project using PostgreSQL 15+
- Supabase CLI (recommended)
- A development project/database for first application
- Backups before applying to any database containing real data

## Apply

From the repository root:

```bash
supabase db push
```

Or apply the files in `migrations/` in ascending filename order using the Supabase migration workflow.

Do not manually re-run individual migration statements against a database where the migration has already been applied. Create a new migration for subsequent changes.

## Migration order

1. `001_core_schema.sql`
2. `002_ledger_functions.sql`
3. `003_reconciliation.sql`
4. `004_rls_indexes_and_permissions.sql`
5. `005_seed_system_categories.sql`
6. `006_hardening.sql` (immutability, anon lockdown, idempotency log, category FK, source-reference uniqueness)
7. `007_least_privilege_table_grants.sql` (removes default ALL/TRUNCATE grants from `anon` and `authenticated`)
8. `008_overdraft_flag_and_account_deletion.sql` (overdraft flag; account-deletion lifecycle)
9. `009_reconcile_preview_and_confirm.sql` (reconciliation preview and confirm)
10. `010_ledger_entries_view.sql` (read model for the activity list)
11. `011_reverse_transfer_and_profile_backfill.sql` (atomic transfer reversal; profile backfill)
12. `012_csv_import.sql` (CSV statement import)
13. `013_budgets_and_categories.sql` (category changes, monthly budgets and allocations)
14. `014_recurring_income_and_bills.sql` (recurring income and bills, occurrences, payments)
15. `015_savings_goals.sql` (savings goals and their contribution history)
16. `016_debts.sql` (debts and their payment history)
17. `017_notifications.sql` (in-app reminders, preferences, quiet hours)

## Important implementation notes

1. `financial_accounts.opening_balance` is the baseline balance at account creation. Do not change it to hide later discrepancies.
2. Account balances are calculated from the opening balance plus posted ledger entries. No mutable balance column is used as the source of truth.
3. Transaction `amount` is a positive magnitude. `adjustment_direction` is used only for reconciliation adjustments (`1` or `-1`).
4. Transfers are paired entries and are created atomically by `create_account_transfer`.
5. Posted transactions are not directly editable or deletable by the mobile client. Correct them using `reverse_transaction` and then create the correct replacement.
6. The reconciliation RPC accepts only `user_verified`, `csv_statement`, and `provider_api` sources. SMS is intentionally excluded as a trusted balance source.
7. A reconciliation difference is recorded as a separate adjustment transaction. It is not income or spending.
8. RLS is not a substitute for server-side validation. Review every function and policy before production.
9. Supabase `service_role` credentials must never be included in the Flutter application.
10. Before release, add automated database tests (pgTAP or equivalent), rate limits where appropriate, monitoring, backup/restore drills, and a full security review.

## Client calls

Use the Supabase RPC interface for these functions:

- `post_transaction`
- `create_account_transfer`
- `reverse_transaction`
- `get_account_balance`
- `reconcile_account`

Use authenticated sessions. The functions obtain the user identity from `auth.uid()` and do not accept a caller-supplied `user_id`.

## Function signatures

```sql
post_transaction(
  p_operation_id uuid,
  p_account_id uuid,
  p_amount bigint,
  p_transaction_type text,
  p_description text,
  p_transaction_date timestamptz,
  p_category_id uuid default null,
  p_source text default 'manual',
  p_source_reference text default null
) returns uuid

create_account_transfer(
  p_operation_id uuid,
  p_from_account_id uuid,
  p_to_account_id uuid,
  p_amount bigint,
  p_description text,
  p_transaction_date timestamptz
) returns uuid

reverse_transaction(
  p_operation_id uuid,
  p_transaction_id uuid,
  p_reason text
) returns uuid

get_account_balance(
  p_account_id uuid
) returns bigint

reconcile_account(
  p_operation_id uuid,
  p_account_id uuid,
  p_observed_balance bigint,
  p_source text,
  p_source_reference text default null,
  p_expected_calculated_balance bigint default null   -- required when p_source = 'user_verified'
) returns uuid

preview_reconciliation(               -- read-only
  p_account_id uuid,
  p_observed_balance bigint,
  p_source text
) returns table (calculated_balance bigint, observed_balance bigint, difference bigint,
                 will_adjust boolean, adjustment_direction smallint)
```

`create_account_transfer` and `reconcile_account` return their operation/record UUID, not a client-generated balance. Fetch the account balance after the operation if the UI needs to display the updated balance.

## Testing

| What | How |
|---|---|
| pgTAP tests (`supabase/tests/database/*.test.sql`: 682 assertions covering recurring income and bills, budgets, category history, ledger maths, idempotency, reconciliation, RLS, grants, append-only, cross-user isolation, overdraft flag, account deletion, reconciliation preview, ledger_entries view, transfer reversal, profile backfill) | `supabase test db` (CI does this) |
| Concurrency checks (`supabase/tests/concurrency.sh`: parallel replays, transfers, posting vs reconciliation) | `DATABASE_URL=... bash supabase/tests/concurrency.sh` |
| Inspection queries (not a test) | `scripts/verification.sql`, run manually in Studio or psql |
| Quick local loop without the Supabase CLI | `bash scripts/run-db-tests.sh` (Docker only; uses a tiny pgTAP-compatible shim and an auth stub, so CI remains the authority) |
| CI | `.github/workflows/database.yml`: fresh `supabase db start`, pgTAP, concurrency, then `db reset` and re-test |

Add a new pgTAP file for every new table, RPC or policy. A table without RLS fails `002_security.test.sql` automatically.

## Product decisions (recorded 2026-11-29)

**Insufficient balance: allow and flag.** Expenses, fees and transfers that take an account below zero are accepted; the ledger never raises an insufficient-balance error. `account_balances.is_overdrawn` is true while the balance is negative, for the UI and AI review to surface. Reason: real accounts overdraw, and CSV imports and offline queues deliver entries out of order, so blocking would reject true history.

**User deletion: 30-day grace period, then hard delete.**
1. `request_account_deletion()` schedules the purge 30 days out (idempotent) and audits it.
2. While pending the account is **read-only**: posting, transfers, reversals, reconciliation and new accounts fail with `ACCOUNT_DELETION_PENDING`. Reading history and balances still works.
3. `cancel_account_deletion()` restores normal use, but only before the scheduled time (`DELETION_WINDOW_CLOSED` afterwards).
4. `purge_deleted_accounts()` (service role / scheduler only) deletes `auth.users` rows past their date; the cascade removes every user-owned row, including the audit trail. Only `account_deletion_log` remains: a one-way SHA-256 of the user id plus timestamps, with no identity.
5. **Scheduling is not set up by the migration.** On Supabase enable `pg_cron` and run once: `select cron.schedule('finpilot-purge-deleted-accounts', '0 2 * * *', 'select public.purge_deleted_accounts()');`

Open points for the privacy owner: how long backups retain purged data (state the window in the privacy notice), and whether any record-keeping law or provider agreement requires keeping transaction data longer. Nothing in this repo has confirmed either.

## Reconciliation flow (preview, then confirm)

1. Client calls `preview_reconciliation(account, observed, 'user_verified')` and shows the user the calculated balance, the observed balance and the difference. Nothing is written.
2. If the user accepts, the client calls `reconcile_account(op_id, account, observed, 'user_verified', reference, expected)` where `expected` is the `calculated_balance` from the preview.
3. If the ledger changed in between, the call fails with `BALANCE_CHANGED`, books nothing and does not consume the `op_id`; the client previews again.
4. A typed balance (`user_verified`) without `expected` fails with `EXPECTED_BALANCE_REQUIRED`, so it can never adjust the ledger unseen. Automatic trusted sources (`csv_statement`, `provider_api`) may omit `expected`; if they send it, it is checked the same way.
5. The audit record stores `confirmed_against`. Replaying a confirmed call returns the original run even if the ledger has since moved on.

## Read model: `ledger_entries`

The app lists activity from `public.ledger_entries`, never from raw `transactions`. For every posted entry it provides `signed_amount` (the entry's effect on the account balance, with reversals and adjustment direction already applied), `is_reversed`, and for transfers `transfer_id` and `counterpart_account_id`. The signs are computed in the database with the same rules as `get_account_balance`, so the app never re-derives them; a pgTAP test asserts that `opening_balance + sum(signed_amount)` equals `get_account_balance` for every account in a scenario that contains every entry type.

The view is read-only for clients (it joins several tables, so it is not updatable, and only SELECT is granted). It runs with `security_invoker`, so RLS on `transactions` still applies.

## Reversing a transfer

`reverse_transfer(operation_id, transfer_id, reason)` reverses **both** legs in one database transaction, or neither: it locks both accounts in id order, writes two linked reversal entries, and records one audit entry. It is idempotent (same operation id and reason returns the original result), refuses a second reversal (`TRANSFER_ALREADY_REVERSED`), a foreign or unknown transfer (`TRANSFER_NOT_FOUND`) and a missing reason, and is blocked while account deletion is pending. A single leg still cannot be reversed with `reverse_transaction`, because that would unbalance the pair. As with every other write, the overdraft policy applies: if the destination has already spent the money, the reversal is allowed and the account is flagged overdrawn.

## Profile backfill

`backfill_profiles()` (service role only) creates a profile for any auth user without one, using the sign-up name. It ran once when migration 011 was applied and is safe to re-run.

## Tests must not depend on an empty database

The pgTAP files count rows only for their own test users (by id), never whole tables. A long-lived local database accumulates users from integration runs, and a test that counted all profiles or users would then fail for reasons unrelated to the code. Keep that rule when adding tests.

## CSV import

`import_csv_batch(operation_id, account_id, file_name, file_hash, rows jsonb, allow_partial, dry_run)` is the only client-reachable way to create `source = 'csv'` transactions (`post_transaction` still refuses it). The app parses the file and maps the columns; the server then validates every row again and never trusts the client's parsing.

- **Rows:** `{row, date: 'YYYY-MM-DD', amount (positive whole francs), type: income|expense|refund|fee|interest, description?, external_id?}`. At most 2,000 rows per call. Dates run from 2000-01-01 to tomorrow and are stored at midday in the profile's time zone.
- **Duplicates:** a bank-supplied `external_id` is the reference (`csvid:<account>:<id>`); without one the reference is a fingerprint of account, date, type, amount and normalised description (case and spacing ignored) plus the **occurrence number within the file**. So two identical rows in one file (two coffees) both import, while re-importing a file, or an overlapping statement, skips what is already there. `(user_id, source, source_reference)` is unique, so the database also enforces it. Duplicates are returned as a list of row numbers, never silently dropped. A duplicate cannot be forced in.
- **Rejected rows:** reported with a reason code (`invalid_amount`, `invalid_type`, `invalid_date`, `invalid_row`, `description_too_long`, `external_id_too_long`). Without `allow_partial` any rejected row refuses the whole import (`IMPORT_HAS_INVALID_ROWS`) and nothing is written; with it the valid rows import and the rest are reported.
- **Atomic and idempotent:** one transaction per batch; the account row is locked like every other write; the result is stored in `operation_log.result`, so a retry with the same operation id returns the original report, and the same id with different rows is `IDEMPOTENCY_KEY_REUSED`.
- **Dry run:** `p_dry_run = true` returns the same report without writing anything (no batch, no operation log), which is what the app's review step uses.
- **History:** `import_batches` (file name, SHA-256 of the file, counts) is append-only and readable by its owner only; each imported transaction carries `import_batch_id`. A batch that only reports duplicates is still recorded. Importing is blocked while account deletion is pending (even a duplicates-only batch), but a dry run still works.
- **Not done:** categories are not assigned by import; file rows can only become income or expense (a fee or interest line is imported as an expense or income); `csv_statement` stays unused as a reconciliation source until statement balances are imported and attributed to a batch.

## Budgets and category changes

Zero-based, monthly, whole RWF. The database computes every figure; the app never adds up transactions.

- **Available to assign** is income actually received in the month (income and interest, less reversals of them). Transfers and balance adjustments are never income. In explicit `planning` mode the person types an expected income instead: a forecast that is stored on the budget, never counted as received and never touches a balance.
- **Allocations** give a spending category an amount for a month (unique per budget and category, always above zero; setting 0 removes it). `set_budget_allocation` refuses raising the total beyond what is available (`BUDGET_OVER_ALLOCATED`), but lowering is always allowed, so a month that became over-assigned (income reversed, forecast lowered, mode switched) can always be fixed. The budget row is locked while checking.
- **Spending** per category is expenses and fees less refunds; a reversal counts in the month and category of the entry it reverses. Months follow the profile's time zone. Transfers and adjustments are excluded.
- **`get_budget_status(month)`** returns one jsonb document: mode, planned and received income, available, allocated, unallocated (negative when over-assigned), total and uncategorised spending, each allocated category with its spend, and spending in categories without an allocation.
- **Category changes** are append-only (`transaction_category_changes`, ordered by an identity `seq`, not a timestamp, so two changes in the same instant still have a defined latest). The ledger row itself is never edited; the `ledger_entries` view shows the latest category and a reversal inherits its original's. `set_transaction_category` refuses transfer legs, adjustments and reversals (`CATEGORY_NOT_ALLOWED_FOR_TYPE`), a category of the wrong kind (`CATEGORY_TYPE_MISMATCH`) and unknown categories, does nothing if unchanged, and writes an audit entry.
- Budget writes and category changes are blocked while account deletion is pending, like every other write; reading stays allowed.
- **Not done yet:** debts, savings goals, rollover of unspent money, category management (creating or renaming categories).

## Recurring income and bills

A schedule says what is *expected*. It never posts anything and never changes a balance; only a payment the person records does.

- **Schedules** (`recurring_items`): kind (`income` or `bill`), name (1-80), amount above zero, frequency (weekly, biweekly, monthly, quarterly, yearly), a first due date, an optional usual account and category (a bill needs a spending category, income an income category), status `active`, `paused` or `cancelled`. At most 200 that are not cancelled. A start date can be up to a year back or three years ahead.
- **Due dates:** monthly and longer schedules keep the start date's day of the month, using the last day of a shorter month (31 January, 28 February, 31 March) and returning to the 31st afterwards; a yearly 29 February becomes 28 February in other years. Dates are plain calendar dates; "today" is the profile's time zone's today.
- **Occurrences** (`recurring_occurrences`): each due date is a row holding the amount expected on that date, so changing a schedule never rewrites the past. They are created on demand (when the overview is read or a schedule is changed) for the next 60 days, so no background job is needed, and never for dates before the schedule was created or resumed (a start date in the past is not backfilled). Nothing is created while account deletion is pending, so reading still works.
- **Paying** (`record_recurring_payment`) is one transaction: an ordinary ledger entry (expense for a bill, income for income, in the schedule's category, named after it unless a note is given) through `post_transaction`, plus a link row (`recurring_payments`, append-only). Retrying with the same operation id returns the same entry and adds no second link. Several payments can settle one occurrence (partial payment); paying more than expected is allowed and counts as paid. A payment whose entry was later reversed stops counting, so reversing in Activity reopens the due date.
- **Status of a due date** is computed: `skipped`, `paid` (paid at least the expected amount), `overdue` (past its date and not fully paid), `partial` (part paid, not yet due) or `upcoming`.
- **Skipping** is allowed only while nothing has been paid (`OCCURRENCE_HAS_PAYMENTS`), can be undone, and a skipped due date cannot be paid (`OCCURRENCE_SKIPPED`).
- **Changing a schedule** (`update_recurring_item`): a changed amount applies to due dates from today that are open and untouched; a changed frequency or start date removes those and regenerates them. Anything overdue, skipped or with a payment keeps what was expected then. **Pause** and **cancel** remove the same untouched future due dates (overdue ones stay as history); **resume** starts again from today and never invents the dates missed while paused. **Cancelled is final** (`RECURRING_CANCELLED`); to continue, add a new schedule. Pausing or cancelling twice does nothing and is audited once.
- **`get_recurring_overview()`** returns today, every schedule (with its next due date while active) and the due dates that matter: overdue and unpaid ones of any age, plus those from 90 days back to 60 days ahead. **`get_month_schedule(month)`** returns the income and bills the schedules expect in a month (skipped ones left out; months beyond the 60 days project the current amount). It is a forecast: it is never counted as received income and does not affect budget allocation limits. The app offers it as a suggestion when planning with an expected income.
- Writes are blocked while account deletion is pending; reading stays allowed.
- **Not done yet:** reminders and push notifications (Phase 5), linking an existing transaction to a due date, rolling a schedule's category into the budget automatically, ending a schedule on a date.

## Savings goals

A goal is a plan. It never posts a transaction, changes a balance, or counts as income or spending; setting money aside is a record kept beside the ledger.

- **Goals** (`savings_goals`): name (1-80), target above zero, an optional target date (today up to 50 years ahead; only checked when changed, so an old goal can be edited after its date passes), an optional account the money is kept in, archived or not. At most 50 that are not archived. Goals are archived, never deleted.
- **History** (`goal_contributions`, append-only): a `contribution` or `withdrawal` with an amount, a date (not before 2000, not in the future), a note up to 200 characters and an operation id. A mistake is corrected with a withdrawal, never by editing. A withdrawal cannot exceed what is saved (`GOAL_INSUFFICIENT_SAVED`). Retrying with the same operation id records once; reusing it with different details is refused (`IDEMPOTENCY_KEY_REUSED`, which also covers pointing the same operation at a different transfer).
- **Based on a transfer** (optional, contributions only): so money you moved into a savings account and then earmarked is not counted twice. The transaction must be a posted transfer into an account (`GOAL_TRANSFER_REQUIRED`), into the goal's account if it has one (`GOAL_TRANSFER_WRONG_ACCOUNT`), not reversed (`GOAL_TRANSFER_REVERSED`), and the amounts earmarked from one transfer cannot add up to more than the transfer (`GOAL_TRANSFER_OVER_ALLOCATED`). If the transfer is reversed later, the contribution stays in the history but stops counting, and saved falls accordingly. `get_linkable_transfers` lists posted transfers in from the last 180 days with their unearmarked remainder.
- **Progress** is computed by the database (`get_savings_goals`): saved (never below zero), remaining, whether it is complete, days left, whether the date passed unmet, and the monthly amount needed (remaining spread over the days left, rounded up, the whole remaining amount if due today, none if there is no date, it is complete or the date passed).
- Writes are blocked while account deletion is pending; reading stays allowed. Account purge removes goals and history.
- **Not done yet:** reminders (Phase 5), automatic contributions, splitting one transfer across goals in a single step, rollover into a budget.

## Debts

A debt is money the person owes. Its balance is the **principal still outstanding**: the starting balance less the principal part of every payment that still counts.

- **Debts** (`debts`): name (1-80), an optional creditor, a starting balance above zero, an optional minimum payment, an optional due day of the month (1-31; a 31 falls on the last day of a shorter month and the next due date is computed from it), archived or not. At most 50 that are not archived. Archived, never deleted. Changing the starting balance is allowed only if it stays at or above what has been paid off (`DEBT_BALANCE_BELOW_PAID`), and is audited with the previous value.
- **Paying** (`record_debt_payment`) is one transaction: one ordinary ledger expense for principal + interest + fees through `post_transaction`, plus an append-only row in `debt_payments` holding the split. Only principal lowers the balance; interest and fees are totalled separately. The split must be non-negative and add up to something above zero (`INVALID_AMOUNT`); principal cannot exceed the balance (`DEBT_OVERPAYMENT`); a payment of only interest or fees is allowed, also once the debt is paid off. The same operation id drives the ledger entry and the payment row, so a retry records once; reusing it with a different split, debt or date is refused (`IDEMPOTENCY_KEY_REUSED`). Dates run from 2000 to today in the profile's time zone and are stored at midday.
- **A payment whose ledger entry was reversed** stays in the history, flagged as no longer counting, and the balance goes back up (reversing in Activity reopens a paid-off debt).
- **`get_debts()`** returns every debt (archived last) with balance, paid-off flag, next due date and days until, minimum payment, and totals of principal, interest and fees from payments that still count. **`get_debt_payments(debt, limit)`** returns the history newest first.
- Writes are blocked while account deletion is pending; reading stays allowed. Account purge removes debts and payments.
- **Decisions to confirm:** interest is not accrued automatically (the balance moves only when a payment is recorded); a debt owed *to* the person is not modelled; borrowing more is recorded as a new debt; payments post without a category.
- **Not done yet:** reminders (Phase 5), payoff projections (snowball or avalanche), automatic interest, choosing a category for payments.

## Notifications and reminders

A notification is a durable **record**; it is the source of truth. A push message (not built yet: it needs a Firebase project and a device) will be a copy of a record, sent no earlier than the record's `push_after`.

- **Records** (`notifications`): kind (`bill_due`, `bill_overdue`, `debt_due`, `goal_due`), a title and body in plain words, the thing it is about (`recurring_occurrence`, `debt` or `savings_goal`) and its due date, `read_at`, and a **dedupe key** unique per person, so the same reminder is never created twice however often generation runs. Clients can only read the table; the person can mark records read through functions. Nothing here posts a transaction or changes a balance.
- **Generation** (`generate_my_notifications`, called by the app when it opens or refreshes; `generate_all_notifications` for a service-role scheduler): a **bill** is reminded about when its occurrence is open, the schedule is active, it is not paid in full and it falls due from today up to the lead time (title says today, tomorrow or in N days; the body says what is left to pay). A bill past due and not paid in full gets one overdue reminder, for the last 30 days only. A **debt** is reminded about when it has a due day, a balance, is not archived, falls due within the lead time and nothing has been paid since the previous due date. A **savings goal** is reminded about when it has a target date within the lead time, is not archived and is not complete. Paused, skipped, paid, paid-off, archived and reached things are left alone.
- **Preferences** (`notification_preferences`, defaults when never saved): bills, debts and goals on or off; lead time 0 to 14 days (default 3); quiet hours (off by default, 21:00 to 07:00 when switched on) as local times in the profile's time zone, which may run past midnight and may not start and end at the same time.
- **Quiet hours** do not hide a record from the in-app inbox; they only move `push_after` to the end of the quiet period (the end itself is not quiet, the start is).
- Everything is per person; generating, reading and marking read touch only the caller's rows. While account deletion is pending nothing is generated and nothing can be changed (reading works). Purging an account removes records and preferences.
- **Not done yet:** budget-threshold reminders, income reminders, the weekly review (Phase 6 with the AI Manager), a retention limit on old records.

## Reports and drill-down
- **Same rules as the budget.** A month is judged in the profile's time zone (default Africa/Kigali). Income and interest are income; expenses and fees are spending; a refund takes money off spending; transfers between own accounts and reconciliation adjustments are neither. A reversal counts in the month, and the category, of the entry it reverses, so reversing last month's expense corrects last month. The category shown is the current one (the category history is honoured).
- **`get_month_report(month)`:** income, spending, net, the previous month's income and spending, and two lists (`spending`, `income_sources`) of lines: category (null name = uncategorised), amount, `share_percent` and `entry_count`, largest first. A test asserts the lines add up to the totals and that the totals equal `get_budget_status`.
- **`get_monthly_trend(months)`:** 1 to 24 months (default 6), oldest first, the current month last; months without activity are zero rather than missing (`INVALID_RANGE` otherwise).
- **`get_report_transactions(month, kind, category, limit, offset)`:** the entries behind one line. `kind` is `spending` or `income` (`INVALID_KIND`); a null category is the uncategorised line; `limit` is 1 to 200 (`INVALID_LIMIT`). Each entry's `amount` is its contribution to the line (a refund or a reversal of spending is negative), and `total` is the sum over all matching entries, not just the page, so it always equals the figure on the report line.
- **Internal helpers** `report_rows` and `report_today_month` are not callable by clients; the three functions above are granted to `authenticated` only. They only read, so they work during the 30-day account-deletion grace period. Tests: `013_reports.test.sql`.

## AI Manager: category suggestions and approvals
- **Read-only by design.** A suggestion is a row in `ai_suggestions` (kind `category`, the entry, the suggested category, confidence 0 to 100, a plain reason, up to five evidence entries, `source` `rules` or `model`, status `pending`, `approved`, `dismissed` or `expired`). Clients can only read their own rows; every change goes through the three functions below.
- **`suggest_categories(limit)`:** looks at the person's uncategorised, unreversed income and expense entries (newest first, 1 to 200). An entry gets a suggestion only when at least two earlier entries with the same description (case and extra spaces ignored, same income or expense side) were categorised and the most common category reaches 60% confidence. Confidence is matching / (all matching + 1), so it is never 100. Idempotent: one suggestion per entry, a dismissed one is not made again. Returns how many were created and changes no entry, amount, balance or budget. Blocked during the deletion grace period.
- **`get_ai_suggestions(status, limit)`:** the approval-centre list with the entry, account, suggested and applied category names, reason, confidence, evidence ids and `is_stale` (the entry has since been categorised or reversed).
- **`decide_ai_suggestion(id, decision, category)`:** the only way a suggestion changes anything. `dismiss` changes nothing. `approve` sets the entry's category through `set_transaction_category` (the same checks and history as by hand, so a category of the wrong type is refused and the suggestion stays pending); `category` lets the person choose a different one. A suggestion whose entry changed meanwhile returns `expired` and never overwrites the person's choice. Deciding twice is `SUGGESTION_ALREADY_DECIDED`; another person's suggestion is `SUGGESTION_NOT_FOUND`. Approvals and dismissals are audited. Tests: `014_ai_suggestions.test.sql`.

## AI Manager: the weekly review
- **`get_weekly_review(week)`:** a Monday-to-Sunday week in the profile's time zone. With no week it is the latest finished week; any day in a week selects it; the current, unfinished week, the future and dates before 2000 are `INVALID_WEEK`. It returns the week, whether it is the latest, the previous and next week to navigate to, the date of the latest entry (`data_through`), the number of entries in the week and `findings`.
- **A finding** is `kind`, `label`, `text`, `amount` and `evidence` (`kind`, up to 20 `ids`, full `count`). Labels: `actual` (recorded), `forecast` (scheduled or expected, never presented as received), `check` (possible mistake), `uncertain` (a limit of the data). Every `actual`, `forecast` and `check` finding has evidence; nothing is stated without records behind it.
- **Kinds:** `spending` and `income` (against the previous week), `top_categories`, `biggest_expense`, `uncategorised`, `possible_duplicates`, `over_budget` (the plan of the month the week ends in), `overdue_bills`, then looking 7 days ahead from today `upcoming_bills`, `upcoming_income`, `upcoming_debts`; and the limits `no_data`, `stale_data` (latest entry over 14 days old) and `thin_week` (fewer than 3 entries).
- **Possible duplicates:** two unreversed expenses in the same account with the same amount and the same description (case and spaces ignored) within 48 hours, at least one in the week. Worded as something to check, because repeat purchases are legitimate.
- **Same rules as reports and budgets** (`report_rows`, `budget_month_rows`): transfers are neither income nor spending, refunds and reversals take money off, a reversal counts in the month of the entry it reverses. Read-only: it adds no entry, audit row, reminder or suggestion, is repeatable, works during the deletion grace period; the internal builder `weekly_finding` is not callable by clients. Tests: `015_weekly_review.test.sql`.

## Security checks (Phase 7)
- Migration 021 revokes execute on the trigger functions from `public`, `anon` and `authenticated`.
- `016_security_audit.test.sql` fixes the allowlist of functions signed-in users can call, the tables and columns they can write, and the policies that exist. **Adding a function, table or grant means updating that test on purpose.** See `SECURITY.md` for the model, findings and open items, `RUNBOOK.md` for operations, `QA_TEST_PLAN.md` for the release-blocking checks.

## Push delivery
See `PUSH.md`. `device_tokens` and `push_deliveries` have row level security and no client privileges. Clients call `register_device_token(token, platform)` and `unregister_device_token(token)`. The sender (service role only) calls `claim_push_deliveries(limit)` and `complete_push_delivery(id, outcome, error)`; `push_message(kind)` fixes the generic lock-screen text. Tests: `017_push_delivery.test.sql`.
