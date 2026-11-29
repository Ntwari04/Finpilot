-- Assertion-based regression tests for migrations 001-006.
-- Run on a disposable DB (needs Supabase-like auth.users, auth.uid(), roles anon/authenticated).
-- Any failed assertion aborts with an exception; success ends with 'ALL HARDENING TESTS PASSED'.
\set ON_ERROR_STOP on
create schema if not exists tests;
grant usage on schema tests to anon, authenticated;

create or replace function tests.fails(p_sql text, p_expected text) returns void
language plpgsql as $$
begin
    begin
        execute p_sql;
    exception when others then
        if sqlerrm like '%' || p_expected || '%' then return; end if;
        raise exception 'TEST FAILED: expected error containing [%] but got [%] for: %', p_expected, sqlerrm, p_sql;
    end;
    raise exception 'TEST FAILED: no error (expected [%]) for: %', p_expected, p_sql;
end $$;

create or replace function tests.eq(p_actual anyelement, p_expected anyelement, p_label text) returns void
language plpgsql as $$
begin
    if p_actual is distinct from p_expected then
        raise exception 'TEST FAILED: % expected % got %', p_label, p_expected, p_actual;
    end if;
end $$;
grant execute on all functions in schema tests to anon, authenticated;

insert into auth.users(id) values
 ('aaaaaaaa-0000-0000-0000-000000000001'),('bbbbbbbb-0000-0000-0000-000000000002');

do $$
declare
    ua constant uuid := 'aaaaaaaa-0000-0000-0000-000000000001';
    ub constant uuid := 'bbbbbbbb-0000-0000-0000-000000000002';
    bank constant uuid := 'a1000000-0000-0000-0000-000000000001';
    cash constant uuid := 'a2000000-0000-0000-0000-000000000002';
    v_id uuid; v_id2 uuid; v_cat constant uuid := 'c0000000-0000-0000-0000-000000000001';
