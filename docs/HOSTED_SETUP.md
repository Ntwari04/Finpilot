# Hosted Supabase setup

Do these in order. Each step ends with a check; do not move on until it passes. Steps marked **you** need your own login, secrets or the dashboard; steps marked **me** I can do once you tell me the previous step is done. Never paste a password, access token or key into chat: type it into your own terminal or the dashboard.

Status 2026-12-04: steps 1 to 3 done. Project `Finpilot` (ref `ybtvlwirsqbswirmtffz`, region eu-central-1) created, linked, and migrations 001 to 024 applied. Checked read-only on the hosted database and compared with the local one: 24 migrations recorded, 27 public tables all with row level security, `sms_detection` flag false, 0 functions callable by signed-out users, 0 trigger functions callable by signed-in users, and the 53 functions callable by signed-in users have the same name checksum as local. Not done: steps 4 to 8 (dashboard settings, backups, purge schedule, app configuration, restore drill). The pgTAP suite itself cannot run on the hosted project; these catalog checks are the substitute.

Note on the CLI (version 5.x): `db push` and `db query` default to the local stack; pass `--remote`. In an agent run, changing commands need `--yes` (only after you have asked for them) and read-only queries use `--read-only`.

## 1. Create the project (you)
1. supabase.com, New project. Name `finpilot`. Pick the region closest to Rwanda (for example `eu-central` or `eu-west`; there is no African region). Choose a strong database password and keep it in your password manager. Plan: Pro or above if you want daily backups and point-in-time recovery (Free has neither).
2. Note the **project reference** (the short id in the dashboard URL). It is not secret.
3. Check: the project dashboard opens and shows "Healthy".

## 2. Link your computer (you)
In a terminal in the repository folder:
```powershell
npx supabase login
npx supabase link --project-ref <your-project-ref>
```
`login` opens a browser; the token stays on your machine. `link` asks for the database password.
Check: `npx supabase projects list` shows the project marked as linked.

## 3. Apply the migrations (you run, me watching)
First look at what would be applied:
```powershell
npx supabase db push --dry-run
```
Expect exactly `001` to `024`, in order, on an empty database. Then:
```powershell
npx supabase db push
```
Check (SQL editor in the dashboard):
```sql
select count(*) from supabase_migrations.schema_migrations;               -- 24
select name, enabled from public.feature_flags;                           -- sms_detection | false
select count(*) from pg_tables where schemaname = 'public' and not rowsecurity;  -- 0
```
`sms_detection` must stay `false` on a new project until the operator decides to turn it on.

**Changed 2026-12-31:** on this project it is now `true`, at the owner's request, for message capture
(migration 025 applied, `receive-message` deployed). See docs/MESSAGE_CAPTURE.md.

## 4. Auth settings (you, dashboard: Authentication)
These live in the dashboard, not in migrations. Record the value you set in the table at the end.
- **Email confirmation: on.** The local config has it off for tests; the hosted project should require it.
- **Site URL and redirect URLs:** set the real app link once there is one; remove `localhost` entries.
- **Password rules:** minimum 8 characters or more; turn on **leaked-password protection** (Pro plan).
- **Rate limits:** keep the defaults or lower them; never raise them to "fix" a problem.
- **CAPTCHA** on sign-up and sign-in (Turnstile or hCaptcha): decide before launch.
- **JWT expiry:** 3600 seconds (the default) is fine.
- **Email sending:** the built-in sender is for testing only and is heavily limited. Set up your own SMTP (for example Resend, Postmark) before real users.

## 5. Database settings (you, dashboard: Database / Settings)
- **Backups:** confirm daily backups are listed. For point-in-time recovery turn on the add-on.
- **Network restrictions:** if only the dashboard and Edge Functions need direct database access, restrict it.
- **Extensions:** enable `pg_cron` and `pg_net` (Database, Extensions).

## 6. Schedule the deletion purge (me, after step 5)
I give you one SQL block to paste in the SQL editor:
```sql
select cron.schedule('finpilot-purge-deleted-accounts', '0 2 * * *', 'select public.purge_deleted_accounts()');
```
Check: `select jobname, schedule from cron.job;` lists it, and after the first night `select * from cron.job_run_details order by start_time desc limit 5;` shows a success.

