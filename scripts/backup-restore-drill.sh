#!/usr/bin/env bash
# Backup and restore drill: dump the database, restore it into a fresh scratch database, and prove the restored copy
# holds the same data (row counts for every public table, balances recomputed from the ledger) and is still protected
# (row level security on, the migrations' functions present). Run it before every release and after any change to
# how backups are taken. For the hosted project the same steps apply to a downloaded backup; see docs/RUNBOOK.md.
# Usage: DB_CONTAINER=supabase_db_finpilot scripts/backup-restore-drill.sh   (Docker running, local Supabase up)
set -euo pipefail
export MSYS_NO_PATHCONV=1
C="${DB_CONTAINER:-supabase_db_finpilot}"
SCRATCH=finpilot_drill
USER_ID="dddddddd-0000-0000-0000-0000000000d1"
psql_src() { docker exec -i "$C" psql -U postgres -d postgres -qAt -v ON_ERROR_STOP=1 "$@"; }
psql_dst() { docker exec -i "$C" psql -U postgres -d "$SCRATCH" -qAt -v ON_ERROR_STOP=1 "$@"; }
cleanup() { docker exec "$C" psql -U postgres -d postgres -qAt -c "drop database if exists $SCRATCH" >/dev/null 2>&1 || true
            docker exec "$C" rm -f /tmp/drill.dump >/dev/null 2>&1 || true
            psql_src -c "delete from auth.users where id = '$USER_ID'" >/dev/null 2>&1 || true; }
trap cleanup EXIT
fail() { echo "FAIL: $*"; exit 1; }

echo "1/5 seeding a throwaway person with a few entries"
psql_src >/dev/null <<SQL
delete from auth.users where id = '$USER_ID';
insert into auth.users (id) values ('$USER_ID');
insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('d3000000-0000-0000-0000-0000000000a1', '$USER_ID', 'Drill bank', 'bank', 100000),
  ('d3000000-0000-0000-0000-0000000000a2', '$USER_ID', 'Drill cash', 'cash', 0);
select set_config('request.jwt.claim.sub','$USER_ID',false), set_config('request.jwt.claims','{"sub":"$USER_ID"}',false);
set role authenticated;
select public.post_transaction('d4000000-0000-0000-0000-000000000001','d3000000-0000-0000-0000-0000000000a1',50000,'income','Drill pay',now());
select public.post_transaction('d4000000-0000-0000-0000-000000000002','d3000000-0000-0000-0000-0000000000a1',12000,'expense','Drill food',now());
select public.create_account_transfer('d4000000-0000-0000-0000-000000000003','d3000000-0000-0000-0000-0000000000a1','d3000000-0000-0000-0000-0000000000a2',7000,'Drill move',now());
SQL

fingerprint() { # row count per public table plus ledger-derived balance per account of the drill user
  "$1" <<'SQL'
select 'rows:' || relname || '=' || (xpath('/row/c/text()', query_to_xml(format('select count(*) as c from public.%I', relname), false, true, '')))[1]::text
  from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relkind = 'r' order by 1;
select 'balance:' || a.name || '=' || (a.opening_balance + coalesce(sum(case when t.transaction_type in ('income','interest','transfer_in','refund','adjustment_in') then t.amount else -t.amount end), 0))
  from public.financial_accounts a left join public.transactions t on t.account_id = a.id
 where a.user_id = 'dddddddd-0000-0000-0000-0000000000d1' group by a.id, a.name, a.opening_balance order by 1;
SQL
}
fingerprint psql_src > /tmp/drill_before.txt
grep -q 'balance:Drill bank=' /tmp/drill_before.txt || fail "fingerprint did not include the drill balances"

echo "2/5 taking the backup"
docker exec "$C" pg_dump -U postgres -d postgres -Fc -f /tmp/drill.dump
size="$(docker exec "$C" stat -c %s /tmp/drill.dump)"
[ "$size" -gt 10000 ] || fail "backup looks empty ($size bytes)"
echo "   backup size: $size bytes"

echo "3/5 restoring into a fresh scratch database"
docker exec "$C" psql -U postgres -d postgres -qAt -c "drop database if exists $SCRATCH" -c "create database $SCRATCH" >/dev/null
# The scratch copy gets a minimal auth stub (users table and uid()) because Supabase's own auth schema is managed by the platform;
# what is under test is FinPilot's schema and data.
psql_dst <<'SQL' >/dev/null
create schema auth;
create table auth.users (id uuid primary key);
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
create extension if not exists pgcrypto;
SQL
psql_src -c "copy (select id from auth.users) to stdout" | psql_dst -c "copy auth.users (id) from stdin"
docker exec "$C" pg_restore -U postgres -d "$SCRATCH" --no-owner --no-privileges --schema=public /tmp/drill.dump >/tmp/drill_restore.log 2>&1 || true
if grep -E "error:" /tmp/drill_restore.log | grep -viE "already exists|extension|publication" | head -3 | grep -q .; then
  grep -E "error:" /tmp/drill_restore.log | head -5; fail "restore reported errors"
fi

echo "4/5 comparing the restored copy with the original"
fingerprint psql_dst > /tmp/drill_after.txt
diff /tmp/drill_before.txt /tmp/drill_after.txt >/dev/null || { diff /tmp/drill_before.txt /tmp/drill_after.txt | head; fail "restored data differs from the original"; }
echo "   $(wc -l < /tmp/drill_after.txt) checks equal (rows per table and recomputed balances)"

echo "5/5 checking the restored copy is still protected"
[ "$(psql_dst -c "select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname='public' and c.relkind='r' and not c.relrowsecurity")" -eq 0 ] || fail "a restored table lost row level security"
[ "$(psql_dst -c "select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname in ('post_transaction','reconcile_account','create_account_transfer')")" -ge 3 ] || fail "ledger functions missing after restore"
rm -f /tmp/drill_before.txt /tmp/drill_after.txt /tmp/drill_restore.log
echo "PASS: backup and restore drill"
