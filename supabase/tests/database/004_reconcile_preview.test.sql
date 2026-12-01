-- pgTAP: reconciliation preview and confirm (stale-preview protection, typed balances need a preview).
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
do $$
begin
  if pg_my_temp_schema() <> 0 then
    execute 'grant all on all tables in schema pg_temp to anon, authenticated';
    execute 'grant all on all sequences in schema pg_temp to anon, authenticated';
  end if;
end $$;

insert into auth.users (id) values
  ('aaaaaaaa-0000-0000-0000-000000000001'),
  ('bbbbbbbb-0000-0000-0000-000000000002');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;

insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Bank', 'bank', 100000);
select public.post_transaction('10000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',20000,'income','pay',now());
-- calculated balance is now 120000

-- Preview is read-only and accurate -----------------------------------------------------
select is((select calculated_balance from public.preview_reconciliation('a1000000-0000-0000-0000-000000000001', 125000, 'user_verified')), 120000::bigint, 'preview shows the calculated balance');
select is((select difference from public.preview_reconciliation('a1000000-0000-0000-0000-000000000001', 125000, 'user_verified')), 5000::bigint, 'preview shows a positive difference');
select is((select will_adjust from public.preview_reconciliation('a1000000-0000-0000-0000-000000000001', 125000, 'user_verified')), true, 'preview says an adjustment would be booked');
select is((select adjustment_direction from public.preview_reconciliation('a1000000-0000-0000-0000-000000000001', 125000, 'user_verified')), 1::smallint, 'preview direction is +1 when observed is higher');
select is((select difference from public.preview_reconciliation('a1000000-0000-0000-0000-000000000001', 118000, 'csv_statement')), -2000::bigint, 'preview shows a negative difference');
select is((select adjustment_direction from public.preview_reconciliation('a1000000-0000-0000-0000-000000000001', 118000, 'csv_statement')), -1::smallint, 'preview direction is -1 when observed is lower');
select is((select will_adjust from public.preview_reconciliation('a1000000-0000-0000-0000-000000000001', 120000, 'user_verified')), false, 'matching balance needs no adjustment');
select is((select adjustment_direction from public.preview_reconciliation('a1000000-0000-0000-0000-000000000001', 120000, 'user_verified')) is null, true, 'no direction when balances match');
select is((select count(*) from public.reconciliation_runs), 0::bigint, 'previews write no reconciliation runs');
select is((select count(*) from public.transactions where transaction_type = 'reconciliation_adjustment'), 0::bigint, 'previews book no adjustments');
select throws_like($$select * from public.preview_reconciliation('a1000000-0000-0000-0000-000000000001', 1, 'sms')$$, '%UNTRUSTED_RECONCILIATION_SOURCE%', 'preview rejects SMS as a source');
select throws_like($$select * from public.preview_reconciliation('a1000000-0000-0000-0000-000000000001', null, 'user_verified')$$, '%INVALID_RECONCILIATION_ARGUMENTS%', 'preview needs an observed balance');
select throws_like($$select * from public.preview_reconciliation(gen_random_uuid(), 1, 'user_verified')$$, '%ACCOUNT_NOT_FOUND_OR_NOT_OWNED%', 'preview of an unknown account rejected');

-- A typed balance cannot adjust without a preview ----------------------------------------
select throws_like($$select public.reconcile_account('50000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',125000,'user_verified')$$, '%EXPECTED_BALANCE_REQUIRED%', 'user_verified requires the previewed balance');
select throws_like($$select public.reconcile_account('50000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',125000,'user_verified',null,null)$$, '%EXPECTED_BALANCE_REQUIRED%', 'explicit null expected balance also rejected');
select is((select count(*) from public.reconciliation_runs), 0::bigint, 'rejected confirmations leave no run');

-- Stale preview: the ledger moved after the user saw 120000 --------------------------------
select public.post_transaction('10000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',1000,'expense','coffee',now());
select throws_like($$select public.reconcile_account('50000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',125000,'user_verified',null,120000)$$, '%BALANCE_CHANGED%', 'stale preview is refused');
select is((select count(*) from public.reconciliation_runs), 0::bigint, 'stale confirmation books nothing');

