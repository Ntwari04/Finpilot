# FinPilot QA test plan

Status at 2026-12-03. "Automated" means it runs in `supabase test db`, `flutter test`, the integration suite or a script and failed when the rule was deliberately broken. "Manual" and "Not done" are stated plainly so nothing reads as verified when it is not.

## Layers
| Layer | What | How to run | Last result |
|---|---|---|---|
| Database (pgTAP) | rules, refusals, isolation, privileges, every function | `npx supabase test db` | 19 files, 1487 tests pass |
| Concurrency | same operation 12 ways in parallel, transfers, posting during reconciliation | `bash supabase/tests/concurrency.sh` (needs psql and `DATABASE_URL`) | pass |
| Backup and restore | dump, restore to a scratch database, compare rows and balances, RLS intact | `bash scripts/backup-restore-drill.sh` | pass (local stack only) |
| Load | many people posting and reading at once | `bash scripts/load-check.sh` | 10 clients: 0 failures, ~740 posts/s, reads ~126 tx/s (local, not a hosted-plan figure) |
| App unit and widget | screens, flows, error mapping, read-only mode, offline queue | `flutter test` in `mobile/` | 540 pass |
| App integration | the real repositories against the local database | `flutter test integration_test` with the local stack up | 144 pass |
| Push sender logic | message shape, FCM error classification, service-account JWT | `node --test supabase/functions/send-push/fcm.test.ts` | 8 pass |
| Static | analysis | `flutter analyze` | clean |
| Device | Android emulator (Pixel 6, Android 13) against the local stack, driven by hand through adb | manual, 2026-12-03 | pass with findings, see below; **real phone not done** |

## Emulator walk-through (2026-12-03)
Debug APK built, installed on a Pixel 6 emulator, pointed at the local Supabase. Passed: cold start with an expired stored session (falls back to sign-in, no crash); create account; onboarding; first account with RWF 250,000; expense RWF 30,000 (balance 220,000, database row matches); **offline** (airplane mode): entry saved to the queue and the banner says balances do not include it; back online it was sent exactly once (balance 215,000, one row, idempotency key set); Reports shows RWF 35,000 spent and the drill-down lists both entries; AI Manager and Weekly review open and state their limits; Reminder settings honestly says push is not set up; wrong password gives "Email or password is incorrect."; correct sign-in restores the data; force-stop and relaunch stays signed in.
**Finding (fixed the same day):** with no connection the overview cards spun for 40 seconds or more. Two causes: requests to a dead connection hang instead of failing, and Riverpod retries a failed provider up to 10 times while showing it as loading. Fixed with a 15-second deadline on every request (`TimeoutHttpClient`) and no automatic provider retries (every screen already has an error state with Try again). Re-run on the emulator: offline, the cards show "Balances could not be loaded." with Try again within 5 seconds; cold start offline shows "We could not load your profile." with Try again after about 15 seconds; queued entries sent exactly once on reconnect and the balance matched the database.

### Second pass: more flows (2026-12-03, same emulator)
Passed, each checked on screen and against the database:
- **Transfer** RWF 5,000 between two accounts: both entries created with the same description, total across accounts unchanged, not counted as spending. The overdraft warning appears when the amount is above the balance.
- **Reconciliation**: entered 4,200 against a calculated 5,000; the preview showed -RWF 800 and posted nothing; confirming posted one adjustment linked to a reconciliation run, and the account shows "Verified balance".
- **Bill**: Rent RWF 80,000 monthly from Bank of Kigali. "Coming up" shows this month's and next month's due dates; Record payment posted one expense (Bank of Kigali 216,000 to 136,000, matches) and moved the item to "Paid or skipped".
- **Savings goal**: Laptop target 300,000; setting aside 50,000 shows 16 percent and one history line; the goal says it does not move money between accounts.
- **Debt**: Phone loan 60,000; a payment of 10,000 from MoMo wallet (balance 4,200) was recorded as one expense. By design (migration 008) the ledger allows negative balances and flags them: the account shows "-RWF 5,800 Overdrawn" and the overview says "MoMo wallet is overdrawn."
- **Forecast income**: "Plan with expected income" is labelled as a forecast that is never counted as received.
- **Account deletion**: the confirmation explains 30 days read-only; the overview and settings show "Account deletion scheduled" with Cancel deletion; adding an account is blocked; Cancel deletion clears both profile columns.

