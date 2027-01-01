-- pgTAP: message capture (migration 025). A key can only add PENDING items for its owner.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

create temp table k (name text primary key, key text);
grant all on k to anon, authenticated, service_role;
do $$
begin
  if pg_my_temp_schema() <> 0 then
    execute 'grant usage on schema ' || pg_my_temp_schema()::regnamespace || ' to anon, authenticated, service_role';
  end if;
end $$;
create function pg_temp.hash(p_name text) returns text language sql as
$$ select encode(sha256(convert_to(key, 'UTF8')), 'hex') from k where name = p_name $$;
create function pg_temp.send(p_name text, p_fp text) returns text language sql as
$$ select public.submit_message_transaction(pg_temp.hash(p_name), 'm_money', 1500, 'out', 'Shop', now(), p_fp) $$;

insert into auth.users (id) values
  ('aaaaaaaa-0000-0000-0000-000000000001'),
  ('bbbbbbbb-0000-0000-0000-000000000002');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;
select throws_ok($$select public.create_message_key()$$, '55000', 'FEATURE_DISABLED', 'no key while the flag is off');
select is((public.get_message_key_status() ->> 'enabled')::boolean, false, 'and the app is told it is off');

reset role;
update public.feature_flags set enabled = true where name = 'sms_detection';
set local role authenticated;
insert into k values ('first', public.create_message_key());
select matches((select key from k where name = 'first'), '^fpm_[0-9a-f]{64}$', 'the key has the expected shape');
select throws_ok($$select * from public.message_keys$$, '42501', null, 'the key table cannot be read, even by its owner');
select throws_ok($$select pg_temp.send('first', 'mm:ft:1000001')$$, '42501', null, 'a signed-in user cannot call the receiver function');

reset role;
select is((select count(*) from public.message_keys where key_hash = (select key from k where name = 'first')), 0::bigint, 'the key itself is not stored');

set local role service_role;
select is(pg_temp.send('first', 'mm:ft:1000001'), 'saved', 'the receiver saves an item');
select is(pg_temp.send('first', 'mm:ft:1000001'), 'duplicate', 'the same message again adds nothing');
select throws_ok($$select public.submit_message_transaction(repeat('0', 64), 'm_money', 1, 'out', null, now(), 'mm:ft:2000002')$$, '28000', 'UNKNOWN_KEY', 'an unknown key is refused');
select throws_ok($$select public.submit_message_transaction(pg_temp.hash('first'), 'other', 1, 'out', null, now(), 'mm:ft:2000003')$$, '22023', 'INVALID_SOURCE', 'an unknown sender is refused');

reset role;
set local role authenticated;
select is((select count(*) from public.get_detected_transactions('pending') where source = 'm_money' and amount = 1500), 1::bigint, 'the owner sees one pending item with its sender');
select is((select count(*) from public.transactions), 0::bigint, 'and nothing is in the ledger');
select isnt(public.get_message_key_status() ->> 'last_used_at', null, 'the app can show when the key was last used');

select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
select is((select count(*) from public.get_detected_transactions('pending')), 0::bigint, 'another person sees nothing');
select is(public.get_message_key_status() ->> 'created_at', null, 'and has no key');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
insert into k values ('second', public.create_message_key());
reset role;
set local role service_role;
select throws_ok($$select pg_temp.send('first', 'mm:ft:3000003')$$, '28000', 'UNKNOWN_KEY', 'a new key replaces the old one');
select is(pg_temp.send('second', 'mm:ft:3000003'), 'saved', 'the new key works');

reset role;
set local role authenticated;
select lives_ok($$select public.revoke_message_key()$$, 'capture can be turned off');
reset role;
set local role service_role;
select throws_ok($$select pg_temp.send('second', 'mm:ft:4000004')$$, '28000', 'UNKNOWN_KEY', 'a revoked key is refused');

-- ======================================================================================================
-- Automatic adding
-- ======================================================================================================
reset role;
set local role authenticated;
insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a2000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'MoMo', 'mobile_money', 100000);
insert into k values ('third', public.create_message_key());
select throws_ok($$select public.set_message_auto_add('m_money', 'a9000000-0000-0000-0000-000000000009')$$, '42501', 'ACCOUNT_NOT_FOUND_OR_NOT_OWNED', 'only your own account can be chosen');
select lives_ok($$select public.set_message_auto_add('m_money', 'a2000000-0000-0000-0000-000000000001')$$, 'automatic adding can be switched on');
select is(public.get_message_key_status() -> 'auto_add' ->> 'm_money', 'a2000000-0000-0000-0000-000000000001', 'and the app is told which account');

reset role;
set local role service_role;
select set_config('request.jwt.claim.sub', '', true);
select set_config('request.jwt.claims', '', true);
select is(pg_temp.send('third', 'mm:ft:5000005'), 'added', 'a new payment is added');
select is(pg_temp.send('third', 'mm:ft:5000005'), 'duplicate', 'once only');
select is(coalesce(current_setting('request.jwt.claim.sub', true), ''), '', 'the receiver does not stay signed in as anyone');
select is(public.submit_message_transaction(pg_temp.hash('third'), 'm_money', 700, 'out', 'Old', now() - interval '3 days', 'mm:ft:6000006'),
          'saved', 'an older payment waits: the opening balance may include it');
