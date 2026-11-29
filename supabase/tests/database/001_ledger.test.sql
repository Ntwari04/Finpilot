-- pgTAP: ledger behaviour (posting, transfers, reversals, reconciliation, idempotency).
-- Run with `supabase test db`.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
-- pgTAP keeps its results in temp tables; let the roles we switch to write them.
do $$
begin
  if pg_my_temp_schema() <> 0 then
    execute 'grant all on all tables in schema pg_temp to anon, authenticated';
    execute 'grant all on all sequences in schema pg_temp to anon, authenticated';
  end if;
end $$;

insert into auth.users (id) values
  ('aaaaaaaa-0000-0000-0000-000000000001');

-- Act as user A.
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;

insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Bank', 'bank', 100000),
  ('a2000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-000000000001', 'Cash', 'cash', 0);

-- Balance maths -------------------------------------------------------------
select lives_ok($$select public.post_transaction('10000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',50000,'income','pay',now())$$, 'income posts');
select lives_ok($$select public.post_transaction('10000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',20000,'expense','food','2026-11-01T10:00:00Z')$$, 'expense posts');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 130000::bigint, 'balance = opening + income - expense');

select lives_ok($$select public.post_transaction('10000000-0000-0000-0000-000000000003','a1000000-0000-0000-0000-000000000001',300,'fee','sms fee',now())$$, 'fee posts');
select lives_ok($$select public.post_transaction('10000000-0000-0000-0000-000000000004','a1000000-0000-0000-0000-000000000001',100,'refund','refund',now())$$, 'refund posts');
select lives_ok($$select public.post_transaction('10000000-0000-0000-0000-000000000005','a1000000-0000-0000-0000-000000000001',50,'interest','interest',now())$$, 'interest posts');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 129850::bigint, 'fee decreases; refund and interest increase');

