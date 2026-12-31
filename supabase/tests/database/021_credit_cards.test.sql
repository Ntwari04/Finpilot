-- pgTAP: credit card accounts and editing an account (migration 027).
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users (id) values
  ('aaaaaaaa-0000-0000-0000-000000000001'),
  ('bbbbbbbb-0000-0000-0000-000000000002');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;

insert into public.financial_accounts (id, user_id, name, account_type, opening_balance, credit_limit, due_day) values
  ('c1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Card', 'credit_card', -20000, 100000,
   extract(day from (now() at time zone 'Africa/Kigali') + interval '1 day')::int);
insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Wallet', 'cash', 50000);

select is(public.get_account_balance('c1000000-0000-0000-0000-000000000001'), -20000::bigint, 'what is owed is a balance below zero');
select is((select is_overdrawn from public.account_balances where account_id = 'c1000000-0000-0000-0000-000000000001'), false, 'and is not called overdrawn');
select throws_ok($$update public.financial_accounts set due_day = 40 where id = 'c1000000-0000-0000-0000-000000000001'$$, '42501', null, 'card fields cannot be written directly');
select throws_ok($$insert into public.financial_accounts (user_id, name, account_type, credit_limit) values ('aaaaaaaa-0000-0000-0000-000000000001', 'X', 'cash', 5)$$, '23514', null, 'only a card has a limit');

select public.generate_my_notifications();
select is((select count(*) from public.notifications where kind = 'card_due'), 1::bigint, 'a payment due tomorrow is reminded');
select public.generate_my_notifications();
select is((select count(*) from public.notifications where kind = 'card_due'), 1::bigint, 'once only');

select lives_ok($$select public.update_account('a1000000-0000-0000-0000-000000000001', 'Visa', 'BK', 'credit_card', 300000, 15)$$, 'an account can be edited into a card');
select is((select name || '|' || provider || '|' || account_type || '|' || credit_limit || '|' || due_day from public.financial_accounts where id = 'a1000000-0000-0000-0000-000000000001'), 'Visa|BK|credit_card|300000|15', 'with every field saved');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 50000::bigint, 'and the balance untouched');
select lives_ok($$select public.update_account('a1000000-0000-0000-0000-000000000001', 'Wallet', '', 'cash', 300000, 15)$$, 'and back');
select is((select credit_limit from public.financial_accounts where id = 'a1000000-0000-0000-0000-000000000001'), null::bigint, 'dropping the card fields');
select throws_ok($$select public.update_account('a1000000-0000-0000-0000-000000000001', '  ', null, 'cash')$$, '22023', 'INVALID_ARGUMENT', 'a name is required');
select throws_ok($$select public.update_account('a1000000-0000-0000-0000-000000000001', 'W', null, 'gold')$$, '23514', null, 'an unknown type is refused');

select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
select throws_ok($$select public.update_account('a1000000-0000-0000-0000-000000000001', 'Mine', null, 'cash')$$, '42501', 'ACCOUNT_NOT_FOUND_OR_NOT_OWNED', 'another person cannot edit it');

reset role;
select is(public.next_day_of_month(31, date '2027-02-01'), date '2027-02-28', 'a short month uses its last day');
select is(public.next_day_of_month(5, date '2026-12-31'), date '2027-01-05', 'the year rolls over');

select * from finish();
rollback;
