-- pgTAP: overdraft flagging and the account-deletion lifecycle (grace period, read-only, purge).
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

-- User A --------------------------------------------------------------------
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;

insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Bank', 'bank', 10000),
  ('a2000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-000000000001', 'Cash', 'cash', 0);

-- Overdraft policy: allowed, flagged -----------------------------------------
select lives_ok($$select public.post_transaction('10000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',15000,'expense','big spend',now())$$, 'expense beyond the balance is accepted');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), -5000::bigint, 'balance goes negative');
select is((select is_overdrawn from public.account_balances where account_id = 'a1000000-0000-0000-0000-000000000001'), true, 'overdrawn account is flagged');
select is((select is_overdrawn from public.account_balances where account_id = 'a2000000-0000-0000-0000-000000000002'), false, 'healthy account is not flagged');
select lives_ok($$select public.create_account_transfer('20000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',100,'move',now())$$, 'transfer out of an empty account is accepted');
select is((select is_overdrawn from public.account_balances where account_id = 'a2000000-0000-0000-0000-000000000002'), true, 'transfer source is flagged overdrawn');
select lives_ok($$select public.post_transaction('10000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',6000,'income','top up',now())$$, 'income arrives');
select is((select is_overdrawn from public.account_balances where account_id = 'a1000000-0000-0000-0000-000000000001'), false, 'flag clears once the balance is positive again');

-- Deletion lifecycle: access control ------------------------------------------
select throws_like($$select public.purge_deleted_accounts()$$, '%permission denied for function%', 'clients cannot run the purge');
select throws_like($$select * from public.account_deletion_log$$, '%permission denied%', 'clients cannot read the deletion log');
select throws_like($$update public.profiles set deletion_scheduled_for = now() - interval '1 day', deletion_requested_at = now() - interval '31 days'$$, '%permission denied%', 'clients cannot edit deletion fields directly');
select throws_like($$select public.cancel_account_deletion()$$, '%NO_PENDING_DELETION%', 'cancel without a request is rejected');

-- Request ----------------------------------------------------------------------
select lives_ok($$select public.request_account_deletion()$$, 'user requests deletion');
select ok((select deletion_scheduled_for from public.profiles) between now() + interval '29 days 23 hours' and now() + interval '30 days 1 hour', 'purge is scheduled about 30 days out');
select is((select count(*) from public.audit_logs where action = 'account.deletion_requested'), 1::bigint, 'request is audited');
select is(public.request_account_deletion(), (select deletion_scheduled_for from public.profiles), 'repeat request returns the same date');
select is((select count(*) from public.audit_logs where action = 'account.deletion_requested'), 1::bigint, 'repeat request is not audited twice');

