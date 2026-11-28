-- Smoke/probe test. Run against a disposable DB with a Supabase-like auth stub.
\set ON_ERROR_STOP off
insert into auth.users(id) values ('aaaaaaaa-0000-0000-0000-000000000001'),('bbbbbbbb-0000-0000-0000-000000000002');
select count(*) as profiles_created from public.profiles;

set role authenticated;
select set_config('request.jwt.claim.sub','aaaaaaaa-0000-0000-0000-000000000001',false);
insert into public.financial_accounts(id,user_id,name,account_type,opening_balance) values
 ('a1000000-0000-0000-0000-000000000001','aaaaaaaa-0000-0000-0000-000000000001','Bank','bank',100000),
 ('a2000000-0000-0000-0000-000000000002','aaaaaaaa-0000-0000-0000-000000000001','Cash','cash',0);
\echo '--- T1 post income 50000, expense 20000 => 130000'
select public.post_transaction('10000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',50000,'income','pay',now());
select public.post_transaction('10000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',20000,'expense','food',now());
select public.get_account_balance('a1000000-0000-0000-0000-000000000001') as bal_expect_130000;
\echo '--- T2 idempotent replay returns same id, no dup'
select public.post_transaction('10000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',50000,'income','pay',now());
select count(*) as tx_count_expect_2 from public.transactions;
\echo '--- T3 transfer 30000 => bank 100000, cash 30000'
select public.create_account_transfer('20000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002',30000,'move',now());
select public.get_account_balance('a1000000-0000-0000-0000-000000000001') as bank_100000, public.get_account_balance('a2000000-0000-0000-0000-000000000002') as cash_30000;
\echo '--- T4 reverse expense, then double reverse must fail'
select public.reverse_transaction('30000000-0000-0000-0000-000000000001',(select id from public.transactions where idempotency_key='10000000-0000-0000-0000-000000000002'),'mistake');
select public.reverse_transaction('30000000-0000-0000-0000-000000000002',(select id from public.transactions where idempotency_key='10000000-0000-0000-0000-000000000002'),'again');
select public.get_account_balance('a1000000-0000-0000-0000-000000000001') as bank_120000;
\echo '--- T5 reconcile: untrusted source rejected; trusted adjusts'
select public.reconcile_account('40000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',125000,'sms');
select public.reconcile_account('40000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',125000,'user_verified');
select public.get_account_balance('a1000000-0000-0000-0000-000000000001') as bank_125000;
\echo '--- T6 direct writes to ledger must be denied'
insert into public.transactions(user_id,account_id,amount,transaction_type,transaction_date,source,idempotency_key) values ('aaaaaaaa-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'income',now(),'manual','x');
update public.transactions set amount=1;
delete from public.transactions;
\echo '--- T7 cross-user isolation'
select set_config('request.jwt.claim.sub','bbbbbbbb-0000-0000-0000-000000000002',false);
select count(*) as b_sees_tx_expect_0 from public.transactions;
select count(*) as b_sees_accounts_expect_0 from public.financial_accounts;
select public.get_account_balance('a1000000-0000-0000-0000-000000000001');
select public.post_transaction('50000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',5,'income','x',now());
\echo '--- T8 anon execute on RPC (should be denied)'
reset role; set role anon;
select public.get_account_balance('a1000000-0000-0000-0000-000000000001');
\echo '--- PROBES (user A)'
reset role; set role authenticated;
select set_config('request.jwt.claim.sub','aaaaaaaa-0000-0000-0000-000000000001',false);
\echo 'P1 client can rewrite opening_balance directly (BAD if succeeds)'
update public.financial_accounts set opening_balance = 999999 where id='a1000000-0000-0000-0000-000000000001';
select public.get_account_balance('a1000000-0000-0000-0000-000000000001') as bal_after_rewrite;
\echo 'P2 client can claim source=provider (BAD if succeeds)'
select public.post_transaction('60000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'income','fake',now(),null,'provider','abc');
\echo 'P3 same source_reference twice not deduped (BAD if both succeed)'
select public.post_transaction('60000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',1,'income','fake2',now(),null,'provider','abc');
\echo 'P4 operation_id reused across functions returns wrong entity'
select public.reverse_transaction('10000000-0000-0000-0000-000000000001',(select id from public.transactions limit 1),'reason');
\echo 'P5 category can be deleted while referenced / dangling'
insert into public.categories(id,user_id,name,category_type) values ('c0000000-0000-0000-0000-000000000001','aaaaaaaa-0000-0000-0000-000000000001','Mine','expense');
select public.post_transaction('70000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'expense','cat',now(),'c0000000-0000-0000-0000-000000000001');
delete from public.categories where id='c0000000-0000-0000-0000-000000000001';
reset role;
select count(*) as dangling_category_refs from public.transactions t where t.category_id is not null and not exists (select 1 from public.categories c where c.id=t.category_id);
\echo 'P6 transfer-out reversal not supported (known gap)'
select public.reverse_transaction('80000000-0000-0000-0000-000000000001',(select id from public.transactions where transaction_type='transfer_out' limit 1),'oops');
