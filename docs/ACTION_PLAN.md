# FinPilot Action Plan

Based on: PRD v1.0, TDS v1.0 (25 Nov 2026), and `FinPilot_Database_Foundation_v1` (5 migrations + `verification.sql`, ~1,050 lines SQL).

## 1. Where the project stands

| Area | Status |
|---|---|
| PRD / TDS | Written (baseline specs) |
| Database foundation | Draft only. Covers profiles, accounts, categories, ledger, transfers, reversals, reconciliation, RLS, seed categories. **Never applied or tested** (TDS §18). |
| Repo | Git initialised, **no commits**. No `mobile/`, `supabase/`, CI, or docs layout from TDS §4. |
| Flutter app, Edge Functions, imports, offline sync, budgets, bills, debts, goals, notifications, AI | Not started |

**Known gaps in the DB draft (TDS §18):** no paired-transfer reversal; no profile backfill for existing auth users; grants/default privileges unreviewed; no pgTAP or cross-user RLS tests; no `pending_detected_transactions`, budgets, recurring items, debts, goals, import batches, provider tables.

## 2. Immediate actions (Week 0-1)

1. **Commit the baseline.** Move into the TDS layout (`supabase/migrations/`, `docs/`), add `.gitignore` and a secrets scan. First commit.
2. **Create environments.** Separate Supabase dev / staging / prod projects with independent credentials. Only dev is needed now.
3. **Apply the 5 migrations to a fresh dev project** (`supabase db reset` locally first). Fix whatever fails. Run `tests/verification.sql`.
4. **Review the SQL.** Check these against the specs:
   - Grants and default privileges for `anon` / `authenticated`, including `EXECUTE` on the RPCs.
   - `SECURITY DEFINER` functions: pinned `search_path`, `auth.uid()` checks.
   - Account row locking in posting, transfer and reconcile (serialisation).
   - Idempotency uniqueness on `(user_id, operation_id)` / source.
   - The `handle_new_user` trigger plus a backfill.
5. **Resolve open decisions** (PRD §15) that block design. Owners and dates are needed:
   - Provider/API partners (default: manual + CSV only for MVP).
   - SMS legal/Play-policy eligibility (default: feature-flagged, off).
   - Debt interest/principal/fee modelling.
   - Investments screen in or out of MVP (suggest out; use Goals/Accounts in the nav).
   - SLOs, retention, backups, incident ownership.

## 3. Phased delivery (maps to PRD §13 / TDS §17)

### Phase 1: Foundation and auth
- Flutter shell: Riverpod, GoRouter, Supabase SDK, theme, error handling.
- Auth: register, login, logout, recovery; profile bootstrap (RWF, Africa/Kigali); onboarding screens (UI-001 to 005).
- CI: format, analyze, unit tests, migration check, dependency and secret scanning.
- **Exit:** a user can sign up and land on an empty dashboard. RLS baseline is verified.

### Phase 2: Accounts and ledger
- Harden and finish DB: transfer reversal (atomic pair), `create_account` RPC, audit-log writes.
- pgTAP tests: every transaction type, signs, atomic transfer, double-reversal blocked, concurrency, idempotent retries.
- **Cross-user RLS and RPC tests** for every table (release blocker).
- Flutter: accounts list/detail/add (UI-007 to 009), transactions list/detail/add (UI-011, 012), balance display, pagination.
- **Exit:** ledger invariants (TDS §7) and RLS tests green in CI.

### Phase 3: Imports, offline, reconciliation
- Import tables (batches, row fingerprints); `import_csv_batch` with mapping, preview, dedup, partial-failure handling.
- Offline outbox (queued/syncing/synced/failed/needs_review), client-UUID idempotency, backoff, visible sync state.
- Reconciliation UI and history; confirm SMS is rejected as a source.
- **Exit:** repeat CSV and retried offline items never double-post; reconciliation adjustments are traceable.

### Phase 4: Budgets and obligations
- Tables and RPCs: budgets/allocations (expected vs received income, over-allocation guard), recurring income/bills, debts/payments, savings goals.
- Screens UI-014 to 022.
- **Exit:** budget rules tests pass; transfers and savings moves never counted as spending.

### Phase 5: Dashboard, notifications, reports
- Dashboard, reports with drill-down to transactions, Realtime (RLS-tested), FCM plus in-app notification records, server-side scheduler, quiet hours.