select is(public.submit_message_transaction(pg_temp.hash('third'), 'bk', 800, 'out', 'Bank', now(), 'bk:ref:7000007'),
          'saved', 'a sender without a chosen account waits');

reset role;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;
select is(public.get_account_balance('a2000000-0000-0000-0000-000000000001'), 98500::bigint, 'the balance moved by exactly that payment');
select is((select count(*) from public.get_detected_transactions('confirmed') where auto_added), 1::bigint, 'and it is marked as added automatically');
select public.post_transaction(gen_random_uuid(), 'a2000000-0000-0000-0000-000000000001', 2000, 'expense', 'Typed in', now());
reset role;
set local role service_role;
select is(public.submit_message_transaction(pg_temp.hash('third'), 'm_money', 2000, 'out', 'Shop', now(), 'mm:ft:8000008'),
          'saved', 'something matching a hand-entered payment waits');

reset role;
set local role authenticated;
update public.financial_accounts set is_active = false where id = 'a2000000-0000-0000-0000-000000000001';
reset role;
set local role service_role;
select is(pg_temp.send('third', 'mm:ft:9000009'), 'saved', 'an archived account: the item waits instead');

reset role;
set local role authenticated;
select public.revoke_message_key();
select is(public.get_message_key_status() -> 'auto_add', '{}'::jsonb, 'turning capture off also switches automatic adding off');

-- ======================================================================================================
-- The balance a message reports
-- ======================================================================================================
reset role;
set local role authenticated;
insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a3000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'MoMo 2', 'mobile_money', 10000);
insert into k values ('fourth', public.create_message_key());
select public.set_message_auto_add('m_money', 'a3000000-0000-0000-0000-000000000001');
select is(public.get_message_balance_check('a3000000-0000-0000-0000-000000000001'), null, 'nothing to compare yet');
select throws_ok($$select public.set_message_balance('x', 'y', 1)$$, '42501', null, 'only the receiver records a reported balance');
reset role;
set local role service_role;
select pg_temp.send('fourth', 'mm:ft:1200012');
select public.set_message_balance(pg_temp.hash('fourth'), 'mm:ft:1200012', 7000);
reset role;
set local role authenticated;
select is((public.get_message_balance_check('a3000000-0000-0000-0000-000000000001') ->> 'reported')::bigint, 7000::bigint, 'the reported balance is returned');
select is((public.get_message_balance_check('a3000000-0000-0000-0000-000000000001') ->> 'calculated')::bigint, 8500::bigint, 'beside the calculated one');
select public.post_transaction(gen_random_uuid(), 'a3000000-0000-0000-0000-000000000001', 100, 'expense', 'Later', now() + interval '1 minute');
select is(public.get_message_balance_check('a3000000-0000-0000-0000-000000000001'), null, 'a later entry makes the old figure stale');

-- ======================================================================================================
-- BK account and card
-- ======================================================================================================
reset role;
set local role authenticated;
insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a4000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'BK', 'bank', 10000);
insert into public.financial_accounts (id, user_id, name, account_type, opening_balance, credit_limit) values
  ('a5000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'BK card', 'credit_card', -10000, 100000);
insert into k values ('fifth', public.create_message_key());
select public.set_message_auto_add('bk', 'a4000000-0000-0000-0000-000000000001');
select public.set_message_auto_add('bk_card', 'a5000000-0000-0000-0000-000000000001');
select public.create_account_transfer(gen_random_uuid(), 'a4000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', 3000, 'Card', now());
reset role;
set local role service_role;
select is(public.submit_message_transaction(pg_temp.hash('fifth'), 'bk', 900, 'in', 'Deposit', now(), 'bk:ref:AAAAAAAA1'),
          'saved', 'money arriving at the bank always waits');
select is(public.submit_message_transaction(pg_temp.hash('fifth'), 'bk', 3000, 'out', 'Card payment', now(), 'bk:ref:AAAAAAAA2'),
          'saved', 'something already recorded as a transfer waits');
select is(public.submit_message_transaction(pg_temp.hash('fifth'), 'bk_card', 5000, 'out', 'Cash withdrawal', now(), 'bkc:tx:202701010900-5000'),
          'added', 'a card withdrawal is added to the card');
select public.set_message_balance(pg_temp.hash('fifth'), 'bkc:tx:202701010900-5000', 88000);
reset role;
set local role authenticated;
select is(public.get_account_balance('a5000000-0000-0000-0000-000000000001'), -12000::bigint, 'the card owes the withdrawal on top');
select is((public.get_message_balance_check('a5000000-0000-0000-0000-000000000001') ->> 'reported')::bigint, -12000::bigint,
          'a card alert reports available credit, so what is owed is that less the limit');

select * from finish();
rollback;
