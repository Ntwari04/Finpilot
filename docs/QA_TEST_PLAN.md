# FinPilot QA test plan

Status at 2026-12-03. "Automated" means it runs in `supabase test db`, `flutter test`, the integration suite or a script and failed when the rule was deliberately broken. "Manual" and "Not done" are stated plainly so nothing reads as verified when it is not.

## Layers
| Layer | What | How to run | Last result |
|---|---|---|---|
| Database (pgTAP) | rules, refusals, isolation, privileges, every function | `npx supabase test db` | 17 files, 1378 tests pass |
| Concurrency | same operation 12 ways in parallel, transfers, posting during reconciliation | `bash supabase/tests/concurrency.sh` (needs psql and `DATABASE_URL`) | pass |
| Backup and restore | dump, restore to a scratch database, compare rows and balances, RLS intact | `bash scripts/backup-restore-drill.sh` | pass (local stack only) |
| Load | many people posting and reading at once | `bash scripts/load-check.sh` | 10 clients: 0 failures, ~740 posts/s, reads ~126 tx/s (local, not a hosted-plan figure) |
| App unit and widget | screens, flows, error mapping, read-only mode, offline queue | `flutter test` in `mobile/` | 520 pass |
| App integration | the real repositories against the local database | `flutter test integration_test` with the local stack up | 140 pass |
| Push sender logic | message shape, FCM error classification, service-account JWT | `node --test supabase/functions/send-push/fcm.test.ts` | 8 pass |
| Static | analysis | `flutter analyze` | clean |
| Device | Android emulator (Pixel 6, Android 13) against the local stack, driven by hand through adb | manual, 2026-12-03 | pass with 1 finding, see below; **real phone not done** |

## Emulator walk-through (2026-12-03)
Debug APK built, installed on a Pixel 6 emulator, pointed at the local Supabase. Passed: cold start with an expired stored session (falls back to sign-in, no crash); create account; onboarding; first account with RWF 250,000; expense RWF 30,000 (balance 220,000, database row matches); **offline** (airplane mode): entry saved to the queue and the banner says balances do not include it; back online it was sent exactly once (balance 215,000, one row, idempotency key set); Reports shows RWF 35,000 spent and the drill-down lists both entries; AI Manager and Weekly review open and state their limits; Reminder settings honestly says push is not set up; wrong password gives "Email or password is incorrect."; correct sign-in restores the data; force-stop and relaunch stays signed in.
**Finding (fixed the same day):** with no connection the overview cards spun for 40 seconds or more. Two causes: requests to a dead connection hang instead of failing, and Riverpod retries a failed provider up to 10 times while showing it as loading. Fixed with a 15-second deadline on every request (`TimeoutHttpClient`) and no automatic provider retries (every screen already has an error state with Try again). Re-run on the emulator: offline, the cards show "Balances could not be loaded." with Try again within 5 seconds; cold start offline shows "We could not load your profile." with Try again after about 15 seconds; queued entries sent exactly once on reconnect and the balance matched the database.
Not covered by this walk-through: transfers, reconciliation, CSV import on a device (file picker), bills, goals, debts, budgets, account deletion, small screens, large text, TalkBack, dark mode.

## Release-blocking checks (TDS section 15)
| # | Check | Status | Evidence |
|---|---|---|---|
| 1 | User A cannot read or write user B's data, in tables or functions | Automated | `016_security_audit` (every table, every user-owned feature seeded), each feature's pgTAP refusals, integration tests |
| 2 | A transfer creates both entries or neither, under concurrency | Automated | `concurrency.sh`, transfer pgTAP |
| 3 | CSV, webhook and offline replays never double post | Automated for CSV and offline/operation-id replays; **webhook intake does not exist yet** | `007_csv_import`, `concurrency.sh`, load check duplicate query |
| 4 | Pending SMS cannot affect balances | N/A today: SMS detection is not built. The ledger rejects non-confirmed sources (`SOURCE_NOT_ALLOWED`) and AI suggestions never change entries without approval | pgTAP; must be re-tested when the SMS track starts |
| 5 | Reconciliation adjustments are linked to a run and reproducible | Automated | `reconciliation` pgTAP, preview/confirm tests |

## Functional areas (each has pgTAP, widget and integration coverage)
Accounts and ledger, transfers and reversals, reconciliation (preview, confirm, adjustments), CSV import, offline queue, budgets and categories, recurring bills and income, savings goals, debts, reminders (in-app), dashboard, reports and drill-down, AI suggestions and approvals, weekly review, account deletion grace period and cancel.

## Rules every change must keep
- Money is whole RWF, never floats; the database computes totals.
- A refused action leaves nothing behind (no partial entry, audit row or notification).
- Replays with the same id return the first result; a reused id with different content is refused.
- Read-only during deletion grace; reading still works.
- Anything labelled forecast, check or uncertain is never presented as recorded fact.
- New table, function or grant fails `016_security_audit` until added on purpose.

## Not covered yet (needs you or infrastructure)
1. **Real device testing**: Android build, install, sign-in on a real network, offline behaviour with real connectivity changes, small screens, large text, TalkBack, low memory. The app has only run in widget tests and against the local database.
2. **Hosted project**: migrations on the real project, Auth settings, backups restored for real, scheduled purge, API rate limits.
3. **Load on the hosted plan**: the local figures only catch regressions.
4. **Usability testing with real people** in Rwanda (language, Kinyarwanda/French, mobile-money terminology, low-literacy flows). The app is English only today.
5. **Accessibility audit** beyond widget semantics.
6. **Push delivery to a real phone** (database, sender logic and app switch are tested; Firebase and the hosted scheduler are not set up, see `PUSH.md`), **model layer**, **SMS detection**, **provider integrations**: not built; each needs its own acceptance gate listed in `ACTION_PLAN.md`.
7. **External security review** (`SECURITY.md`).
8. **Store readiness**: listing, privacy policy and data safety form, content rating, signing keys, release track, support contact.