## 7. Point the app at the project (you give me two values)
Dashboard, Project settings, API: the **Project URL** and the **publishable (anon) key**. Both are meant to be public in the app. Do **not** send the `service_role` key or the database password to me or anyone.
I then add a release build configuration that uses them through `--dart-define`, so no key is stored in the repository.

## 8. Restore drill on the hosted project (you, once before launch)
Download a backup (or restore to a new project with PITR), check that the row counts and balances match, and record the date and how long it took in `RUNBOOK.md`.

## 9. Then
- Push delivery: `PUSH.md` steps 1 to 5.
- Model layer: `supabase secrets set OPENAI_API_KEY=...` and `supabase functions deploy review-model`.

## What I check after you finish step 3
Run the same checks the local audit does, from the SQL editor, and compare: every table has row level security, `anon` has no table or function rights, the list of functions callable by signed-in users equals the allowlist in `supabase/tests/database/016_security_audit.test.sql`. I will give you the queries; you paste the results back (no secrets in them).

## Record of settings (fill in)
| Setting | Value | Date |
|---|---|---|
| Region | eu-central-1 | 2026-12-04 |
| Plan | Free (no backups, no leaked-password protection) | 2026-12-04 |
| Email confirmation | On (already the project default; verified) | 2026-12-04 |
| Leaked-password protection | Unavailable on Free | 2026-12-04 |
| CAPTCHA | Off for now; decide before public launch | 2026-12-04 |
| SMTP provider | None yet (built-in sender, heavily limited) | 2026-12-04 |
| Backups / PITR | Not available on Free. Daily local dump with `scripts/backup-hosted.ps1` to `%USERPROFILE%inpilot-backups` (keeps 14); first dump and restore drill passed 2026-12-07. Move to Pro before real money | 2026-12-07 |
| Push sender job | `finpilot-send-push` every 5 minutes (`pg_cron` + `pg_net`, secret in Vault); first run succeeded 2026-12-04 | 2026-12-04 |
| Purge job scheduled | Yes: `finpilot-purge-deleted-accounts`, 02:00 UTC daily, active (first run result still to check in `cron.job_run_details`) | 2026-12-04 |
| Restore drill (duration) | About 7 seconds, row counts equal to hosted, 2026-12-07 | 2026-12-07 |

Personal-use decisions 2026-12-07: public sign-up is switched off (dashboard, Authentication, Sign In / Providers; checked from outside: the signup call returns 422 `signup_disabled`). The one account was created by hand in Authentication, Users, with Auto Confirm on, so no email service is needed for now. The dashboard shows exactly one user. The first account was deleted and recreated the same day after a password mix-up (the dashboard cannot set a password, and recovery email is not usable until a real Site URL and SMTP exist). Sign-in with the new account was confirmed on the Android emulator with the hosted release build (`--dart-define-from-file=hosted.defines.json`, which also sets `SIGNUP_OPEN=false` to hide Create an account). If you ever open sign-up again, set up SMTP first.

2026-12-31, at the owner's request: public sign-up is **on** and **Confirm email is off** (checked from outside: `/auth/v1/settings` shows sign-up enabled and auto-confirm). Anyone with the app can make an account; Row Level Security keeps each person's records private; addresses are not verified and password reset does not work until a real Site URL and SMTP exist. Set those up, turn Confirm email back on and consider CAPTCHA before sharing the app widely. The builds no longer set `SIGNUP_OPEN=false`.

Other values set on 2026-12-04: minimum password length 10 (was 6); Site URL `https://finpilot.example` (placeholder, was `http://localhost:3000`); no redirect URLs; `pg_cron` and `pg_net` enabled; rate limits left at the defaults.

## App configuration (done 2026-12-04)
Project URL `https://ybtvlwirsqbswirmtffz.supabase.co` and the publishable key are kept in `mobile/hosted.defines.json` (git-ignored) and used with `--dart-define-from-file`; see `mobile/README.md`. Checked from outside with the publishable key: the key is accepted, sign-up requires email confirmation, only email sign-in is enabled, and a signed-out caller is refused (`permission denied`) on a table read and on a function call. Not done: a full sign-up and sign-in on the hosted project (confirmation emails need SMTP set up first), and a release build (needs a signing key).
