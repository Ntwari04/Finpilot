# FinPilot Database Foundation — v1

This package implements the first database foundation for FinPilot:

- User profiles and RWF-only financial accounts
- System and user-defined categories
- An append-only posted transaction ledger
- Atomic transfers and transaction reversals
- Account balance calculation from the ledger
- Trusted-source reconciliation with auditable adjustment entries
- Row Level Security (RLS)
- Basic verification queries and seed categories

## Important scope boundary

This is the **foundation migration package**, not the complete FinPilot database. It deliberately does not yet implement budgets, recurring income, bills, debt repayment, savings goals, SMS ingestion, offline sync queues, provider connections, or AI tables. Those should be added after this ledger foundation has been reviewed and tested.

The package treats PostgreSQL as the authoritative store. It does not grant the mobile client direct write access to posted transactions. Financial writes go through narrowly scoped database functions.

## Prerequisites

- A Supabase project using PostgreSQL 15+
- Supabase CLI (recommended)
- A development project/database for first application
- Backups before applying to any database containing real data

## Apply

From the repository root:

```bash
supabase db push
```

Or apply the files in `migrations/` in ascending filename order using the Supabase migration workflow.

Do not manually re-run individual migration statements against a database where the migration has already been applied. Create a new migration for subsequent changes.

## Migration order

1. `001_core_schema.sql`
2. `002_ledger_functions.sql`
3. `003_reconciliation.sql`
4. `004_rls_indexes_and_permissions.sql`
5. `005_seed_system_categories.sql`
6. `006_hardening.sql` (immutability, anon lockdown, idempotency log, category FK, source-reference uniqueness)
7. `007_least_privilege_table_grants.sql` (removes default ALL/TRUNCATE grants from `anon` and `authenticated`)

## Important implementation notes

1. `financial_accounts.opening_balance` is the baseline balance at account creation. Do not change it to hide later discrepancies.
2. Account balances are calculated from the opening balance plus posted ledger entries. No mutable balance column is used as the source of truth.
3. Transaction `amount` is a positive magnitude. `adjustment_direction` is used only for reconciliation adjustments (`1` or `-1`).
4. Transfers are paired entries and are created atomically by `create_account_transfer`.
5. Posted transactions are not directly editable or deletable by the mobile client. Correct them using `reverse_transaction` and then create the correct replacement.
6. The reconciliation RPC accepts only `user_verified`, `csv_statement`, and `provider_api` sources. SMS is intentionally excluded as a trusted balance source.
7. A reconciliation difference is recorded as a separate adjustment transaction. It is not income or spending.
8. RLS is not a substitute for server-side validation. Review every function and policy before production.
9. Supabase `service_role` credentials must never be included in the Flutter application.
10. Before release, add automated database tests (pgTAP or equivalent), rate limits where appropriate, monitoring, backup/restore drills, and a full security review.

## Client calls

Use the Supabase RPC interface for these functions:

- `post_transaction`
- `create_account_transfer`
- `reverse_transaction`
- `get_account_balance`
- `reconcile_account`

Use authenticated sessions. The functions obtain the user identity from `auth.uid()` and do not accept a caller-supplied `user_id`.

## Function signatures

```sql
post_transaction(
  p_operation_id uuid,
  p_account_id uuid,
  p_amount bigint,
  p_transaction_type text,
  p_description text,
  p_transaction_date timestamptz,
  p_category_id uuid default null,
  p_source text default 'manual',
  p_source_reference text default null
) returns uuid

create_account_transfer(
  p_operation_id uuid,
  p_from_account_id uuid,
  p_to_account_id uuid,
  p_amount bigint,
  p_description text,
  p_transaction_date timestamptz
) returns uuid

reverse_transaction(
  p_operation_id uuid,
  p_transaction_id uuid,
  p_reason text
) returns uuid

get_account_balance(
  p_account_id uuid
) returns bigint

reconcile_account(
  p_operation_id uuid,
  p_account_id uuid,
  p_observed_balance bigint,
  p_source text,
  p_source_reference text default null
) returns uuid
```

`create_account_transfer` and `reconcile_account` return their operation/record UUID, not a client-generated balance. Fetch the account balance after the operation if the UI needs to display the updated balance.

## Testing

| What | How |
|---|---|
| pgTAP tests (`supabase/tests/database/*.test.sql`: 133 assertions covering ledger maths, idempotency, reconciliation, RLS, grants, append-only, cross-user isolation) | `supabase test db` (CI does this) |
| Concurrency checks (`supabase/tests/concurrency.sh`: parallel replays, transfers, posting vs reconciliation) | `DATABASE_URL=... bash supabase/tests/concurrency.sh` |
| Quick local loop without the Supabase CLI | `bash scripts/run-db-tests.sh` (Docker only; uses a tiny pgTAP-compatible shim and an auth stub, so CI remains the authority) |
| CI | `.github/workflows/database.yml`: fresh `supabase db start`, pgTAP, concurrency, then `db reset` and re-test |

Add a new pgTAP file for every new table, RPC or policy. A table without RLS fails `002_security.test.sql` automatically.
