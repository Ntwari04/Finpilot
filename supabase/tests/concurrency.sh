#!/usr/bin/env bash
# Concurrency check: many parallel replays of the same operation must produce exactly one posting.
# Usage: DATABASE_URL=postgresql://postgres:postgres@127.0.0.1:54322/postgres supabase/tests/concurrency.sh
# Needs psql. Uses its own throwaway user and deletes it at the end.
set -euo pipefail

: "${DATABASE_URL:?set DATABASE_URL}"
N="${N:-12}"
USER_ID="cccccccc-0000-0000-0000-0000000000c1"
ACC1="c3000000-0000-0000-0000-0000000000a1"
ACC2="c3000000-0000-0000-0000-0000000000a2"
TMP="$(mktemp -d)"
trap 'psql "$DATABASE_URL" -qAt -c "delete from auth.users where id = '"'$USER_ID'"'" >/dev/null 2>&1 || true; rm -rf "$TMP"' EXIT

psql "$DATABASE_URL" -qAt -v ON_ERROR_STOP=1 <<SQL >/dev/null
delete from auth.users where id = '$USER_ID';
insert into auth.users (id) values ('$USER_ID');
insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('$ACC1', '$USER_ID', 'C1', 'cash', 1000), ('$ACC2', '$USER_ID', 'C2', 'cash', 0);
SQL

as_user() {
  printf "select set_config('request.jwt.claim.sub','%s',false); select set_config('request.jwt.claims','{\"sub\":\"%s\"}',false); set role authenticated; %s" "$USER_ID" "$USER_ID" "$1"
}
run_parallel() { # $1 = label, $2 = sql
  for i in $(seq 1 "$N"); do
    ( psql "$DATABASE_URL" -qAt -c "$(as_user "$2")" 2>&1 | tail -1 > "$TMP/$1.$i" ) &
  done
  wait
}
fail() { echo "FAIL: $*"; exit 1; }

POST="select public.post_transaction('d0000000-0000-0000-0000-000000000001','$ACC1',777,'income','race','2026-11-01T00:00:00Z');"
run_parallel post "$POST"
[ "$(cat "$TMP"/post.* | sort -u | wc -l)" -eq 1 ] || fail "parallel postings returned different results: $(cat "$TMP"/post.* | sort -u)"
grep -qE '^[0-9a-f-]{36}$' "$TMP/post.1" || fail "posting returned an error: $(cat "$TMP/post.1")"
[ "$(psql "$DATABASE_URL" -qAt -c "select count(*) from public.transactions where idempotency_key='d0000000-0000-0000-0000-000000000001'")" -eq 1 ] || fail "duplicate postings"

XFER="select public.create_account_transfer('d1000000-0000-0000-0000-000000000001','$ACC1','$ACC2',5,'t','2026-11-01T00:00:00Z');"
run_parallel xfer "$XFER"
[ "$(cat "$TMP"/xfer.* | sort -u | wc -l)" -eq 1 ] || fail "parallel transfers returned different results"
[ "$(psql "$DATABASE_URL" -qAt -c "select count(*) from public.transactions where idempotency_key like 'd1000000-0000-0000-0000-000000000001:%'")" -eq 2 ] || fail "transfer did not create exactly two legs"

# Mixed load: distinct postings racing with a reconciliation on the same account must serialise.
for i in $(seq 1 "$N"); do
  ( psql "$DATABASE_URL" -qAt -c "$(as_user "select public.post_transaction('e0000000-0000-0000-0000-0000000000$(printf %02d "$i")','$ACC1',10,'income','p$i','2026-11-01T00:00:00Z');")" >/dev/null 2>"$TMP/mix.$i" ) &
done
( psql "$DATABASE_URL" -qAt -c "$(as_user "select public.reconcile_account('f0000000-0000-0000-0000-000000000001','$ACC1',5000,'user_verified');")" >/dev/null 2>"$TMP/rec" ) &
wait
cat "$TMP"/mix.* "$TMP/rec" | grep -i error && fail "errors during mixed load"
BAL="$(psql "$DATABASE_URL" -qAt -c "$(as_user "select public.get_account_balance('$ACC1');")" | tail -1)"
# Balance is either exactly the observed value (reconcile ran last) or observed + postings that landed after it.
[ "$BAL" -ge 5000 ] && [ $(( (BAL - 5000) % 10 )) -eq 0 ] || fail "balance $BAL not consistent with serialised execution"
RUN_DIFF="$(psql "$DATABASE_URL" -qAt -c "select calculated_balance + difference from public.reconciliation_runs where operation_id='f0000000-0000-0000-0000-000000000001'")"
[ "$RUN_DIFF" -eq 5000 ] || fail "reconciliation run is internally inconsistent ($RUN_DIFF)"

echo "PASS: concurrency checks ($N-way replays, transfers, mixed posting and reconciliation)"
