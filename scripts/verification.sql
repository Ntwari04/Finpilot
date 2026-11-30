-- FinPilot database verification checklist.
-- Run in a disposable local/staging database after migrations.
-- These are inspection queries, not a substitute for automated pgTAP tests.

-- 1. Confirm required tables exist.
select table_name
from information_schema.tables
where table_schema = 'public'
  and table_name in (
    'profiles',
    'financial_accounts',
    'categories',
    'transactions',
    'transaction_transfers',
    'reconciliation_runs',
    'audit_logs'
  )
order by table_name;

-- 2. Confirm RLS is enabled.
select relname, relrowsecurity
from pg_class
where relnamespace = 'public'::regnamespace
  and relname in (
    'profiles',
    'financial_accounts',
    'categories',
    'transactions',
    'transaction_transfers',
    'reconciliation_runs',
    'audit_logs'
  )
order by relname;

-- 3. Confirm financial RPCs exist.
select routine_name, routine_type
from information_schema.routines
where specific_schema = 'public'
  and routine_name in (
    'post_transaction',
    'create_account_transfer',
    'reverse_transaction',
    'get_account_balance',
    'reconcile_account'
  )
order by routine_name;

-- 4. Confirm seeded system categories.
select category_type, count(*) as category_count
from public.categories
where user_id is null and is_system = true
group by category_type
order by category_type;

-- 5. Inspect account balances after test data has been created.
select account_id, name, currency, opening_balance, current_balance
from public.account_balances
order by name;

-- 6. Inspect reconciliation history.
select id, account_id, source, calculated_balance,
       observed_balance, difference, status, created_at
from public.reconciliation_runs
order by created_at desc;

-- 7. Inspect audit history.
select action, entity_type, entity_id, created_at
from public.audit_logs
order by created_at desc
limit 100;