Findings, none blocking, all handled the same day:
1. **Stale validation message**: a validation error stayed visible after the field became valid, until the next submit. Fixed: every form re-validates as the person types after first touching a field (`AutovalidateMode.onUserInteraction`); widget test added.
2. **Debt payment from an account that cannot cover it gave no warning** (unlike transfers). Fixed: the payment dialog now says "<account> will be overdrawn by RWF N." before saving, and still allows it; widget tests for both cases.
3. **Bill row said "next Dec 3" after that date's payment was recorded.** Not a bug: "next" is the next scheduled date on or after today, and today's occurrence is shown as Paid in the list below. Left as is.
4. **Add account and Add transaction did nothing visible while read-only.** Fixed: they now show "Your account is read-only while deletion is pending. Cancel the deletion to make changes."; the read-only test was updated to check the message.

### Third pass (2026-12-03, new build with the fixes)
Verified on the device: a validation message disappears as soon as the field is corrected (Add goal); the debt payment dialog warns "MoMo wallet will be overdrawn by RWF 15,800." before saving; a Food budget of RWF 30,000 was assigned and shows "RWF 30,000 left"; trying 500,000 is refused with "That is more than is available to allocate this month."; dark mode looks right on the overview.
**Finding (fixed):** at 1.8 times text size the "This month" card on the overview ran off the right edge (label and amount side by side). Same pattern existed on the reports summary, plan summary, bill details and reconciliation. Fixed with one shared `LabelValueRow` that wraps both sides; a widget test covers a 2x text scale on a 360 pixel screen. Re-checked on the device: the overview card wraps cleanly; no overflow was logged while opening the other tabs. Not every screen was inspected by eye at large text.
### Fourth pass (2026-12-03)
Verified on the device: removing a budget category (Food, RWF 30,000) takes it off the plan and the database allocation is gone. **CSV import through the real Android file picker**: a 4-row statement with a header was read with the right columns and date format; the in-file repeated reference was recognised, so "Import 3 transactions" posted three entries (database total RWF 63,500) and the account total moved from 130,200 to 166,700; re-choosing the same file said "This exact file was imported before (3 new, 1 already there)" and offered nothing to import. **Small screen** (600 by 1024 pixels at 240 dpi): overview, accounts, activity and plan tabs fit with no overflow logged.
### Fifth pass (2026-12-03)
Verified on the device: **change category** on an entry (Taxi to Transport; the ledger stays append-only, so the choice is a row in `transaction_category_changes`, not an edit of the entry); **reverse** (asks for a reason of at least 3 characters, adds a reversal entry of +RWF 5,000, the original stays, balance 172,500 to 177,500); **archive an account** (MoMo wallet disappears from the lists and the total).
**Finding (fixed):** archiving an overdrawn account silently dropped its -RWF 15,800 from "Total across accounts" and the confirmation did not say so. The dialog now adds "Its balance of X will no longer be counted in your total." when the balance is not zero; widget test added.
The AI Manager found nothing to suggest for this person because the entries had no earlier categories to learn from; approving a suggestion was not exercised on the device (widget- and database-tested).
### Sixth pass (2026-12-03)
Verified on the device: the **read-only message** (with deletion pending, Add account says "Your account is read-only while deletion is pending. Cancel the deletion to make changes."; Cancel deletion restores it); **forgot password**: an empty field is refused, the error clears as you type, and an address with no account gets the same "If an account exists for that address, we have sent a link" answer, so it does not reveal who has an account; **sign-up** with all fields empty names each missing field; **isolation**: a second person signed up on the same phone sees no accounts, activity, goals, debts or reminders of the first.
### Seventh pass (2026-12-03)
Verified on the device with a new person (Bob): account and three "Taxi" expenses (two put in Transport, one left without a category). **AI Manager** suggested Transport for the third with "Fairly sure (67%)", the reason "You put all 2 earlier entries described as "Taxi" in Transport." and "Based on 2 earlier entries"; before approval the database had no category change for the entry, and after "Put in Transport" it had exactly one. Buttons offered: Put in Transport, Choose another, Dismiss.
**Accessibility sweep (not TalkBack itself):** on the overview, accounts, activity, plan, settings and reminders screens every tappable element has a label. Text fields could not be judged from the uiautomator dump, which does not show field labels; the code gives each a `labelText`. TalkBack is installed on the emulator but was not driven.
### Eighth pass (2026-12-04)
Verified on the device as Bob: a bill due today (Internet, RWF 25,000) appears in "Coming up" on the overview and, after a pull-to-refresh on the Reminders screen (and again after a cold start), as one reminder "Internet is due today", with a "1" badge on the bell; reopening the app did not duplicate it (one row in the database); "Mark all as read" sets it read in the database and the badge goes away; the reminder settings screen lists bills, debt payments, goal dates, lead days and quiet hours and says push is not set up; sign out and sign in again restores the same data, and the read state persists.
Observation: a reminder for a bill added a moment ago only appears after a refresh or the next app start, not the instant the Reminders screen is opened. Not a defect by the design in RUNBOOK (reminders are created when the app opens or refreshes), but worth knowing when people expect it immediately.
### Ninth pass (2026-12-04)
Verified on the device: **reminder preferences take effect**. With Bills switched off and saved (stored in `notification_preferences`), a new bill due today (Water, RWF 8,000) produced no reminder after a refresh (still one reminder in the database). Switching Bills back on and saving, then refreshing, created "Water is due today" alongside the earlier Internet one (two rows, no duplicates).
### Tenth pass (2026-12-04)
Verified on the device: **signing back in as the first person** (Aline, local test account whose password was reset in the local database for this check) after the second person used the phone: her balance (RWF 177,500, archived account excluded), goals and debts are intact, and none of the second person's bills or reminders appear. **Sign-out with an unsent entry**: offline, an entry showed "Not sent yet"; Sign out asked "Sign out and delete unsent entries?" with "Stay signed in" as the safe choice; staying signed in and reconnecting sent the entry exactly once (one row in the database).
### Eleventh pass (2026-12-04)
Verified on the device: **month navigation** on Plan: November (empty, "Nothing scheduled this month") and January 2027 (shows the monthly Rent as expected) both open without errors. **Activity paging** with 70 extra entries added through the posting function (page size 30): the list shows 30, ends with "Load older transactions", loads the next pages, and after the last page the button is gone with the oldest entry (the 1 December import) at the bottom. Entries were not counted one by one, so a duplicate or gap between pages is not ruled out by this check (the repository paging has widget and integration tests).
Visual note (fixed): the floating "Add transaction" button partly covered "Load older transactions"; the list footer now leaves room below it.
Not covered: TalkBack spoken output, a real phone on a real network.

