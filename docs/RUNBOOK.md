# FinPilot incident and operations runbook

For whoever is on call. FinPilot is a personal-finance app: the worst failures are **wrong money figures**, **one person seeing another's data**, and **lost data**. Treat those three as severity 1. Status 2026-12-03: written from the design and local drills; not yet exercised against a hosted project, and no one is formally on call.

## First ten minutes (any incident)
1. **Write down the time and what was reported** (who, what screen, what they saw). Do not fix first.
2. **Decide severity.** Sev 1: data exposed to the wrong person, balances wrong, data lost, database unreachable. Sev 2: a feature broken, reminders not arriving. Sev 3: cosmetic.
3. **Stop the bleeding without destroying evidence:** do not delete rows or rerun migrations to "see if it helps". Take a backup first (below).
4. **One person owns the incident** and keeps the timeline in a file.

## Playbooks
### Someone saw another person's data (isolation failure)
1. Reproduce with two test accounts. Run the audit locally: `npx supabase test db supabase/tests/database/016_security_audit.test.sql`. A failure names the table or function.
2. Contain: revoke the exposed function or privilege on the hosted database (`revoke execute on function … from authenticated;` or `alter table … disable`/tighten the policy) as a hotfix migration, applied to production first and committed after.
3. Find who could have seen what: `audit_logs` records actions by actor; the API logs show calls. Record the window.
4. Notify affected people and the privacy owner; legal obligations depend on the jurisdiction (Rwanda's data protection law applies to a Rwanda-first product, confirm with counsel).
5. Add a test that fails for this case before closing.

### Balances or reports look wrong
1. Pick one account. Recompute from the ledger: opening balance plus income, interest, transfers in and refunds, minus expenses, fees and transfers out, plus reconciliation adjustments (see `DATABASE.md`). Compare with `get_account_balance`.
2. If the ledger itself is wrong, **never edit entries**. Correct with a reversal or a reconciliation adjustment so history stays honest.
3. If the function is wrong, fix with a migration plus a test that reproduces it, then check every account of affected people.
4. Check for double posting: `select idempotency_key, count(*) from transactions group by 1 having count(*) > 1;` must return nothing.

### Data lost or database damaged: restore
1. Stop writes if you can (maintenance flag in the app, or revoke `authenticated` execute on the posting functions briefly).
2. **Take a backup of the damaged state first.**
3. Choose the restore point (Supabase point-in-time recovery if enabled on the plan; otherwise the latest daily backup).
4. Restore to a **new** project or database, run `scripts/backup-restore-drill.sh`-style checks (row counts per table, recomputed balances, RLS on), compare with what people report, then switch the app's URL or promote.
5. Entries made after the restore point are lost from the database: people may have them on their phones in the offline queue; ask them to open the app online so queued operations replay (they are idempotent and cannot double post).
6. Write down the recovery time and the data window lost.

### Rehearsal: run the drill before every release
```
bash scripts/backup-restore-drill.sh      # backup, restore into a scratch database, compare, check protection
bash supabase/tests/concurrency.sh        # replays and transfers under concurrency (needs DATABASE_URL, psql)
bash scripts/load-check.sh                # CLIENTS=20 SECONDS_RUN=15, compare latencies with the last release
```
The drill proves the dump and restore path on the local stack. It does not prove the hosted project's backups exist or restore. **Do that once on the hosted project before launch** (download a backup or use point-in-time recovery to a new project) and record the date and duration here: **done 2026-12-07** from a dump of the hosted project (`scripts/backup-hosted.ps1`: schema, data of public, data of auth). Restored into a scratch database in about 7 seconds: 27 tables, all with row level security, the ledger functions present, and the row count of every table equal to the hosted project (categories 18, feature_flags 1, profiles 1, the rest 0). Only platform-managed parts were skipped by the restore (extensions, vault, realtime publication). Hosted backups are a daily local dump (Free plan has none); to restore for real, run the schema file and then the data file into a new database or project.

### Reminders or scheduled jobs not running
- Reminders are created when the app opens or refreshes (`generate_my_notifications`); there is no push yet. If people say reminders are missing, check the person's preferences and quiet hours first.
- The 30-day deletion purge needs `pg_cron` (`DATABASE.md`). If it is not scheduled, deleted accounts stay in the database beyond 30 days: check `select * from cron.job;` and run `select public.purge_deleted_accounts();` as the service role.

### Push messages not arriving or arriving wrongly
- First check the reminder exists in the inbox: push is only a copy. If it does not, the problem is reminder generation, not push.
- `select status, count(*) from push_deliveries group by 1;` many `failed` or `claimed` means the sender or FCM is failing; `last_error` says which FCM status (never contains tokens). Check the function logs and that `FCM_SERVICE_ACCOUNT` is valid.
- A reminder reaching the wrong person is Sev 1: disable the sender (unschedule it or revoke execute on `claim_push_deliveries` from `service_role`), then follow the isolation playbook.
- To stop all pushes immediately: `update device_tokens set disabled_at = now();`

### Auth problems (cannot sign in, codes not arriving)
Check Supabase Auth logs and the email/SMS provider status first; do not weaken rate limits to "fix" it. Tell people the data is safe; the ledger is unaffected by auth outages.

## Observability: what to watch
Nothing is wired to a dashboard yet. When the hosted project exists, set these up in Supabase (Logs and Reports) and record the links here:
| Signal | Why | Alert when |
|---|---|---|
| API error rate by function (`4xx`/`5xx` of `rpc/*`) | broken release, abuse | 5xx above 1% for 10 minutes |
| Database CPU, connections, disk | capacity | above 80% for 15 minutes |
| Auth failures and signups per hour | abuse, outage | spike above normal |
| Failed posting calls (`IDEMPOTENCY_KEY_REUSED`, `INSUFFICIENT_BALANCE`, `NOT_AUTHENTICATED`) | client bugs and attacks | sudden growth |
| Duplicate idempotency keys query (above) | double posting | any row |
| Backup age | recoverability | no backup in 26 hours |
| Purge job last run | deletion promise | not run in 36 hours |
Error reporting in the app (crash reports) is not set up; choose a provider and check what it collects, since screens show financial figures.

## Release checklist
1. `supabase test db` all pass, including `016_security_audit`.
2. `concurrency.sh`, `backup-restore-drill.sh`, `load-check.sh` pass; latencies not worse.
3. `flutter analyze`, `flutter test`, integration tests pass.
4. Migrations apply to a fresh database and to a copy of production.
5. Hosted settings in `SECURITY.md` checked.
6. Rollback plan: migrations are forward-only; a bad one is fixed by a new migration. Keep the previous app build available.

## Contacts
_To fill in before launch:_ on-call owner, backup owner, privacy owner, Supabase support plan and contact, store-listing owner.