begin
    perform set_config('request.jwt.claim.sub', ua::text, true);
    set local role authenticated;

    insert into public.financial_accounts(id,user_id,name,account_type,opening_balance) values
      (bank,ua,'Bank','bank',100000),(cash,ua,'Cash','cash',0);

    -- baseline ledger maths
    perform public.post_transaction('10000000-0000-0000-0000-000000000001',bank,50000,'income','pay',now());
    v_id := public.post_transaction('10000000-0000-0000-0000-000000000002',bank,20000,'expense','food',now());
    perform tests.eq(public.get_account_balance(bank), 130000::bigint, 'balance after income+expense');
    perform public.create_account_transfer('20000000-0000-0000-0000-000000000001',bank,cash,30000,'move',now());
    perform tests.eq(public.get_account_balance(bank), 100000::bigint, 'bank after transfer');
    perform tests.eq(public.get_account_balance(cash), 30000::bigint, 'cash after transfer');

    -- Fix 1: opening balance / core fields immutable for clients
    perform tests.fails($q$update public.financial_accounts set opening_balance = 999999 where id = 'a1000000-0000-0000-0000-000000000001'$q$, 'permission denied');
    perform tests.fails($q$update public.financial_accounts set account_type = 'cash' where id = 'a1000000-0000-0000-0000-000000000001'$q$, 'permission denied');
    update public.financial_accounts set name = 'Main bank' where id = bank;
    perform tests.eq(public.get_account_balance(bank), 100000::bigint, 'balance unchanged by rename');

    -- Fix 2: client cannot claim trusted sources
    perform tests.fails($q$select public.post_transaction('60000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'income','x',now(),null,'provider','abc')$q$, 'SOURCE_NOT_ALLOWED');
    perform tests.fails($q$select public.post_transaction('60000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'income','x',now(),null,'csv','abc')$q$, 'SOURCE_NOT_ALLOWED');

    -- Fix 4: category FK
    insert into public.categories(id,user_id,name,category_type) values (v_cat,ua,'Mine','expense');
    perform public.post_transaction('70000000-0000-0000-0000-000000000001',bank,1,'expense','cat',now(),v_cat);
    perform tests.fails($q$delete from public.categories where id = 'c0000000-0000-0000-0000-000000000001'$q$, 'violates foreign key');
    perform tests.fails($q$select public.post_transaction('70000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',1,'expense','cat',now(),gen_random_uuid())$q$, 'CATEGORY_NOT_FOUND');

    -- Fix 5: duplicate source_reference
    perform public.post_transaction('80000000-0000-0000-0000-000000000001',bank,5,'income','ref',now(),null,'manual','REF-1');
    perform tests.fails($q$select public.post_transaction('80000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',5,'income','ref',now(),null,'manual','REF-1')$q$, 'DUPLICATE_SOURCE_REFERENCE');

    -- Fix 6: idempotency
    v_id2 := public.post_transaction('10000000-0000-0000-0000-000000000002',bank,20000,'expense','food',(select transaction_date from public.transactions where id = v_id));
    perform tests.eq(v_id2, v_id, 'identical replay returns original');
    perform tests.fails($q$select public.post_transaction('10000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',99,'expense','food',now())$q$, 'IDEMPOTENCY_KEY_REUSED');
    perform tests.fails($q$select public.reverse_transaction('10000000-0000-0000-0000-000000000001',(select id from public.transactions limit 1),'reason here')$q$, 'IDEMPOTENCY_KEY_REUSED');
    perform tests.fails($q$select public.post_transaction('20000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'income','x',now())$q$, 'IDEMPOTENCY_KEY_REUSED');
    perform tests.eq((select count(*) from public.transactions where idempotency_key = '10000000-0000-0000-0000-000000000002'), 1::bigint, 'no duplicate posting');

    -- reversal + double reversal + balance
    perform public.reverse_transaction('30000000-0000-0000-0000-000000000001', v_id, 'mistake');
    perform tests.fails(format($q$select public.reverse_transaction('30000000-0000-0000-0000-000000000002','%s','again')$q$, v_id), 'TRANSACTION_ALREADY_REVERSED');
    perform tests.eq(public.get_account_balance(bank), 120004::bigint, 'balance after reversal');

    -- reconciliation
    perform tests.fails($q$select public.reconcile_account('40000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'sms')$q$, 'UNTRUSTED_RECONCILIATION_SOURCE');
    perform public.reconcile_account('40000000-0000-0000-0000-000000000002',bank,125000,'user_verified');
    perform tests.eq(public.get_account_balance(bank), 125000::bigint, 'balance after reconcile');
    perform tests.fails($q$select public.reconcile_account('40000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',1,'user_verified')$q$, 'IDEMPOTENCY_KEY_REUSED');

    -- input validation
    perform tests.fails($q$select public.post_transaction('90000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'income','x',now() + interval '10 days')$q$, 'INVALID_TRANSACTION_DATE');
    perform tests.fails($q$select public.post_transaction('90000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',1,'income',repeat('x',501),now())$q$, 'INPUT_TOO_LONG');

    -- direct ledger writes denied; operation_log not visible
    perform tests.fails($q$insert into public.transactions(user_id,account_id,amount,transaction_type,transaction_date,source,idempotency_key) values ('aaaaaaaa-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'income',now(),'manual','x')$q$, 'permission denied');
    perform tests.fails($q$select * from public.operation_log$q$, 'permission denied');

    -- cross-user isolation
    perform set_config('request.jwt.claim.sub', ub::text, true);
    perform tests.eq((select count(*) from public.transactions), 0::bigint, 'B sees no transactions');
    perform tests.eq((select count(*) from public.financial_accounts), 0::bigint, 'B sees no accounts');
    perform tests.fails($q$select public.get_account_balance('a1000000-0000-0000-0000-000000000001')$q$, 'ACCOUNT_NOT_FOUND_OR_NOT_OWNED');
    perform tests.fails($q$select public.post_transaction('a0000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',5,'income','x',now())$q$, 'ACCOUNT_NOT_FOUND_OR_NOT_OWNED');
    perform tests.fails($q$select public.create_account_transfer('a0000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002',5,'x',now())$q$, 'ACCOUNT_NOT_FOUND_OR_NOT_OWNED');
    perform tests.fails($q$select public.reverse_transaction('a0000000-0000-0000-0000-000000000003',(select id from public.transactions limit 1),'reason here')$q$, 'TRANSACTION_NOT_FOUND');

    -- anon cannot execute RPCs
    reset role;
    set local role anon;
    perform tests.fails($q$select public.get_account_balance('a1000000-0000-0000-0000-000000000001')$q$, 'permission denied for function');
    perform tests.fails($q$select public.post_transaction(gen_random_uuid(),gen_random_uuid(),1,'income','x',now())$q$, 'permission denied for function');
    reset role;

    -- append-only for every role incl. owner
    perform tests.fails($q$update public.transactions set description = 'tamper'$q$, 'LEDGER_IMMUTABLE');
    perform tests.fails($q$delete from public.transactions$q$, 'LEDGER_IMMUTABLE');
    perform tests.fails($q$update public.audit_logs set action = 'x'$q$, 'LEDGER_IMMUTABLE');
    perform tests.fails($q$delete from public.reconciliation_runs$q$, 'LEDGER_IMMUTABLE');
    perform tests.fails($q$update public.financial_accounts set opening_balance = 1$q$, 'ACCOUNT_CORE_FIELDS_IMMUTABLE');

    -- user deletion cascades through the append-only tables
    delete from auth.users where id = ua;
    perform tests.eq((select count(*) from public.transactions), 0::bigint, 'cascade removed transactions');
    perform tests.eq((select count(*) from public.operation_log), 0::bigint, 'cascade removed operation_log');
end $$;

select 'ALL HARDENING TESTS PASSED' as result;