-- Fresh preview, then confirm ------------------------------------------------------------------
select is((select calculated_balance from public.preview_reconciliation('a1000000-0000-0000-0000-000000000001', 125000, 'user_verified')), 119000::bigint, 'new preview reflects the latest ledger');
select lives_ok($$select public.reconcile_account('50000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',125000,'user_verified','statement photo',119000)$$, 'confirming against the fresh preview works (same operation id reusable after refusal)');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 125000::bigint, 'balance equals the observed value');
select is((select difference from public.reconciliation_runs), 6000::bigint, 'booked difference equals the previewed difference');
select is((select calculated_balance from public.reconciliation_runs), 119000::bigint, 'run stores the confirmed calculated balance');
select is((select (details ->> 'confirmed_against')::bigint from public.audit_logs where action = 'account.reconciled'), 119000::bigint, 'audit records what the user confirmed');
select is(public.reconcile_account('50000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',125000,'user_verified','statement photo',119000), (select id from public.reconciliation_runs), 'replaying the confirmed call returns the original run, even though the ledger moved on');
select throws_like($$select public.reconcile_account('50000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',125000,'user_verified','statement photo',1)$$, '%IDEMPOTENCY_KEY_REUSED%', 'replay with a different expected balance is rejected');

-- Automatic trusted sources may omit the expected balance ------------------------------------------
select lives_ok($$select public.reconcile_account('50000000-0000-0000-0000-000000000003','a1000000-0000-0000-0000-000000000001',126000,'csv_statement')$$, 'csv_statement reconciles without a preview');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 126000::bigint, 'csv_statement adjusted to the observed balance');
select lives_ok($$select public.reconcile_account('50000000-0000-0000-0000-000000000004','a1000000-0000-0000-0000-000000000001',126000,'provider_api',null,126000)$$, 'an automatic source may also confirm an expected balance');
select throws_like($$select public.reconcile_account('50000000-0000-0000-0000-000000000005','a1000000-0000-0000-0000-000000000001',126500,'provider_api',null,99)$$, '%BALANCE_CHANGED%', 'a wrong expected balance is refused for automatic sources too');

-- Overdrawn accounts: the observed balance may be negative -------------------------------------------------
select is((select difference from public.preview_reconciliation('a1000000-0000-0000-0000-000000000001', -500, 'user_verified')), -126500::bigint, 'preview accepts a negative observed balance');
select is((select adjustment_direction from public.preview_reconciliation('a1000000-0000-0000-0000-000000000001', -500, 'user_verified')), -1::smallint, 'and points downward');
select lives_ok($$select public.reconcile_account('50000000-0000-0000-0000-000000000007','a1000000-0000-0000-0000-000000000001',-500,'user_verified',null,126000)$$, 'confirming a negative observed balance works');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), -500::bigint, 'the balance becomes negative');
select is((select is_overdrawn from public.account_balances where account_id = 'a1000000-0000-0000-0000-000000000001'), true, 'and the account is flagged overdrawn');
select is((select signed_amount from public.ledger_entries where transaction_type = 'reconciliation_adjustment' and amount = 126500), -126500::bigint, 'the adjustment entry carries the negative sign');

-- Isolation and access -------------------------------------------------------------------------------
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
select throws_like($$select * from public.preview_reconciliation('a1000000-0000-0000-0000-000000000001', 1, 'user_verified')$$, '%ACCOUNT_NOT_FOUND_OR_NOT_OWNED%', 'B cannot preview A account');
select throws_like($$select public.reconcile_account('50000000-0000-0000-0000-000000000006','a1000000-0000-0000-0000-000000000001',1,'user_verified',null,126000)$$, '%ACCOUNT_NOT_FOUND_OR_NOT_OWNED%', 'B cannot confirm against A account');

select set_config('request.jwt.claim.sub', '', true);
select set_config('request.jwt.claims', '', true);
reset role;
set local role anon;
select throws_like($$select * from public.preview_reconciliation(gen_random_uuid(), 1, 'user_verified')$$, '%permission denied for function%', 'anon cannot preview');
reset role;
set local role authenticated;
select throws_like($$select * from public.preview_reconciliation(gen_random_uuid(), 1, 'user_verified')$$, '%AUTHENTICATION_REQUIRED%', 'preview needs a signed-in user');

select * from finish();
rollback;
