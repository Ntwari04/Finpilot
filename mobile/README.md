# FinPilot mobile

Flutter app (Android-first, iOS-compatible architecture). Phases 1 to 3: sign-up, sign-in, password reset, onboarding, settings with sign-out and account deletion, accounts, transactions, transfers, reversals, balances, balance checks (reconciliation), CSV statement import and an offline queue. Phase 4 adds budgets, recurring bills and income, savings goals and debts. Phase 5 so far has in-app reminders, the Overview dashboard and reports (push delivery comes later); Phase 6 has begun with AI category suggestions and the approval centre.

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

Unit and widget tests use in-memory fakes and need nothing running. The integration tests drive the real Supabase repositories against a running local stack and skip themselves unless given its address:

```powershell
npx supabase@latest start
npx supabase@latest status -o env   # note API_URL and PUBLISHABLE_KEY
flutter test test/integration --dart-define=SUPABASE_URL=<API_URL> --dart-define=SUPABASE_ANON_KEY=<PUBLISHABLE_KEY>
```

They sign up fresh users each run (unique emails) and leave them in the local database.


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
    dashboard/   home shell (Overview, Accounts, Activity, Plan tabs)
    accounts/    list, add, detail (balance, history), archive
    transactions/ activity list (keyset paging), add transaction, transfer, reverse
    reconciliation/ check balance (enter, review, confirm), balance-check history
    budgets/     Plan tab: monthly budget, allocations, planning with expected income
    bills/       recurring bills and regular income: schedules, due dates, recording payments
    goals/       savings goals: targets, money set aside, history, archive
    debts/       debts: balances, payments split into principal, interest and fees, archive
    notifications/ reminders inbox and settings
    push/       push switch, device registration (real Firebase client not added yet, see docs/PUSH.md)
    imports/     CSV parsing and column mapping (pure, tested), import flow, import history
    outbox/      offline queue: item model, engine (retry/backoff/classification), encrypted store, screens
    settings/    sign out, delete account, pending-deletion banner