### Twelfth pass (2026-12-04): detected transactions with the flag on
Fresh emulator install, new user, one account (RWF 200,000). The SMS flag was turned on in the local database and four detections were submitted through the database function (the Android reader does not exist). Verified on the device: the Plan tab card appeared only when something was waiting, with the right count and "not in your balances yet"; the list shows newest first with direction, amount and a not-in-balance note; **Add as entry** asked which account paid it and posted one manual entry (Market 12,000), and the database row, the balance (188,000) and the Added tab all agreed; **Dismiss** posted nothing; an incoming item (Salary part 50,000) became income; after all adds the balance was 235,000 = 200,000 - 12,000 - 3,000 + 50,000 and the Overview showed income 50,000 and spent 15,000, matching the database; once nothing is waiting the Plan card disappears.
**Findings (both fixed the same day, with widget tests):** (1) pulling down on the Plan tab did not refresh the detected card, so new items showed only after restarting the app; (2) offline, **Add as entry** did nothing at all (the accounts list failed with an unhandled error) and, after reconnecting, kept failing because the failed list stayed cached. It now says "Your accounts could not be loaded. Check your connection and try again." and works again once back online. The same pattern in the AI Manager's "Choose another" (categories list) got the same fix. Re-run on the device: both behave correctly. Not tested: the flag turned on from a real operator console, and the Android SMS reader (not built). The local flag was set back to off afterwards.

## Release-blocking checks (TDS section 15)
| # | Check | Status | Evidence |
|---|---|---|---|
| 1 | User A cannot read or write user B's data, in tables or functions | Automated | `016_security_audit` (every table, every user-owned feature seeded), each feature's pgTAP refusals, integration tests |
| 2 | A transfer creates both entries or neither, under concurrency | Automated | `concurrency.sh`, transfer pgTAP |
| 3 | CSV, webhook and offline replays never double post | Automated for CSV and offline/operation-id replays; **webhook intake does not exist yet** | `007_csv_import`, `concurrency.sh`, load check duplicate query |
| 4 | Pending SMS cannot affect balances | Database side built (migration 024, flag off): a pending detected item is in its own table; balance, budget, report, reconciliation preview, weekly review, entries and reminders are identical before and after pending items arrive; only confirming posts one ordinary manual entry; the ledger still rejects `sms` as a source. The phone side (reading SMS) is not built | pgTAP `019_detected_transactions.test.sql` (56 checks, mutation-checked); re-test with the Android reader |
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
6. **Push delivery to a real phone** (database, sender logic and app switch are tested; Firebase and the hosted scheduler are not set up, see `PUSH.md`), **model layer** (logic and validator tested with a fake provider; never run against OpenAI), **SMS detection** (database side only), **provider integrations**: not built; each needs its own acceptance gate listed in `ACTION_PLAN.md`.
7. **External security review** (`SECURITY.md`).
8. **Store readiness**: listing, privacy policy and data safety form, content rating, signing keys, release track, support contact.
