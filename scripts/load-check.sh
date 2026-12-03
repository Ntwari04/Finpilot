#!/usr/bin/env bash
# Local load check: many signed-in people posting entries and reading the dashboard/report at the same time.
# It measures the database functions (the part this app owns), not the network or the phone. The numbers are for
# spotting a regression against the last release, not a promise about the hosted plan; repeat it on the hosted
# project's staging copy before launch (see docs/RUNBOOK.md).
# Usage: CLIENTS=20 SECONDS_RUN=15 scripts/load-check.sh   (Docker running, local Supabase up)
set -euo pipefail
export MSYS_NO_PATHCONV=1
C="${DB_CONTAINER:-supabase_db_finpilot}"
CLIENTS="${CLIENTS:-20}"
DURATION="${SECONDS_RUN:-15}"

PREFIX="eeeeeeee-0000-0000-0000-"
psql_src() { docker exec -i "$C" psql -U postgres -d postgres -qAt -v ON_ERROR_STOP=1 "$@"; }
cleanup() { psql_src -c "delete from auth.users where id::text like '${PREFIX}%'" >/dev/null 2>&1 || true; }
trap cleanup EXIT
cleanup

echo "seeding $CLIENTS people with one account each and a month of history"
psql_src >/dev/null <<SQL
insert into auth.users (id) select ('${PREFIX}' || lpad(g::text, 12, '0'))::uuid from generate_series(1, $CLIENTS) g;
insert into public.financial_accounts (id, user_id, name, account_type, opening_balance)
  select ('ee100000-0000-0000-0000-' || lpad(g::text, 12, '0'))::uuid, ('${PREFIX}' || lpad(g::text, 12, '0'))::uuid, 'Load', 'bank', 1000000
    from generate_series(1, $CLIENTS) g;
SQL
put() { docker exec -i "$C" sh -c "sed -e 's/__CLIENTS__/$CLIENTS/g' -e 's/__PREFIX__/${PREFIX}/g' > /tmp/$1.sql"; }
put load_write <<'SQL'
\set n random(1, __CLIENTS__)
\set amt random(100, 5000)
\set op random(1, 2000000000)
select set_config('request.jwt.claim.sub', '__PREFIX__' || lpad(:n::text, 12, '0'), false) \gset
select set_config('request.jwt.claims', '{"sub":"__PREFIX__' || lpad(:n::text, 12, '0') || '"}', false) \gset
set role authenticated;
select public.post_transaction(('ee200000-0000-0000-0000-' || lpad(:op::text, 12, '0'))::uuid, ('ee100000-0000-0000-0000-' || lpad(:n::text, 12, '0'))::uuid, :amt, 'expense', 'Load', now());
reset role;
SQL
put load_read <<'SQL'
\set n random(1, __CLIENTS__)
select set_config('request.jwt.claim.sub', '__PREFIX__' || lpad(:n::text, 12, '0'), false) \gset
set role authenticated;
select public.get_account_balance(('ee100000-0000-0000-0000-' || lpad(:n::text, 12, '0'))::uuid);
select public.get_month_report(date_trunc('month', now())::date);
select count(*) from public.transactions;
reset role;
SQL

run() { # $1 label, $2 script, $3 clients
  echo "--- $1 ($3 clients, ${DURATION}s)"
  docker exec "$C" pgbench -U postgres -d postgres -n -f "/tmp/$2.sql" -c "$3" -j 2 -T "$DURATION" -r 2>&1 | tee -a /tmp/pgb_load.txt | grep -E "tps|latency average|failed"
}
run "writes: posting entries" load_write "$CLIENTS"
run "reads: balance, month report, list" load_read "$CLIENTS"

fails="$(grep -h "failed:" /tmp/pgb_load.txt | grep -v "failed: 0" || true)"
docker exec "$C" rm -f /tmp/load_write.sql /tmp/load_read.sql >/dev/null 2>&1 || true; rm -f /tmp/pgb_load.txt
[ -z "$fails" ] || { echo "FAIL: some transactions failed: $fails"; exit 1; }
posted="$(psql_src -c "select count(*) from public.transactions where user_id::text like '${PREFIX}%'")"
dups="$(psql_src -c "select count(*) from (select idempotency_key from public.transactions where user_id::text like '${PREFIX}%' group by 1 having count(*) > 1) d")"
[ "$dups" -eq 0 ] || { echo "FAIL: $dups operation ids were posted twice"; exit 1; }
neg="$(psql_src -c "select count(*) from public.transactions where user_id::text like '${PREFIX}%' and amount <= 0")"
[ "$neg" -eq 0 ] || { echo "FAIL: non-positive amounts stored"; exit 1; }
echo "posted $posted entries, none twice, none zero or negative"
echo "PASS: load check completed with no failed transactions (compare the latencies above with the last release)"
