-- pgTAP: atomic transfer reversal and the profile backfill.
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
  ('a1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Bank', 'bank', 100000),
  ('a2000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-000000000001', 'Cash', 'cash', 0);

select is((select count(*) from public.financial_accounts), 2::bigint, 'two accounts exist');

select public.create_account_transfer('20000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002',30000,'to wallet',now());
select public.create_account_transfer('20000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002',500,'second move',now());
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 69500::bigint, 'bank after two transfers');
select is(public.get_account_balance('a2000000-0000-0000-0000-000000000002'), 30500::bigint, 'cash after two transfers');

-- Reversing a whole transfer ----------------------------------------------------------------------------
select lives_ok($$select public.reverse_transfer('30000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001','sent to wrong account')$$, 'a transfer can be reversed');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 99500::bigint, 'bank gets the money back');
select is(public.get_account_balance('a2000000-0000-0000-0000-000000000002'), 500::bigint, 'cash gives it back');
select is((select count(*) from public.transactions where transaction_type = 'reversal'), 2::bigint, 'exactly two reversal entries');
select is((select count(*) from public.ledger_entries where is_reversed and transfer_id = '20000000-0000-0000-0000-000000000001'), 2::bigint, 'both original legs are marked reversed');
select is((select count(*) from public.ledger_entries where is_reversed and transfer_id = '20000000-0000-0000-0000-000000000002'), 0::bigint, 'the other transfer is untouched');
select is((select sum(signed_amount)::bigint from public.ledger_entries where transaction_type = 'reversal'), 0::bigint, 'reversal entries net to zero across the two accounts');
select is((select signed_amount from public.ledger_entries where transaction_type = 'reversal' and account_id = 'a1000000-0000-0000-0000-000000000001'), 30000::bigint, 'bank-side reversal is positive');
select is((select signed_amount from public.ledger_entries where transaction_type = 'reversal' and account_id = 'a2000000-0000-0000-0000-000000000002'), -30000::bigint, 'cash-side reversal is negative');
select is((select count(*) from public.transactions where transaction_type in ('transfer_in','transfer_out')), 4::bigint, 'original transfer legs are kept');
select is((select count(*) from public.audit_logs where action = 'transfer.reversed'), 1::bigint, 'the reversal is audited');

-- Invariants -------------------------------------------------------------------------------------------------
select throws_like($$select public.reverse_transfer('30000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-000000000001','again')$$, '%TRANSFER_ALREADY_REVERSED%', 'a transfer cannot be reversed twice');
select is((select count(*) from public.transactions where transaction_type = 'reversal'), 2::bigint, 'the refused second reversal wrote nothing');
select is(public.reverse_transfer('30000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001','sent to wrong account'), '20000000-0000-0000-0000-000000000001'::uuid, 'an identical replay returns the original result');
select is((select count(*) from public.transactions where transaction_type = 'reversal'), 2::bigint, 'the replay wrote nothing');
select throws_like($$select public.reverse_transfer('30000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001','a different reason')$$, '%IDEMPOTENCY_KEY_REUSED%', 'the same operation id with another reason is refused');
select throws_like($$select public.reverse_transfer('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-000000000002','x')$$, '%REVERSAL_REASON_REQUIRED%', 'a reason is required');
select throws_like($$select public.reverse_transfer('30000000-0000-0000-0000-000000000003','99999999-0000-0000-0000-000000000009','no such transfer')$$, '%TRANSFER_NOT_FOUND%', 'an unknown transfer is refused');
select throws_like($$select public.reverse_transfer('20000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-000000000002','reusing a transfer id')$$, '%IDEMPOTENCY_KEY_REUSED%', 'an operation id used by another operation is refused');

-- A single leg still cannot be reversed on its own (it would unbalance the pair)
select throws_like($$select public.reverse_transaction('30000000-0000-0000-0000-000000000004',(select id from public.transactions where transaction_type = 'transfer_out' and amount = 500),'one leg only')$$, '%TRANSACTION_TYPE_CANNOT_BE_REVERSED_HERE%', 'single legs are still refused by reverse_transaction');
select is((select count(*) from public.transactions where transaction_type = 'reversal'), 2::bigint, 'and nothing was written');
-- Reversals themselves cannot be reversed
select throws_like($$select public.reverse_transaction('30000000-0000-0000-0000-000000000005',(select id from public.transactions where transaction_type = 'reversal' limit 1),'undo undo')$$, '%TRANSACTION_TYPE_CANNOT_BE_REVERSED_HERE%', 'a reversal cannot be reversed');

