# Push delivery

Status at 2026-12-03: **built and tested up to the Firebase boundary; not yet run against a real Firebase project or phone.** A push message is only a copy of an in-app reminder. The reminder record in the database is the source of truth; if push never arrives, the inbox is still right.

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
| Sender | `supabase/functions/send-push/` (`index.ts`, `fcm.ts`) | logic unit-tested with `node --test supabase/functions/send-push/fcm.test.ts` (message shape, error classification, RS256 JWT signature); **the HTTP calls are not run** |
| App: switch in Reminder settings, register/unregister, token refresh, sign-in sync, sign-out release | `mobile/lib/features/push/` | 14 widget tests, 3 integration tests |
| Real FCM client in the app | **not added** | needs your Firebase project |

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

## Acceptance (Phase 7 gate for push)
- A reminder created for a bill due in 2 days reaches a real phone within 10 minutes, shows only generic text, and opens the app.
- During quiet hours it does not arrive until they end.
- After sign-out, or after turning the switch off, no message arrives.
- A second person signing in on the same phone never receives the first person's reminders.
- Uninstalling the app causes the token to be disabled within one send (FCM `UNREGISTERED`).
- Failure of FCM leaves reminders intact in the inbox, and the failed deliveries are retried then abandoned.
