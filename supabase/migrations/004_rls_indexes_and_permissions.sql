-- FinPilot: RLS, indexes, grants and balance view.

alter table public.profiles enable row level security;
alter table public.financial_accounts enable row level security;
alter table public.categories enable row level security;
alter table public.transactions enable row level security;
alter table public.transaction_transfers enable row level security;
alter table public.reconciliation_runs enable row level security;
alter table public.audit_logs enable row level security;

-- Profiles: users can read and update their own profile.
drop policy if exists profiles_select_own on public.profiles;
create policy profiles_select_own
on public.profiles for select
to authenticated
using (id = (select auth.uid()));

drop policy if exists profiles_update_own on public.profiles;
create policy profiles_update_own
on public.profiles for update
to authenticated
using (id = (select auth.uid()))
with check (id = (select auth.uid()));

-- Accounts: direct CRUD is limited to the owner.
drop policy if exists accounts_select_own on public.financial_accounts;
create policy accounts_select_own
on public.financial_accounts for select
to authenticated
using (user_id = (select auth.uid()));

drop policy if exists accounts_insert_own on public.financial_accounts;
create policy accounts_insert_own
on public.financial_accounts for insert
to authenticated
with check (user_id = (select auth.uid()));

drop policy if exists accounts_update_own on public.financial_accounts;
create policy accounts_update_own
on public.financial_accounts for update
to authenticated
using (user_id = (select auth.uid()))
with check (user_id = (select auth.uid()));

-- No direct account deletion policy. Archive accounts instead.

-- Categories: system categories are readable by everyone authenticated;
-- user categories are readable and manageable only by their owner.
drop policy if exists categories_select_visible on public.categories;
create policy categories_select_visible
on public.categories for select
to authenticated
using (user_id is null or user_id = (select auth.uid()));

drop policy if exists categories_insert_own on public.categories;
create policy categories_insert_own
on public.categories for insert
to authenticated
with check (
    user_id = (select auth.uid())
    and is_system = false
);

drop policy if exists categories_update_own on public.categories;
create policy categories_update_own
on public.categories for update
to authenticated
using (user_id = (select auth.uid()) and is_system = false)
with check (user_id = (select auth.uid()) and is_system = false);

drop policy if exists categories_delete_own on public.categories;
create policy categories_delete_own
on public.categories for delete
to authenticated
using (user_id = (select auth.uid()) and is_system = false);

-- Ledger tables are read-only to the mobile client.
drop policy if exists transactions_select_own on public.transactions;
create policy transactions_select_own
on public.transactions for select
to authenticated
using (user_id = (select auth.uid()));

drop policy if exists transfers_select_own on public.transaction_transfers;
create policy transfers_select_own
on public.transaction_transfers for select
to authenticated
using (user_id = (select auth.uid()));

drop policy if exists reconciliation_select_own on public.reconciliation_runs;
create policy reconciliation_select_own
on public.reconciliation_runs for select
to authenticated
using (user_id = (select auth.uid()));

drop policy if exists audit_logs_select_own on public.audit_logs;
create policy audit_logs_select_own
on public.audit_logs for select
to authenticated
using (user_id = (select auth.uid()));

-- Explicitly remove direct write privileges from client roles on protected ledger tables.
revoke insert, update, delete on public.transactions from anon, authenticated;
revoke insert, update, delete on public.transaction_transfers from anon, authenticated;
revoke insert, update, delete on public.reconciliation_runs from anon, authenticated;
revoke insert, update, delete on public.audit_logs from anon, authenticated;

-- Explicit table grants; RLS still applies.
grant select, insert, update on public.profiles to authenticated;
grant select, insert, update on public.financial_accounts to authenticated;
grant select, insert, update, delete on public.categories to authenticated;
grant select on public.transactions to authenticated;
grant select on public.transaction_transfers to authenticated;
grant select on public.reconciliation_runs to authenticated;
grant select on public.audit_logs to authenticated;

create index if not exists financial_accounts_user_active_idx
on public.financial_accounts (user_id, is_active, created_at desc);

create index if not exists transactions_user_date_idx
on public.transactions (user_id, transaction_date desc);

create index if not exists transactions_account_date_idx
on public.transactions (account_id, transaction_date desc);

create index if not exists transactions_user_source_reference_idx
on public.transactions (user_id, source, source_reference)
where source_reference is not null;

create index if not exists transfers_user_created_idx
on public.transaction_transfers (user_id, created_at desc);

create index if not exists reconciliation_user_created_idx
on public.reconciliation_runs (user_id, created_at desc);

create index if not exists audit_logs_user_created_idx
on public.audit_logs (user_id, created_at desc);

-- A security-invoker view ensures the caller's RLS policies remain in force.
create or replace view public.account_balances
with (security_invoker = true)
as
select
    a.id as account_id,
    a.user_id,
    a.name,
    a.currency,
    a.opening_balance
      + coalesce(sum(
          case
              when t.transaction_type = 'income' then t.amount
              when t.transaction_type = 'expense' then -t.amount
              when t.transaction_type = 'transfer_in' then t.amount
              when t.transaction_type = 'transfer_out' then -t.amount
              when t.transaction_type = 'refund' then t.amount
              when t.transaction_type = 'fee' then -t.amount
              when t.transaction_type = 'interest' then t.amount
              when t.transaction_type = 'reconciliation_adjustment'
                  then t.amount * t.adjustment_direction
              when t.transaction_type = 'reversal' then
                  -case
                      when o.transaction_type in ('income', 'transfer_in', 'refund', 'interest')
                          then o.amount
                      when o.transaction_type in ('expense', 'transfer_out', 'fee')
                          then -o.amount
                      when o.transaction_type = 'reconciliation_adjustment'
                          then o.amount * o.adjustment_direction
                      else 0
                  end
              else 0
          end
      ), 0) as current_balance
from public.financial_accounts a
left join public.transactions t
  on t.account_id = a.id
 and t.user_id = a.user_id
 and t.status = 'posted'
left join public.transactions o
  on o.id = t.reversal_of_id
 and o.user_id = t.user_id
where a.is_active = true
group by a.id, a.user_id, a.name, a.currency, a.opening_balance;

grant select on public.account_balances to authenticated;
