-- FinPilot: least-privilege table grants.
-- Supabase's default privileges grant ALL (including TRUNCATE, TRIGGER, REFERENCES) on new public tables to
-- anon and authenticated. Row triggers and RLS do not stop TRUNCATE, so a direct database connection as
-- `authenticated` could have emptied the whole ledger. Reset to exactly what the app needs; RLS still applies.

revoke all on all tables in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;

-- Future objects created by the migration role are not exposed to client roles automatically.
alter default privileges in schema public revoke all on tables from anon, authenticated;
alter default privileges in schema public revoke all on sequences from anon, authenticated;

-- profiles: read own row; edit profile fields (currency is fixed to RWF for the MVP).
grant select on public.profiles to authenticated;
grant update (full_name, timezone, onboarding_completed) on public.profiles to authenticated;

-- financial_accounts: create and read own accounts; edit only non-financial fields.
grant select, insert on public.financial_accounts to authenticated;
grant update (name, provider, is_active) on public.financial_accounts to authenticated;

-- categories: manage own categories (rename / delete when unused); system rows are protected by RLS.
grant select, insert, delete on public.categories to authenticated;
grant update (name) on public.categories to authenticated;

-- Ledger, transfers, reconciliation, audit and balances: read-only for clients.
grant select on public.transactions to authenticated;
grant select on public.transaction_transfers to authenticated;
grant select on public.reconciliation_runs to authenticated;
grant select on public.audit_logs to authenticated;
grant select on public.account_balances to authenticated;

-- operation_log: no client access at all (written only by the SECURITY DEFINER RPCs).
