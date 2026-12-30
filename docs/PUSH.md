# Push delivery

Status at 2026-12-04: **the Firebase client is in the app and a real push has been delivered to an emulator through the real Firebase project (finpilot-cfc18), with the sender running locally against the local database.** `send-push` is deployed on the hosted project (2026-12-04, `--no-verify-jwt`; with no or a wrong secret it answers 403, with the right one 200) and scheduled every 5 minutes by `pg_cron` calling it through `pg_net`, the secret read from Supabase Vault (`send_push_secret`), not written in the job text; the first run at 14:45 UTC succeeded (200, nothing to send yet). Not yet done: a push from the hosted project to a phone (needs a hosted user with the app pointed at it, which needs email set up), and a test on a real phone. A push message is only a copy of an in-app reminder. The reminder record in the database is the source of truth; if push never arrives, the inbox is still right.

## How it works
```
phone (FCM token)  --register_device_token-->  device_tokens
scheduler (every 5 min) --> send-push Edge Function
      1. generate_all_notifications()       creates due reminders for everyone (idempotent)
      2. claim_push_deliveries(50)           reminders due to be pushed, one row per (reminder, phone)
      3. FCM HTTP v1 send                    one message per row
      4. complete_push_delivery(id, outcome) sent / failed / invalid_token
```
Rules enforced in the database (`022_push_delivery.sql`, `017_push_delivery.test.sql`, 47 checks):
- **Once per phone:** a delivery is unique per (reminder, phone); claiming uses `SKIP LOCKED`, so two senders never send the same one; a sender that dies mid-send is retried after 10 minutes.
- **Quiet hours:** nothing is claimed before the reminder's `push_after`. The reminder is still visible in the app.
- **Retries:** a failed send is retried after 5 minutes, up to 3 attempts, then given up.
- **Dead phones:** FCM `UNREGISTERED` disables the token; nothing more is sent to it.
- **Read, old or leaving:** reminders already read in the app, older than 24 hours, or belonging to someone who asked for deletion are not pushed.
- **Shared phones:** a token registered by another person moves to them, and anything unsent for the previous person on that phone is dropped. Sign-out removes the phone first.
- **No details on the lock screen:** the text is generic ("A bill is coming up" / "Open FinPilot to see the details."), fixed in `push_message()`. Names and amounts never leave the database in a push. Change this only on purpose.
- **Clients cannot read tokens or deliveries** and cannot run the sender functions (`service_role` only). A person has at most 10 phones.

## What exists
| Piece | Where | Verified |
|---|---|---|
| Tables, client and sender functions | `supabase/migrations/022_push_delivery.sql` | pgTAP, mutation-checked |
| Tapping a notification opens its bill, debt, goal or budget report | `mobile/lib/app/push_taps.dart` | widget tests; not yet tried on a device |
| Sender | `supabase/functions/send-push/` (`index.ts`, `fcm.ts`) | logic unit-tested with `node --test supabase/functions/send-push/fcm.test.ts` (message shape, error classification, RS256 JWT signature); **the HTTP calls are not run** |
| App: switch in Reminder settings, register/unregister, token refresh, sign-in sync, sign-out release | `mobile/lib/features/push/` | 14 widget tests, 3 integration tests |
| Real FCM client in the app | `mobile/lib/features/push/data/firebase_push_service.dart`, Gradle plugin, `POST_NOTIFICATIONS` permission | emulator, 2026-12-04: the Reminder settings switch appears, Android 13 permission prompt shows when the switch is turned on, a real FCM token (142 characters) registers; with the sender served locally, a bill due in 2 days produced `created 1, claimed 1, sent 1, failed 0` and the notification "A bill is coming up / Open FinPilot to see the details." arrived with the app in the background (no amounts or names). A message sent while the app is in the foreground is not shown as a system notification (the inbox shows it) |
| Firebase project and client config | project `finpilot-cfc18`, Android app `rw.finpilot.finpilot`; `mobile/android/app/google-services.json` is **git-ignored** (public repository; download it again from Project settings if missing) | FCM API V1 enabled |
| Secrets on the hosted Supabase project | `FCM_SERVICE_ACCOUNT`, `SEND_PUSH_SECRET` set 2026-12-04; the key file and secret live outside the repository in the user's home folder | not read back (names only) |
| `firebase_messaging` 17 note | the app uses `getToken`, `onTokenRefresh`, `deleteToken` (deprecated in 17 in favour of `register()` / `onRegistered`, which give installation IDs); the sender targets classic FCM tokens, so they stay until both are changed together | works today |