-- Overdraft policy applies: money already spent can still be reversed out, leaving the account flagged
select public.post_transaction('10000000-0000-0000-0000-000000000009','a2000000-0000-0000-0000-000000000002',400,'expense','spent most of it',now());
select lives_ok($$select public.reverse_transfer('30000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-000000000002','changed my mind')$$, 'a transfer whose money was partly spent can still be reversed');
select is(public.get_account_balance('a2000000-0000-0000-0000-000000000002'), -400::bigint, 'cash is overdrawn');
select is((select is_overdrawn from public.account_balances where account_id = 'a2000000-0000-0000-0000-000000000002'), true, 'and flagged as such');

-- Consistency with the balance function after all of that
select is(
  (select a.opening_balance + coalesce(sum(e.signed_amount), 0) from public.financial_accounts a left join public.ledger_entries e on e.account_id = a.id where a.id = 'a1000000-0000-0000-0000-000000000001' group by a.opening_balance)::bigint,
  public.get_account_balance('a1000000-0000-0000-0000-000000000001'),
  'bank: opening + sum(signed_amount) equals get_account_balance');
select is(
  (select a.opening_balance + coalesce(sum(e.signed_amount), 0) from public.financial_accounts a left join public.ledger_entries e on e.account_id = a.id where a.id = 'a2000000-0000-0000-0000-000000000002' group by a.opening_balance)::bigint,
  public.get_account_balance('a2000000-0000-0000-0000-000000000002'),
  'cash: opening + sum(signed_amount) equals get_account_balance');

-- Isolation and access ----------------------------------------------------------------------------------------
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
select throws_like($$select public.reverse_transfer('30000000-0000-0000-0000-000000000007','20000000-0000-0000-0000-000000000001','not mine')$$, '%TRANSFER_NOT_FOUND%', 'another user cannot reverse the transfer');

select set_config('request.jwt.claim.sub', '', true);
select set_config('request.jwt.claims', '', true);
reset role;
set local role anon;
select throws_like($$select public.reverse_transfer(gen_random_uuid(), gen_random_uuid(), 'anon try')$$, '%permission denied for function%', 'anon cannot call reverse_transfer');
reset role;
set local role authenticated;
select throws_like($$select public.reverse_transfer(gen_random_uuid(), gen_random_uuid(), 'no identity')$$, '%AUTHENTICATION_REQUIRED%', 'a missing identity is rejected');

-- Read-only while deletion is pending -----------------------------------------------------------------------------
reset role;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;
select public.create_account_transfer('20000000-0000-0000-0000-000000000003','a1000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002',100,'pending test',now());
select public.request_account_deletion();
select throws_like($$select public.reverse_transfer('30000000-0000-0000-0000-000000000008','20000000-0000-0000-0000-000000000003','while pending')$$, '%ACCOUNT_DELETION_PENDING%', 'reversal is blocked while deletion is pending');
select is((select count(*) from public.transactions where reversal_of_id in (select id from public.transactions where description = 'pending test')), 0::bigint, 'and wrote nothing');
select public.cancel_account_deletion();

-- Profile backfill ------------------------------------------------------------------------------------------------------
reset role;
select is((select count(*) from public.profiles where id in ('aaaaaaaa-0000-0000-0000-000000000001'::uuid, 'bbbbbbbb-0000-0000-0000-000000000002'::uuid)), 2::bigint, 'both users have profiles from the trigger');
delete from public.profiles where id = 'bbbbbbbb-0000-0000-0000-000000000002';
update auth.users set raw_user_meta_data = '{"full_name":"Bea Backfilled"}' where id = 'bbbbbbbb-0000-0000-0000-000000000002';
select is((select count(*) from public.profiles where id in ('aaaaaaaa-0000-0000-0000-000000000001'::uuid, 'bbbbbbbb-0000-0000-0000-000000000002'::uuid)), 1::bigint, 'a profile is missing');
select is(public.backfill_profiles(), 1::integer, 'the backfill creates exactly the missing profile');
select is((select full_name from public.profiles where id = 'bbbbbbbb-0000-0000-0000-000000000002'), 'Bea Backfilled', 'using the name from the sign-up metadata');
select is((select currency from public.profiles where id = 'bbbbbbbb-0000-0000-0000-000000000002'), 'RWF', 'with the default currency');
select is((select onboarding_completed from public.profiles where id = 'bbbbbbbb-0000-0000-0000-000000000002'), false, 'and onboarding not yet done');
select is(public.backfill_profiles(), 0::integer, 'running it again changes nothing');
select is((select count(*) from public.profiles where id in ('aaaaaaaa-0000-0000-0000-000000000001'::uuid, 'bbbbbbbb-0000-0000-0000-000000000002'::uuid)), 2::bigint, 'still one profile per user');

set local role authenticated;
select throws_like($$select public.backfill_profiles()$$, '%permission denied for function%', 'clients cannot run the backfill');
reset role;
set local role anon;
select throws_like($$select public.backfill_profiles()$$, '%permission denied for function%', 'anon cannot run the backfill');

select * from finish();
rollback;