-- Transfers -----------------------------------------------------------------
select lives_ok($$select public.create_account_transfer('20000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002',29850,'move',now())$$, 'transfer succeeds');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 100000::bigint, 'transfer lowers source');
select is(public.get_account_balance('a2000000-0000-0000-0000-000000000002'), 29850::bigint, 'transfer raises destination');
select is((select count(*) from public.transactions where transaction_type in ('transfer_in','transfer_out')), 2::bigint, 'transfer writes exactly two legs');
select is((select sum(case transaction_type when 'transfer_in' then amount else -amount end)::bigint from public.transactions where transaction_type in ('transfer_in','transfer_out')), 0::bigint, 'transfer legs net to zero');
select throws_like($$select public.create_account_transfer('20000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'x',now())$$, '%TRANSFER_ACCOUNTS_MUST_DIFFER%', 'transfer to same account rejected');
select throws_like($$select public.create_account_transfer('20000000-0000-0000-0000-000000000003','a1000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002',0,'x',now())$$, '%INVALID_TRANSFER_ARGUMENTS%', 'zero transfer rejected');
select is((select count(*) from public.transactions where idempotency_key like '20000000-0000-0000-0000-000000000002%' or idempotency_key like '20000000-0000-0000-0000-000000000003%'), 0::bigint, 'failed transfers leave no legs');
select is(public.create_account_transfer('20000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002',29850,'move',(select transaction_date from public.transactions where idempotency_key = '20000000-0000-0000-0000-000000000001:out')), '20000000-0000-0000-0000-000000000001'::uuid, 'identical transfer replay returns original');
select is((select count(*) from public.transactions where transaction_type in ('transfer_in','transfer_out')), 2::bigint, 'transfer replay creates no extra legs');

-- Reversals -----------------------------------------------------------------
select lives_ok($$select public.reverse_transaction('30000000-0000-0000-0000-000000000001',(select id from public.transactions where idempotency_key='10000000-0000-0000-0000-000000000002'),'mistake')$$, 'expense reversal succeeds');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 120000::bigint, 'reversal restores the expense');
select throws_like($$select public.reverse_transaction('30000000-0000-0000-0000-000000000002',(select id from public.transactions where idempotency_key='10000000-0000-0000-0000-000000000002'),'again')$$, '%TRANSACTION_ALREADY_REVERSED%', 'double reversal rejected');
select is((select count(*) from public.transactions where idempotency_key='10000000-0000-0000-0000-000000000002'), 1::bigint, 'original transaction still present after reversal');
select throws_like($$select public.reverse_transaction('30000000-0000-0000-0000-000000000003',(select id from public.transactions where transaction_type='transfer_out'),'oops')$$, '%TRANSACTION_TYPE_CANNOT_BE_REVERSED_HERE%', 'transfer legs cannot be reversed individually (known gap: paired reversal not built)');
select throws_like($$select public.reverse_transaction('30000000-0000-0000-0000-000000000004',(select id from public.transactions where transaction_type='reversal'),'oops')$$, '%TRANSACTION_TYPE_CANNOT_BE_REVERSED_HERE%', 'reversal of a reversal rejected');
select throws_like($$select public.reverse_transaction('30000000-0000-0000-0000-000000000005',(select id from public.transactions limit 1),'x')$$, '%REVERSAL_REASON_REQUIRED%', 'reversal needs a reason');

-- Reconciliation ------------------------------------------------------------
select throws_like($$select public.reconcile_account('40000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'sms')$$, '%UNTRUSTED_RECONCILIATION_SOURCE%', 'SMS is not a trusted source');
select throws_like($$select public.reconcile_account('40000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'manual')$$, '%UNTRUSTED_RECONCILIATION_SOURCE%', 'unknown source rejected');
select is((select count(*) from public.reconciliation_runs), 0::bigint, 'rejected sources leave no run');
select lives_ok($$select public.reconcile_account('40000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',125000,'user_verified','stmt',120000)$$, 'confirmed reconciliation succeeds');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 125000::bigint, 'balance equals observed after adjustment');
select is((select difference from public.reconciliation_runs), 5000::bigint, 'run records the difference');
select is((select calculated_balance from public.reconciliation_runs), 120000::bigint, 'run records the calculated balance');
select is((select count(*) from public.transactions where transaction_type='reconciliation_adjustment' and reconciliation_run_id is not null), 1::bigint, 'adjustment is linked to its run');
select lives_ok($$select public.reconcile_account('40000000-0000-0000-0000-000000000003','a1000000-0000-0000-0000-000000000001',125000,'csv_statement')$$, 'matching balance reconciles');
select is((select count(*) from public.transactions where transaction_type='reconciliation_adjustment'), 1::bigint, 'no adjustment when balances match');
select is((select status from public.reconciliation_runs where operation_id='40000000-0000-0000-0000-000000000003'), 'reconciled', 'matching run marked reconciled');

-- Idempotency ---------------------------------------------------------------
select is(public.post_transaction('10000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',20000,'expense','food','2026-11-01T10:00:00Z'), (select id from public.transactions where idempotency_key='10000000-0000-0000-0000-000000000002'), 'identical replay returns the original id');
select is((select count(*) from public.transactions where idempotency_key='10000000-0000-0000-0000-000000000002'), 1::bigint, 'replay does not double-post');
select throws_like($$select public.post_transaction('10000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',99,'expense','food',now())$$, '%IDEMPOTENCY_KEY_REUSED%', 'same operation id with different parameters rejected');
select throws_like($$select public.reverse_transaction('10000000-0000-0000-0000-000000000001',(select id from public.transactions limit 1),'reason here')$$, '%IDEMPOTENCY_KEY_REUSED%', 'operation id from a posting cannot drive a reversal');
select throws_like($$select public.post_transaction('20000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'income','x',now())$$, '%IDEMPOTENCY_KEY_REUSED%', 'operation id from a transfer cannot drive a posting');
select is(public.reconcile_account('40000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',125000,'user_verified','stmt',120000), (select id from public.reconciliation_runs where operation_id='40000000-0000-0000-0000-000000000002'), 'identical reconcile replay returns original run');
select throws_like($$select public.reconcile_account('40000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',1,'user_verified',null,120000)$$, '%IDEMPOTENCY_KEY_REUSED%', 'reconcile replay with other parameters rejected');

-- Validation ----------------------------------------------------------------
select throws_like($$select public.post_transaction('90000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',0,'income','x',now())$$, '%INVALID_AMOUNT%', 'zero amount rejected');
select throws_like($$select public.post_transaction('90000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',-5,'income','x',now())$$, '%INVALID_AMOUNT%', 'negative amount rejected');
select throws_like($$select public.post_transaction('90000000-0000-0000-0000-000000000003','a1000000-0000-0000-0000-000000000001',1,'transfer_in','x',now())$$, '%INVALID_TRANSACTION_TYPE%', 'transfer type cannot be posted directly');
select throws_like($$select public.post_transaction('90000000-0000-0000-0000-000000000004','a1000000-0000-0000-0000-000000000001',1,'reconciliation_adjustment','x',now())$$, '%INVALID_TRANSACTION_TYPE%', 'adjustments cannot be posted directly');
select throws_like($$select public.post_transaction('90000000-0000-0000-0000-000000000005','a1000000-0000-0000-0000-000000000001',1,'income','x',now() + interval '10 days')$$, '%INVALID_TRANSACTION_DATE%', 'far-future date rejected');
select throws_like($$select public.post_transaction('90000000-0000-0000-0000-000000000006','a1000000-0000-0000-0000-000000000001',1,'income','x','1999-12-31T00:00:00Z')$$, '%INVALID_TRANSACTION_DATE%', 'pre-2000 date rejected');
select throws_like($$select public.post_transaction('90000000-0000-0000-0000-000000000007','a1000000-0000-0000-0000-000000000001',1,'income',repeat('x',501),now())$$, '%INPUT_TOO_LONG%', 'over-long description rejected');

-- Archived accounts ---------------------------------------------------------
update public.financial_accounts set is_active = false where id = 'a2000000-0000-0000-0000-000000000002';
select throws_like($$select public.post_transaction('90000000-0000-0000-0000-000000000008','a2000000-0000-0000-0000-000000000002',1,'income','x',now())$$, '%ACCOUNT_ARCHIVED%', 'archived account cannot be posted to');
select throws_like($$select public.create_account_transfer('90000000-0000-0000-0000-000000000009','a1000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002',1,'x',now())$$, '%ACCOUNT_ARCHIVED%', 'archived account cannot receive a transfer');

-- Audit trail ---------------------------------------------------------------
select is((select count(*) from public.audit_logs where action = 'transaction.posted'), 5::bigint, 'each of the five postings is audited');
select is((select count(*) from public.audit_logs where action = 'transfer.created'), 1::bigint, 'transfer is audited once');
select is((select count(*) from public.audit_logs where action = 'transaction.reversed'), 1::bigint, 'reversal is audited');
select is((select count(*) from public.audit_logs where action = 'account.reconciled'), 2::bigint, 'reconciliations are audited');

select * from finish();
rollback;