The app ships with `NoPushService`: the settings screen says "Push messages are not set up yet" instead of showing a switch that does nothing.

## What you need to do (in order)
1. **Create a Firebase project** (console.firebase.google.com). Add an Android app with package name `rw.finpilot.finpilot`. Download `google-services.json` into `mobile/android/app/` (do not commit it if the repository is public; it is not secret but it identifies the project).
2. **Service account for sending:** Project settings, Service accounts, generate a private key (JSON). This is a secret: it goes only into Supabase secrets, never into the repo or the app.
3. **Hosted Supabase project:** apply migrations, then
   ```
   supabase secrets set FCM_SERVICE_ACCOUNT="$(cat service-account.json)"
   supabase secrets set SEND_PUSH_SECRET="$(openssl rand -hex 32)"
   supabase functions deploy send-push --no-verify-jwt
   ```
4. **Schedule it** (`pg_cron` plus `pg_net`, or an external cron) to call the function every 5 minutes with the header `x-send-push-secret`. The same schedule fixes the open `pg_cron` item for the deletion purge in `SECURITY.md`.
5. **Tell me when 1 to 4 are done.** Then I add the Firebase client to the app: `firebase_core` and `firebase_messaging`, the Google services Gradle plugin, a `FirebasePushService` implementing `PushService` (permission on Android 13+, token, refresh, delete), a `reminders` notification channel, and the override in `main()`. Then test on a real phone: register, receive during the day, held during quiet hours, not received after sign-out, token rotation, app killed.

## iPhone (not built yet)
Status: the database (`device_tokens.platform` accepts `ios`), the app (`Platform.isIOS` picks `ios` when registering) and the sender (an `apns` block with priority 10 and the default sound, covered by a test) are ready. The `ios/` project compiles on Codemagic (unsigned). There is still no Firebase iOS configuration or Apple push key, and none of this has run on an iPhone. Signed installs go through Codemagic and TestFlight, see `IOS_MIGRATION_PLAN.md` (M6, M7); the Mac steps below are only needed if a Mac is ever used.

What you do (Apple side):
1. **Apple Developer account** (paid, about 99 US dollars a year; approval can take a day or two). A free account can install on your own phone, but the install expires after 7 days and push does not work.
2. **APNs key:** developer.apple.com, Certificates, Identifiers and Profiles, Keys, create a key with Apple Push Notifications service enabled, download the `.p8` file once (Apple shows it only once) and note the Key ID and Team ID. The `.p8` is a secret: keep it outside the repository.
3. **Firebase:** add an iOS app with bundle ID `rw.finpilot.finpilot`, download `GoogleService-Info.plist` (git-ignored like `google-services.json`), and upload the `.p8` under Project settings, Cloud Messaging, Apple app configuration.

What happens on a Mac:
1. `flutter create --platforms=ios .` inside `mobile/` (then revert any unrelated change to `pubspec.lock`), put `GoogleService-Info.plist` in `mobile/ios/Runner/`.
2. In Xcode: set the signing team, add the Push Notifications capability and Background Modes (Remote notifications).
3. `flutter build ios --dart-define-from-file=hosted.defines.json`, install on the phone with a cable, then run the Acceptance list below on the iPhone.

Known unknowns until a Mac builds it: Cocoapods or minimum iOS version changes needed by `firebase_messaging`, and whether APNs delivery behaves like the Android path proven on the emulator. The web build was tried and does not work (the offline queue uses device files), so a browser is not a route to an iPhone.

## Acceptance (Phase 7 gate for push)
- A reminder created for a bill due in 2 days reaches a real phone within 10 minutes, shows only generic text, and opens the app.
- During quiet hours it does not arrive until they end.
- After sign-out, or after turning the switch off, no message arrives.
- A second person signing in on the same phone never receives the first person's reminders.
- Uninstalling the app causes the token to be disabled within one send (FCM `UNREGISTERED`).
- Failure of FCM leaves reminders intact in the inbox, and the failed deliveries are retried then abandoned.
