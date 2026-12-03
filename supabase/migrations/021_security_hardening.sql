-- FinPilot: Phase 7 hardening, from the catalog audit (see docs/SECURITY.md).
-- Trigger functions are never called by clients. They could not be executed directly anyway (Postgres refuses to
-- run a trigger function outside a trigger), but they were still executable by the signed-in role, which is more
-- than least privilege allows. Revoking execute does not affect triggers: the privilege is only checked when a
-- trigger is created.

revoke execute on function public.block_writes_when_deletion_pending() from public, anon, authenticated;
revoke execute on function public.handle_new_user() from public, anon, authenticated;
revoke execute on function public.prevent_account_core_changes() from public, anon, authenticated;
revoke execute on function public.prevent_ledger_mutation() from public, anon, authenticated;
revoke execute on function public.set_updated_at() from public, anon, authenticated;
revoke execute on function public.validate_reversal() from public, anon, authenticated;
revoke execute on function public.validate_transaction_category() from public, anon, authenticated;