test/         unit, widget and whole-app flow tests against in-memory fakes
```

Screens depend on repository interfaces, never on Supabase directly; `main()` wires the real implementations and tests wire fakes.

## Decisions worth knowing

- **Session tokens** are stored in the platform keystore (`flutter_secure_storage`), not SharedPreferences.
- **Android**: `minSdk 24`, `allowBackup=false`, `INTERNET` permission, cleartext HTTP only in the debug manifest (for the local emulator). No SMS permission is requested; SMS detection is a later, opt-in, policy-gated feature.
- **Account deletion** calls the database lifecycle in migration 008: read-only for 30 days, cancellable, then permanently deleted.
- **Balances and signs come from the database** (`account_balances`, `ledger_entries`). The app never adds up transactions itself.
- **Every write carries an operation id** (a UUID made once per form). A retry after a dropped connection re-sends the same id, so the server returns the original result instead of posting twice. If the server reports the id was used for different details, the form warns and switches to a new id.
- **Overdrafts are allowed and flagged** (text "Overdrawn" plus colour), never blocked; the transfer form warns before it happens.
- **History is never edited.** "Reverse this entry" adds a linked reversal (reason required). A transfer is reversed as a whole (both sides together); a single leg is never offered for reversal.
- **Read-only while deletion is pending:** add and reverse buttons are disabled (the database also refuses).
- **Balance checks never change the ledger unseen.** "Check balance" is three steps: enter the balance you can see (a minus sign is allowed for overdrawn accounts), review the comparison (FinPilot's balance, yours, the difference, in words: the adjustment is recorded on its own and is not income or spending), then confirm. The confirmation carries the balance that was shown; if the account changed in between, the database refuses (`BALANCE_CHANGED`), nothing is recorded, and the screen shows a refreshed comparison to review again. A retry after a dropped connection reuses the same operation id, so a check is recorded once. A matching balance can be recorded as a check with no adjustment. The history lists every check with its source, reference and what FinPilot had calculated. Only "checked by you" is offered today; statement and provider sources arrive later, and SMS is never accepted.
- **CSV import is review-first.** "Import statement" is four steps: choose the file, say which column is which (guessed from the headers and sample values; every choice can be changed), review exactly what would happen (rows ready, rows already in the account, rows that cannot be imported, money in and out), confirm. The review is a server dry run, so nothing is written until the confirmation. Rows already in the account are skipped and listed, never imported twice (a re-imported file or an overlapping statement is safe; two genuinely identical rows in one file both import). Rows that cannot be read are listed with their line number and reason, and are only skipped if the person ticks that they understand; otherwise the import button stays disabled. A retry after a dropped connection reuses the same operation id, so a file is imported once.
- **Amounts are never guessed.** Whole francs only; thousands separators (comma or space), minus sign, brackets, trailing minus and an RWF prefix are understood; `1,500.00` is accepted but real decimals are refused, and so are formats that mean different amounts in different countries (`1.000` could be one or one thousand), because a wrong guess would be a thousand-fold error. Dates are checked against the real calendar (no 31 February), the chosen day/month order, and the range 2000 to tomorrow.
- **File limits:** UTF-8 text only (the app says how to re-save a spreadsheet as "CSV UTF-8"), 2 MB, 2,000 rows. Comma, semicolon and tab files are detected. A header row is optional.
- **Import history** lists each file with how many rows were imported and how many were already there. Rows the app could not read are shown on the review and result screens but are not sent to the server, so they are not counted in the history.
- **Offline queue.** Adding a transaction or making a transfer works without a connection: if the phone is offline (or the request fails or times out after 20 s) the entry is saved on the phone and sent automatically later. Reversals, imports, balance checks and creating accounts still need a connection, and say so.
  - *Same id, so never twice.* The entry is saved under the operation id the form already used, so if the first request actually reached the server, sending it again later is recognised and recorded once. An entry is removed from the phone only after the server accepted it.
  - *States.* **Waiting** (retries on its own: after 5 s, 10 s, 20 s ... doubling up to 15 minutes, at most 8 tries), **Sending**, **Could not be sent** (gave up after 8 tries; the person retries), **Needs your attention** (the server refused it: archived account, invalid details, read-only account ...; it is never retried by itself, never edited and never dropped; the person retries or deletes it). A refused entry does not block the ones after it. Sent entries disappear.
  - *When it sends.* In order, one at a time, when the app opens, every 15 seconds while something is due, when the connection returns, and on "Send all now" / "Retry now". **It only syncs while the app is open**: there is no background service, so entries saved offline wait until the app is next opened.
  - *What the person sees.* A banner (overview and accounts) says how many entries are waiting and that balances do not include them; the activity list shows them first under "Not sent yet"; a "Waiting to be sent" screen lists each one with what is happening and the actions. Balances always come from the server.
  - *Storage.* One AES-256-GCM encrypted file in the app's private folder; the key lives in the platform keystore (not beside the file). Writes are atomic (temporary file, then replace) and serialised, always writing the latest state. A file that cannot be read (damaged, tampered with, key lost) is set aside as `outbox.corrupt.*` and the person is warned that entries may be lost; it is never silently treated as empty.
  - *Whose entries.* Only the signed-in user's entries are ever shown or sent; another user's are deleted at load. Signing out with unsent entries asks first and, if confirmed, deletes them from the phone (they would otherwise be visible to the next person); with nothing waiting it signs out immediately. Android backup is off, so the file is not copied to the cloud.
  - *While account deletion is pending* nothing can be sent (the server refuses; the entries become "needs your attention") but they can still be deleted.
- **Not yet done**: category assignment during import, fee/interest/refund detection, offline queue, category management, background sync (the queue only syncs while the app is open), queueing for reversals/imports/account creation, localisation (strings are inline English) and password-reset deep-link handling.
- **The Plan tab is zero-based and the database does the arithmetic.** Each month shows what has been received, what is assigned to categories and what is left; an over-assigned month says so in words ("Over-assigned by"). Categories show spent against assigned with "left" or "over" in text as well as colour. Spending in a category with no money assigned, and uncategorised spending, are listed separately so nothing disappears.
- **Planning with expected income is a forecast.** The dialog says so, the plan keeps showing real received income (zero if none), and "Use received income instead" goes back. The server refuses assigning more than is available and the dialog tells the person the limit beforehand.
- **Entries can be re-categorised** from the entry sheet ("Change category"); only categories of the right kind are offered, transfers and reversals have none, and the change is recorded as history rather than an edit.
- **Bills are expectations until a payment is recorded.** The Plan tab links to "Bills and regular income", which groups due dates as Overdue, Coming up, Paid or skipped, and lists the schedules. Overdue is said in words ("3 days overdue"), not only in colour. A due date opens a sheet with what is expected, paid and still to pay; "Record payment" (or "Record money received" for income) creates an ordinary entry in Activity, in the bill's category, from the usual account if one is set. A smaller amount can be entered and the rest recorded later. A payment is online only (it is not held in the offline queue); the form keeps its operation id when a save fails, so a retry is recorded once.
- **Savings goals are plans, not money movements.** The Plan tab links to "Savings goals" with a one-line summary. Each goal shows a progress bar with the percentage in words as well as colour (never 100% until the target is reached), the target date in words ("Target 3 Mar 2027, 90 days left. About RWF 101,459 a month.", "Target date passed", "Goal reached"), and a history. "Set money aside" and "Take money out" say plainly that no balance changes; a contribution can optionally be based on a recent transfer so it is not counted twice. Taking out more than is saved is refused. Archived goals sit in their own section and can be brought back. Contributions are online only; the dialog keeps its operation id when a save fails, so a retry is recorded once.
- **A debt payment is an expense, split three ways.** The Plan tab links to "Debts" with what is still owed. Each debt shows how much is paid off (in words as well as the bar), the balance, and when the next payment is due ("Next payment 5 Feb 2027, due in 12 days. Minimum RWF 30,000." or "Paid off"). "Record payment" asks which account it came from and how much reduces the debt, how much was interest and how much was fees, with the total shown; only the first part lowers what is owed. Paying more principal than is owed is refused before anything is sent. Payments are online only; the dialog keeps its operation id when a save fails, so a retry is recorded once. Interest is not added automatically.
- **Reminders are records, with a bell.** The home screen's bell shows how many are unread (also in its spoken label). "Reminders" lists bills coming up or overdue, debt payments and savings-goal dates; unread ones are bold and say "Unread" in words; opening one marks it read and goes to the bill, debt or goal. When the app opens or refreshes it asks the database to create any that have become due (safe to repeat); if that fails the existing inbox is still shown. "Reminder settings" (also in Settings) chooses which kinds, 0 to 14 days ahead, and quiet hours. Push messages are not built yet; quiet hours already decide when they may be sent.
- **The Overview is assembled from tested figures, never recalculated.** Under the total balance: "This month" (income received, spent, and "Received less spent" or "Spent more than received" in words, with a warning if the plan assigns more than is available), "Coming up" (overdue and next-14-days bills, expected income and debt payments, soonest first, at most five, with "3 days overdue" / "due tomorrow" wording; a bill opens the bills, a debt opens the debt), and a summary of goals, debts and unread reminders that appears only when there is something to show. Each card loads separately and has its own retry; if only one of bills or debts fails the other still shows with a note. Pulling down refreshes all of them. The cards appear once there is at least one account.
- **Reports show database figures and the entries behind them.** The Reports screen (Plan tab, or "See where it went" on the Overview) has month arrows, a summary (income received, spent, the difference in words, and "You spent RWF X more/less than the month before"), "Where the money went" and "Where it came from" (each category with its share and number of entries, uncategorised shown as such), and the last six months. Tapping a line lists the entries that make it up, which add up to the figure shown; a refund or reversal appears as money taken off, and tapping an entry opens its account. A drill-down loads up to 200 entries and says when there are more. The trend loads separately, so it failing never hides the report.
- **The AI Manager only suggests.** The AI Manager screen (Plan tab) says so in plain words, has "Look for suggestions", and lists suggestions under To review, Approved and Dismissed. Each shows the entry, the suggested category, a confidence in words ("Fairly sure (75%)", never a promise), the reason and how many earlier entries it is based on. "Put in X" approves, "Choose another" approves with a category the person picks (only categories of the same kind), "Dismiss" changes nothing. A suggestion that no longer applies can only be dismissed. Nothing is decided without a tap, and during the deletion grace period every button is off.
- **The weekly review separates fact from forecast.** From the AI Manager, the Weekly review shows the latest finished week (arrows move to earlier weeks, and never past the latest finished one). Each sentence comes from the database and is tagged Recorded (it is in your accounts), Forecast (scheduled or expected, not money received or paid), Check (something that may be a mistake, such as the same expense entered twice) or Limited data (for example few entries were recorded, so the review may be incomplete), and says how many entries, bills, debts or categories it is based on. Limits come first, then what happened, what is worth checking, and what is coming up; some findings link to the suggestions, bills, debts or reports. It only reads.
- **Schedules can be changed without rewriting history.** Editing says that only due dates still ahead change. Pause and Resume are one tap; Cancel asks first and says it is final. A due date that has a payment cannot be skipped, and a payment is undone by reversing its entry in Activity.
- **What the schedules expect this month** appears on the Plan tab as a forecast ("not money received") and as a one-tap suggestion in the planning dialog; it never changes received income.

## Building against the hosted project
Put the project URL and the **publishable** key in `mobile/hosted.defines.json` (git-ignored; never a service-role or secret key, the app refuses to start with one):
```json
{ "SUPABASE_URL": "https://<ref>.supabase.co", "SUPABASE_ANON_KEY": "sb_publishable_...", "SIGNUP_OPEN": false }
```
`SIGNUP_OPEN` (default true) only hides "Create an account" on the sign-in screen; use `false` when sign-up is closed on the project. The server decides who can sign up.
then `flutter build apk --release --dart-define-from-file=hosted.defines.json` (or `flutter run --dart-define-from-file=hosted.defines.json`). Release signing is not set up yet (see `docs/HOSTED_SETUP.md`).

## iOS

There is no Mac: iOS builds run on Codemagic from `codemagic.yaml` at the repository root. Connect the repository at
codemagic.io, then start **iOS compile check (unsigned)** by hand. It needs no Apple account or secrets and only proves
that the project compiles. **iOS TestFlight** signs a real build and uploads it; set up the accounts first, see
`docs/TESTFLIGHT.md`. Without a paid Apple account,
**iOS unsigned IPA** plus sideloading works for personal testing, see `docs/SIDELOAD.md`.

The app icon for both platforms is drawn by `tool/make_icons.py` (needs Pillow).