### Phase 6: AI Manager (read-only)
- Edge Function proxy: authorised minimised context, deterministic totals, schema-validated output with provenance and actual/forecast labels.
- Category suggestions, weekly review, approval centre (UI-023, 028). No ledger writes, no payment execution.
- **Exit:** AI tests for unsupported claims, stale data, approval enforcement.

### Phase 7: Hardening and release
- External security review, regression, load check, observability dashboards, backup/restore drill, store readiness, incident runbook.
- Optional gated tracks: Android SMS detection (pending-only), provider integrations. Each needs its own acceptance gate.

## 4. Docs to create (from TDS §4)
`DATABASE.md`, `API_SPECIFICATION.md` (versioned contracts, error codes), `SECURITY.md`, `UI_SPECIFICATION.md`, `QA_TEST_PLAN.md`.

## 5. Release-blocking checks (from TDS §15)
- [ ] User A cannot read or write User B's data (tables and RPCs)
- [ ] Transfer creates both entries or neither, under concurrency
- [ ] CSV/webhook/offline replays never double-post
- [ ] Pending SMS cannot affect balances, budgets or reconciliation
- [ ] Reconciliation adjustments are linked to a run and reproducible
- [ ] Reversal cannot repeat and never erases the original
- [ ] AI cannot execute payments or write to the ledger
- [ ] No secrets in the app or repo

## 6. Top risks
| Risk | Mitigation |
|---|---|
| Untested financial SQL | Phase 2 gate: no UI work depends on it until tests pass |
| Duplicate postings (offline/CSV) | Idempotency keys plus concurrency tests before Phase 4 |
| SMS/provider scope creep | Feature flags; MVP succeeds on manual + CSV |
| AI overstating certainty | Deterministic totals, provenance, user override |
| Schedule (~9 weeks is only indicative) | Treat as baseline; re-estimate after Phase 2 |

## 7. Suggested next step
Do items 1-4 of Section 2 first (commit, dev project, apply and verify migrations, SQL review). That converts the draft into a known-good ledger baseline and reveals the real size of Phase 2.