-- Read-only while pending ------------------------------------------------------
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 1100::bigint, 'balances remain readable while pending');
select is((select count(*) from public.transactions), 4::bigint, 'history remains readable while pending');
select throws_like($$select public.post_transaction('30000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'income','x',now())$$, '%ACCOUNT_DELETION_PENDING%', 'posting is blocked while pending');
select throws_like($$select public.create_account_transfer('30000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002',1,'x',now())$$, '%ACCOUNT_DELETION_PENDING%', 'transfers are blocked while pending');
select throws_like($$select public.reconcile_account('30000000-0000-0000-0000-000000000003','a1000000-0000-0000-0000-000000000001',5,'user_verified',null,(select public.get_account_balance('a1000000-0000-0000-0000-000000000001')))$$, '%ACCOUNT_DELETION_PENDING%', 'reconciliation is blocked while pending');
select throws_like($$select public.reverse_transaction('30000000-0000-0000-0000-000000000004',(select id from public.transactions where idempotency_key='10000000-0000-0000-0000-000000000001'),'reason here')$$, '%ACCOUNT_DELETION_PENDING%', 'reversal is blocked while pending');
select throws_like($$insert into public.financial_accounts (user_id, name, account_type) values ('aaaaaaaa-0000-0000-0000-000000000001','New','cash')$$, '%ACCOUNT_DELETION_PENDING%', 'new accounts are blocked while pending');
select is((select count(*) from public.transactions), 4::bigint, 'blocked writes left no rows');

-- Cancel -------------------------------------------------------------------------
select lives_ok($$select public.cancel_account_deletion()$$, 'user cancels inside the grace period');
select is((select deletion_scheduled_for is null and deletion_requested_at is null from public.profiles), true, 'cancel clears the schedule');
select is((select count(*) from public.audit_logs where action = 'account.deletion_cancelled'), 1::bigint, 'cancel is audited');
select lives_ok($$select public.post_transaction('30000000-0000-0000-0000-000000000005','a1000000-0000-0000-0000-000000000001',1,'income','back to normal',now())$$, 'writes work again after cancel');

-- Request again, then let the window pass --------------------------------------------
select lives_ok($$select public.request_account_deletion()$$, 'user requests deletion again');

-- User B stays active ---------------------------------------------------------------
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
insert into public.financial_accounts (id, user_id, name, account_type) values ('b1000000-0000-0000-0000-000000000009','bbbbbbbb-0000-0000-0000-000000000002','B cash','cash');
select lives_ok($$select public.post_transaction('40000000-0000-0000-0000-000000000001','b1000000-0000-0000-0000-000000000009',50,'income','B pay',now())$$, 'another user is unaffected by A pending deletion');
select throws_like($$select public.cancel_account_deletion()$$, '%NO_PENDING_DELETION%', 'B cannot cancel A deletion');

-- Anonymous -----------------------------------------------------------------------------
select set_config('request.jwt.claim.sub', '', true);
select set_config('request.jwt.claims', '', true);
reset role;
set local role anon;
select throws_like($$select public.request_account_deletion()$$, '%permission denied for function%', 'anon cannot request deletion');
select throws_like($$select public.purge_deleted_accounts()$$, '%permission denied for function%', 'anon cannot purge');

-- Purge (server side) -------------------------------------------------------------------
reset role;
select is(public.purge_deleted_accounts(), 0::integer, 'nothing is purged inside the grace period');
select is((select count(*) from auth.users where id in ('aaaaaaaa-0000-0000-0000-000000000001'::uuid, 'bbbbbbbb-0000-0000-0000-000000000002'::uuid)), 2::bigint, 'both users still exist');

-- Cancel after the window has closed is rejected
update public.profiles
   set deletion_requested_at = now() - interval '31 days',
       deletion_scheduled_for = now() - interval '1 day'
 where id = 'aaaaaaaa-0000-0000-0000-000000000001';
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
set local role authenticated;
select throws_like($$select public.cancel_account_deletion()$$, '%DELETION_WINDOW_CLOSED%', 'cannot cancel after the grace period ends');
reset role;

select is(public.purge_deleted_accounts(), 1::integer, 'purge removes the one expired account');
select is((select count(*) from auth.users where id = 'aaaaaaaa-0000-0000-0000-000000000001'), 0::bigint, 'user A is gone');
select is((select count(*) from public.profiles where id = 'aaaaaaaa-0000-0000-0000-000000000001'), 0::bigint, 'profile is gone');
select is((select count(*) from public.financial_accounts where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 0::bigint, 'accounts are gone');
select is((select count(*) from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 0::bigint, 'ledger is gone');
select is((select count(*) from public.audit_logs where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 0::bigint, 'audit trail is gone');
select is((select count(*) from public.operation_log where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 0::bigint, 'operation log is gone');
select is((select count(*) from public.reconciliation_runs where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 0::bigint, 'reconciliation history is gone');
select is((select count(*) from public.transactions where user_id = 'bbbbbbbb-0000-0000-0000-000000000002'), 1::bigint, 'user B data is untouched');
select is((select count(*) from public.account_deletion_log), 1::bigint, 'one deletion record kept');
select is((select user_hash from public.account_deletion_log), encode(sha256(convert_to('aaaaaaaa-0000-0000-0000-000000000001','UTF8')),'hex'), 'record holds only a one-way hash of the user id');
select is(public.purge_deleted_accounts(), 0::integer, 'purge is idempotent');

select * from finish();
rollback;
