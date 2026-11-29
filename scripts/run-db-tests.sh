#!/usr/bin/env bash
# Local DB test runner that does NOT need the Supabase CLI or network package installs:
# Docker + stock postgres:15 + a minimal auth stub + a tiny pgTAP-compatible shim.
# CI uses the real Supabase stack with real pgTAP (`supabase test db`). Use this for a quick local loop.
# Usage: scripts/run-db-tests.sh   (Docker running; Git Bash / WSL / Linux / macOS)
set -euo pipefail
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")/.."

NAME=finpilot-localtest
docker rm -f "$NAME" >/dev/null 2>&1 || true
docker run -d --name "$NAME" -e POSTGRES_PASSWORD=test postgres:15 >/dev/null
trap 'docker rm -f "$NAME" >/dev/null 2>&1 || true' EXIT
until docker exec "$NAME" pg_isready -U postgres >/dev/null 2>&1; do sleep 1; done
sleep 3

docker cp scripts "$NAME":/scripts
docker cp supabase "$NAME":/supabase
psql_in() { docker exec "$NAME" psql -U postgres -v ON_ERROR_STOP=1 -q "$@"; }

psql_in -f /scripts/local-supabase-stub.sql
psql_in -f /scripts/pgtap-shim.sql
for f in supabase/migrations/*.sql; do
  if ! mig_out="$(psql_in -f "/$f" 2>&1)"; then
    echo "MIGRATION FAILED: $f"; echo "$mig_out" | grep -v NOTICE; exit 1
  fi
done

status=0
for f in supabase/tests/database/*.test.sql; do
  echo "== $f"
  # Real pgTAP is created by the test file itself; the shim is already installed, so drop that line locally.
  out="$(docker exec "$NAME" bash -c "grep -v 'create extension if not exists pgtap' /$f | psql -U postgres -X -A -t 2>&1")" || true
  echo "$out" | grep -E "^(not ok|#|ERROR|psql:)" | grep -v "transaction is aborted" | head -20 || true
  echo "   passed: $(echo "$out" | grep -c '^ok ')   failed: $(echo "$out" | grep -c '^not ok ')"
  if echo "$out" | grep -qE "^not ok |ERROR:|Looks like you failed"; then status=1; fi
done

docker cp supabase/tests/concurrency.sh "$NAME":/concurrency.sh
docker exec -e DATABASE_URL=postgresql://postgres@localhost/postgres "$NAME" bash /concurrency.sh || status=1

if [ "$status" -eq 0 ]; then echo "ALL DB TESTS PASSED"; else echo "DB TESTS FAILED"; exit 1; fi