## Status (2026-11-30)
- Backend verified on the real local Supabase stack: migrations 001-011 apply cleanly on a fresh start, and real pgTAP passes 7 files / 370 tests.
- The real Supabase repositories were tested against that stack: 63 integration tests pass (sign-up, accounts, posting, idempotent retries, transfers, overdraft flag, reversals, keyset paging with 45 identical timestamps, deletion lifecycle, cross-user isolation, balance = opening + sum of signed amounts).
- Phase 1 (app shell, auth, onboarding, settings, deletion) and Phase 2 app features (accounts, activity, add transaction, transfer, reverse, balances) built, with 126 Flutter tests passing.
- Not verified: the Android build and a real sign-in on a device or emulator; GitHub CI has never run.
- Phase 2 gaps closed (2026-12-01): atomic transfer reversal and profile backfill (migration 011), with app UI and tests.
- Phase 3 started (2026-12-01): reconciliation screens (check balance: enter, review, confirm; history) with 18 + 19 Flutter tests and 9 integration tests; 166 Flutter unit/widget tests in total.
- Phase 3: CSV import done (2026-12-01): migration 012 (`import_csv_batch`, dry run, dedup by bank id or fingerprint with occurrence counting, atomic, idempotent, import history), the parsing/mapping/review flow, 81 new Flutter tests and 13 integration tests; 247 Flutter unit/widget tests in total.
- Phase 3: offline queue done (2026-12-01): encrypted durable outbox, engine with backoff and failure classification, sync triggers, pending UI, sign-out guard; 81 Flutter tests for it, 10 integration tests against the real server (lost-reply repeats recorded once). 328 Flutter unit/widget tests and 73 integration tests in total. **Phase 3 is complete.**
- Not verified anywhere: the Android build, the real keystore and connectivity plugin on a device, real file I/O on Android (tested on the host with an in-memory key), and GitHub CI.
- Phase 4a done (2026-12-01): zero-based monthly budgets and category changes. Migration 013 (append-only category history, `set_transaction_category`, budgets, allocations, `get_budget_status`, `set_budget_mode`, `set_budget_allocation`), real pgTAP 8 files / 522 tests, Plan tab (month selector, summary, category rows, add/edit/remove, planning with expected income, "Change category" on an entry), 29 Flutter tests for it, 9 integration tests against the real server. 357 Flutter unit/widget tests and 82 integration tests in total. Writing the widget tests found one real bug (the Add category sheet could open empty when categories had not loaded yet), now fixed.
- Phase 4b done (2026-12-02): recurring income and bills. Migration 014 (schedules, per-date occurrences, payment links, create/update/pause/resume/cancel, skip, record payment, overview, month forecast), real pgTAP 9 files / 682 tests, Bills screen and schedule form reached from the Plan tab, 30 Flutter tests for it, 12 integration tests against the real server. 387 Flutter unit/widget tests and 94 integration tests in total. The pgTAP tests found one real bug (resuming a paused schedule created no future dates), fixed.
- Phase 4d done (2026-12-03): savings goals. Migration 015 (goals, append-only contribution history, optional link to a transfer so money is not counted twice, create/update/archive, idempotent contributions, withdrawals capped at what is saved, progress and monthly amount needed computed in the database), real pgTAP 10 files / 827 tests (each key rule checked by breaking it and seeing a test fail; one gap found and closed), Goals screens reached from the Plan tab, 16 Flutter tests for them, 8 integration tests against the real server. 403 Flutter unit/widget tests and 102 integration tests in total. Writing the widget tests found one real bug (the progress bar's accessibility value made the screen throw), fixed.
- Phase 4c done (2026-12-03): debts. Product decisions taken (change them if wrong): a debt is money the person owes; the balance is the principal still outstanding; a payment is one ordinary expense for the whole amount, split by the person into principal, interest and fees; only principal lowers the balance; interest is not accrued automatically; one monthly due day per debt; borrowing more is a new debt. Migration 016 (debts, append-only payment history, create/update/archive, idempotent payments, no overpaying principal, balance and totals computed in the database), real pgTAP 11 files / 959 tests (six rules each checked by breaking it and seeing a test fail), Debts screens reached from the Plan tab, 16 Flutter tests for them, 8 integration tests against the real server. 419 Flutter unit/widget tests and 110 integration tests in total. Fixed along the way: the integration tests for goals and debts checked refusals with a pattern that did not wait for the call, so they could pass without checking; they now wait, and all still pass. **Phase 4 is complete.**
- Phase 5a done (2026-12-03): in-app reminders. Migration 017 (notification records with a dedupe key, preferences, quiet hours, `generate_my_notifications`, inbox, mark read), real pgTAP 12 files / 1085 tests (eight rules each checked by breaking it and seeing a test fail; one gap found and closed), a bell with an unread count on the home screen, a Reminders inbox that opens the bill, debt or goal, and Reminder settings (which kinds, 0 to 14 days ahead, quiet hours), 16 Flutter tests for them, 6 integration tests against the real server. 435 Flutter unit/widget tests and 116 integration tests in total.
- Not done in Phase 5 yet, and needs you: **push delivery** (a Firebase project, `google-services.json`, a device to test on, and a scheduler: the records already carry `push_after` so quiet hours are honoured and `generate_all_notifications()` is ready for a service-role cron). Budget-threshold reminders and the weekly review (the latter belongs with the AI Manager in Phase 6) are also not done.
- Phase 5b done (2026-12-03): the dashboard. The Overview tab now has This month (income received, spent, the difference, and a warning if the plan assigns more than is available), Coming up (overdue and next-two-weeks bills, expected income and debt payments, soonest first, at most five, each opening the bill or debt), and a short summary of savings goals, debts and unread reminders. No new database code: every figure comes from the functions already tested (budget status, recurring overview, debts, goals, reminders), so nothing is calculated twice; each card loads on its own, so one failing never hides the others. 19 Flutter tests for it (the selection of what is coming up is a pure function with its own tests; five rules checked by breaking them, one gap found and closed). 454 Flutter unit/widget tests and 116 integration tests in total.
- Phase 5c done (2026-12-03): reports with drill-down. Migration 018 (`get_month_report`: income and spending for a month grouped by category with each line's share and entry count, plus the previous month for comparison; `get_monthly_trend`: the last 1 to 24 months, quiet months as zero; `get_report_transactions`: the entries behind one line, paged, with the total over all of them). Same rules as the budget: month in the person's time zone, transfers are neither income nor spending, a refund or reversal takes money off, a reversal counts in the month and category of the entry it reverses, the current category is used. Every line drills down to entries that add up exactly to it; the report and the budget screen never disagree (both tested). Read-only, so reports keep working during the account-deletion grace period. App: a Reports screen (month arrows, summary with the comparison in words, where the money went and came from, last six months, each line opening its entries, each entry opening its account), reached from the Plan tab and from the Overview's "See where it went". pgTAP 13 files / 1159 tests, 476 Flutter unit/widget tests (22 new), 127 integration tests (11 new); the database rules and the screen's wording and drill-down parameters were checked by breaking them (one untested rule, a reversal counted in the original month, was found and covered). A drill-down loads at most 200 entries and says so when there are more.
- Phase 6a done (2026-12-03): AI Manager, first step: category suggestions and the approval centre. Built without a language model on purpose, so the guardrails can be proved before any model is attached. Migration 019 (`ai_suggestions`; `suggest_categories`, `get_ai_suggestions`, `decide_ai_suggestion`). A suggestion is a proposal stored beside the ledger. It exists only when at least two earlier entries with the same description (ignoring case and spacing, same income or expense side) were categorised and the most common category reaches 60% confidence, where confidence = matching / (all matching + 1), so it never reads 100% (two of two is 67, three of three is 75). It carries a plain reason, the entries it is based on, a `suggestion` label and a `source` (`rules` now, `model` later). Approval enforcement: clients cannot write the table; suggesting changes no entry, amount, balance or budget (tested); only an explicit approve sets a category, through the same `set_transaction_category` the person uses by hand (same checks, same history, audited); the person can pick a different category; a suggestion whose entry was since categorised or reversed only expires and never overwrites their choice; a decided suggestion cannot be decided again and a dismissed one is not offered again; other users cannot see or decide it; everything is read-only during the deletion grace period. App: an AI Manager screen (from the Plan tab) that says it only suggests, finds suggestions, shows each with its reason and a confidence in words, and offers Put in X, Choose another and Dismiss, with To review / Approved / Dismissed lists. pgTAP 14 files / 1235 tests, 492 Flutter unit/widget tests (16 new), 136 integration tests (9 new); six rules checked by breaking them.
- Phase 6b done (2026-12-03): the weekly review. Migration 020 (`get_weekly_review`). Deterministic and read-only: the database writes every sentence from the same figures as the reports and budget, for a Monday-to-Sunday week in the person's time zone (the latest finished week by default; the unfinished week and the future are refused with `INVALID_WEEK`). Findings: spending and income against the week before, where the spending went, the biggest single expense, entries with no category, possible duplicates (same account, amount and description within two days, never reversed; worded as something to check), categories over their plan, overdue bills, and, looking forward 7 days from today, bills due, income expected and debt payments due. Every finding carries a label (`actual` recorded, `forecast` scheduled or expected and not received, `check` possible mistake, `uncertain` a limit of the data) and evidence (a kind, up to 20 record ids, the full count); every claim has evidence behind it, a test checks that all ids belong to the person and that the spending figure equals the sum of the entries listed. Limits are stated: nothing recorded yet, latest entry more than two weeks old, fewer than three entries in the week. It changes nothing (no entries, audit, reminders, suggestions or balances) and gives the same answer when asked twice. App: a Weekly review screen (from the AI Manager) with Limits of this review, What happened, Worth checking and Coming up sections, each finding tagged Recorded, Check, Forecast or Limited data with "Based on N entries", week arrows, and shortcuts to suggestions, bills, debts and reports. pgTAP 15 files / 1309 tests, 501 Flutter unit/widget tests (9 new for the review, 25 AI in total), 137 integration tests (1 new); the review's rules were checked by breaking them, and two gaps (the two-day window for duplicates, paid bills not shown as overdue) were found and closed.
- Not done in Phase 6 yet: the optional model layer, a Supabase Edge Function that authenticates, sends only the review's minimised findings to a model with a server-side OpenAI key, validates the output against the schema, rejects any sentence or figure that is not backed by a finding, and writes into the same suggestion and review records with `source = 'model'`. It needs your OpenAI API key and an Edge Functions deployment; the AI tests for unsupported claims and stale data (already covered for the deterministic parts) extend to it.
- Phase 7 done in part (2026-12-03): the hardening that can be done and checked locally. Catalog audit of every table, function, grant, policy and view (`docs/SECURITY.md`): one real finding (seven trigger functions executable by signed-in users, closed by migration 021) and three gaps closed. New `016_security_audit.test.sql` (19 checks): RLS on every table, nothing for signed-out callers or PUBLIC, fixed search_path, allowlists for client-callable functions, writable tables/columns and policies (a new one fails until added on purpose), and a generic cross-user test where person A uses every feature and person B must see nothing in any of the 23 tables; mutation-checked. Regression: pgTAP 16 files / 1328 tests, concurrency check, 501 Flutter tests and 137 integration tests (last run before this phase, no app code changed). New: `scripts/backup-restore-drill.sh` (dump, restore to a scratch database, compare rows and recomputed balances, RLS intact), `scripts/load-check.sh` (parallel posting and reads; 10 clients: 0 failures, no double posts), both added to CI; `docs/RUNBOOK.md` (incident playbooks, observability signals, release checklist); `docs/QA_TEST_PLAN.md` (release-blocking checks with honest status).
- Not done in Phase 7, each needs you or infrastructure: external security review; hosted Supabase project settings (Auth limits, backups restored for real, PITR, pg_cron for the purge); Android build and real-device testing; GitHub CI has never run (nothing pushed); observability dashboards and crash reporting (need the hosted project and a provider choice); store readiness (listing, privacy policy, data safety form, signing, support contact); usability and accessibility testing with real people; Kinyarwanda/French. The optional tracks (SMS detection pending-only, provider integrations) are not started and each needs its own gate.
- Push delivery done up to the Firebase boundary (2026-12-03), see `docs/PUSH.md`. Migration 022: device tokens (never readable by clients), a delivery record per (reminder, phone), `register_device_token` / `unregister_device_token` for the app, and service-role-only `claim_push_deliveries` / `complete_push_delivery` for the sender. Rules tested in `017_push_delivery.test.sql` (47 checks, mutation-checked): once per phone, claimed with SKIP LOCKED, quiet hours respected, retried 3 times after a pause, dead tokens disabled, read/old/deleting reminders not pushed, a phone changing hands never delivers the old person's reminder, generic lock-screen text (no amounts or names), at most 10 phones. Edge Function `send-push` (FCM HTTP v1, shared-secret auth, never logs tokens or text); its logic is unit-tested (`node --test`, run in CI) but its HTTP calls have not run. App: a switch in Reminder settings that is honest when push is not set up, registers on sign-in, follows token refresh, and releases the phone before sign-out (this found and fixed a real bug: sign-out used `ref` after the screen was gone). pgTAP 17 files / 1378 tests, 515 Flutter tests, 140 integration tests, analyze clean.
- Not done for push, needs you: a Firebase project and `google-services.json`, the FCM service-account secret and a deployed, scheduled `send-push` on the hosted project (steps in `docs/PUSH.md`), then the Firebase client in the app and a test on a real phone. Not built: tapping a message to open the exact reminder.
- Budget-threshold and expected-income reminders done (2026-12-04). Migration 023: reminder kinds `budget_warning` (spent is 80% or more of the month's assigned amount, up to the amount), `budget_over` (strictly past it) and `income_due` (expected income within the lead days; worded as a forecast, never as money received), each once per allocation and month or per occurrence; two new switches (Budgets, Expected income) in Reminder settings; push wording stays generic. Figures come from the same `budget_month_rows` as the budget screen. `018_budget_income_reminders.test.sql` (53 checks, mutation-checked), 3 new widget tests and 3 integration tests. pgTAP 18 files / 1431 tests, 528 Flutter tests, 143 integration tests, analyze clean.
- Model layer built (2026-12-04), not yet run for real: Edge Function `review-model` (`supabase/functions/review-model`). Optional friendlier wording for the weekly review; read-only (writes nothing, so no `source = 'model'` rows are needed for the review). Rules enforced in code and tested with a fake provider (`review.test.ts`, 8 tests, run in CI; the figure check was broken on purpose and 2 tests failed): minimised input only, fixed JSON shape, every sentence tied to an existing finding, every number must be that finding's own amount or count, forecasts worded as forecasts, possible mistakes as checks, no links, and any failure falls back to the database's sentences. Needs you: an OpenAI key (`supabase secrets set OPENAI_API_KEY=...`), deployment, and the app calling it (not wired into the app yet, by design, until it has run for real).
- Next: tell me when the Firebase and hosted-project steps in `docs/PUSH.md` are done and I add the Firebase client; or the model layer (OpenAI key); or hosted-project setup and device testing.
