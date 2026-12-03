-- pgTAP: debts.
-- Dates are relative to "today" in Kigali, so the test does not depend on when it runs.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

create temp table d as
select (now() at time zone 'Africa/Kigali')::date as today;
grant all on d to anon, authenticated;
create temp table ids (name text primary key, id uuid);
grant all on ids to anon, authenticated;
do $$
begin
  if pg_my_temp_schema() <> 0 then
    execute 'grant all on all tables in schema pg_temp to anon, authenticated';
    execute 'grant all on all sequences in schema pg_temp to anon, authenticated';
  end if;
end $$;

create function pg_temp.debt_field(p_id uuid, p_col text) returns text language sql as $$
  select g ->> p_col from jsonb_array_elements(public.get_debts() -> 'debts') g where g ->> 'id' = p_id::text
$$;

insert into auth.users (id) values
  ('aaaaaaaa-0000-0000-0000-000000000001'),
  ('bbbbbbbb-0000-0000-0000-000000000002'),
  ('cccccccc-0000-0000-0000-000000000003');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;

insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Bank', 'bank', 1000000),
  ('a2000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-000000000001', 'Cash', 'cash', 50000);

-- ======================================================================================================
-- Due dates
-- ======================================================================================================
reset role;
create temp table expected_due as select public.debt_next_due(5, (select today from d)) as due;
grant all on expected_due to anon, authenticated;
select is(public.debt_next_due(null, date '2027-01-10'), null, 'no due day means no due date');
select is(public.debt_next_due(15, date '2027-01-10'), date '2027-01-15', 'a due day later this month is this month');
select is(public.debt_next_due(10, date '2027-01-10'), date '2027-01-10', 'a due day that is today is today');
select is(public.debt_next_due(5, date '2027-01-10'), date '2027-02-05', 'one already past moves to next month');
select is(public.debt_next_due(31, date '2027-02-10'), date '2027-02-28', 'the 31st falls on the last day of a short month');
select is(public.debt_next_due(31, date '2028-02-10'), date '2028-02-29', 'including 29 February in a leap year');
select is(public.debt_next_due(30, date '2027-01-31'), date '2027-02-28', 'rolling past the end of a month clamps too');
select is(public.debt_next_due(5, date '2027-12-20'), date '2028-01-05', 'and rolls over the year');

set local role authenticated;

-- ======================================================================================================
-- Creating a debt
-- ======================================================================================================
select is(public.get_debts() -> 'debts', '[]'::jsonb, 'no debts to begin with');
select is((public.get_debts() ->> 'today')::date, (select today from d), 'today is in the profile''s time zone');

insert into ids select 'loan', public.create_debt('  Bank loan  ', ' Equity Bank ', 500000, 50000, 5);
select is((select name from public.debts where id = (select id from ids where name = 'loan')), 'Bank loan', 'the name is trimmed');
select is((select creditor from public.debts where id = (select id from ids where name = 'loan')), 'Equity Bank', 'so is the creditor');
select is(pg_temp.debt_field((select id from ids where name = 'loan'), 'balance'), '500000', 'the balance starts at the starting balance');
select is(pg_temp.debt_field((select id from ids where name = 'loan'), 'is_paid_off'), 'false', 'not paid off');
select is(pg_temp.debt_field((select id from ids where name = 'loan'), 'minimum_payment'), '50000', 'the minimum payment is kept');
select is(pg_temp.debt_field((select id from ids where name = 'loan'), 'next_due_date')::date,
          (select due from expected_due), 'the next due date comes from the due day');
insert into ids select 'friend', public.create_debt('Friend', null, 20000);
select is(pg_temp.debt_field((select id from ids where name = 'friend'), 'creditor'), null, 'a creditor is optional');
select is(pg_temp.debt_field((select id from ids where name = 'friend'), 'next_due_date'), null, 'and so is a due day');
select is((select count(*) from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 0::bigint, 'creating a debt posts nothing');

select throws_like($$select public.create_debt('   ', null, 1)$$, '%INVALID_NAME%', 'a blank name is refused');
select throws_like($$select public.create_debt(repeat('x',81), null, 1)$$, '%INVALID_NAME%', 'a name over 80 characters is refused');
select throws_like($$select public.create_debt('X', repeat('x',81), 1)$$, '%INVALID_NAME%', 'and a creditor over 80');
select throws_like($$select public.create_debt('X', null, 0)$$, '%INVALID_AMOUNT%', 'the balance must be above zero');
select throws_like($$select public.create_debt('X', null, null)$$, '%INVALID_AMOUNT%', 'and present');
select throws_like($$select public.create_debt('X', null, 100, 0)$$, '%INVALID_AMOUNT%', 'a minimum payment of zero is refused');
select throws_like($$select public.create_debt('X', null, 100, null, 0)$$, '%INVALID_DUE_DAY%', 'due day 0 is refused');
select throws_like($$select public.create_debt('X', null, 100, null, 32)$$, '%INVALID_DUE_DAY%', 'and 32');
select is((select count(*) from public.debts where name = 'X'), 0::bigint, 'nothing was created by the refused calls');

-- ======================================================================================================
-- Paying: one ledger expense, split into principal, interest and fees
-- ======================================================================================================
create temp table before_figures as
select (select current_balance::bigint from public.account_balances where account_id = 'a1000000-0000-0000-0000-000000000001') as bank;
grant all on before_figures to anon, authenticated;

insert into ids select 'pay1', public.record_debt_payment(
  '11111111-1111-1111-1111-111111111111', (select id from ids where name = 'loan'),
  'a1000000-0000-0000-0000-000000000001', 40000, 8000, 2000, (select today from d), 'March');
select is(pg_temp.debt_field((select id from ids where name = 'loan'), 'balance'), '460000', 'only the principal reduces the balance');
select is(pg_temp.debt_field((select id from ids where name = 'loan'), 'interest_paid'), '8000', 'interest is shown separately');
select is(pg_temp.debt_field((select id from ids where name = 'loan'), 'fees_paid'), '2000', 'and so are fees');
select is(pg_temp.debt_field((select id from ids where name = 'loan'), 'principal_paid'), '40000', 'principal paid is totalled');
select is(pg_temp.debt_field((select id from ids where name = 'loan'), 'last_payment_on')::date, (select today from d), 'the last payment date is shown');
select is((select count(*) from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 1::bigint, 'one ledger entry was posted');
select is((select amount::bigint from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 50000::bigint, 'for the whole amount paid');
select is((select transaction_type from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 'expense', 'as an expense');
select is((select current_balance::bigint from public.account_balances where account_id = 'a1000000-0000-0000-0000-000000000001'),
          (select bank from before_figures) - 50000, 'the account balance fell by the whole payment');

-- Retrying
select is(public.record_debt_payment('11111111-1111-1111-1111-111111111111', (select id from ids where name = 'loan'),
          'a1000000-0000-0000-0000-000000000001', 40000, 8000, 2000, (select today from d), 'March'),
          (select id from ids where name = 'pay1'), 'a retry returns the same payment');
select is((select count(*) from public.debt_payments where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 1::bigint, 'and records nothing more');
select is((select count(*) from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 1::bigint, 'nor a second ledger entry');
select is(pg_temp.debt_field((select id from ids where name = 'loan'), 'balance'), '460000', 'the balance did not move again');
select throws_like($$select public.record_debt_payment('11111111-1111-1111-1111-111111111111', (select id from ids where name = 'loan'),
          'a1000000-0000-0000-0000-000000000001', 45000, 8000, 2000, (select today from d), 'March')$$,
          '%IDEMPOTENCY_KEY_REUSED%', 'the same operation with another split is refused');
select throws_like($$select public.record_debt_payment('11111111-1111-1111-1111-111111111111', (select id from ids where name = 'loan'),
          'a1000000-0000-0000-0000-000000000001', 40000, 10000, 0, (select today from d), 'March')$$,
          '%IDEMPOTENCY_KEY_REUSED%', 'even when the total is the same');
select throws_like($$select public.record_debt_payment('11111111-1111-1111-1111-111111111111', (select id from ids where name = 'friend'),
          'a1000000-0000-0000-0000-000000000001', 40000, 8000, 2000, (select today from d), 'March')$$,
          '%IDEMPOTENCY_KEY_REUSED%', 'or for another debt');

-- Interest and fees only
select lives_ok($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'loan'),
          'a1000000-0000-0000-0000-000000000001', 0, 3000, 0, (select today from d))$$, 'a payment of only interest is allowed');
select is(pg_temp.debt_field((select id from ids where name = 'loan'), 'balance'), '460000', 'it leaves the balance alone');
select is(pg_temp.debt_field((select id from ids where name = 'loan'), 'interest_paid'), '11000', 'and adds to interest paid');

-- Validation
select throws_like($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'loan'),
          'a1000000-0000-0000-0000-000000000001', 0, 0, 0, (select today from d))$$, '%INVALID_AMOUNT%', 'a payment of nothing is refused');
select throws_like($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'loan'),
          'a1000000-0000-0000-0000-000000000001', -1, 10, 0, (select today from d))$$, '%INVALID_AMOUNT%', 'a negative part is refused');
select throws_like($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'loan'),
          'a1000000-0000-0000-0000-000000000001', 100, null, 0, (select today from d))$$, '%INVALID_AMOUNT%', 'a missing part is refused');
select throws_like($$select public.record_debt_payment(null, (select id from ids where name = 'loan'),
          'a1000000-0000-0000-0000-000000000001', 100, 0, 0, (select today from d))$$, '%OPERATION_ID_REQUIRED%', 'an operation id is required');
select throws_like($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'loan'),
          'a1000000-0000-0000-0000-000000000001', 100, 0, 0, (select today + 1 from d))$$, '%INVALID_DATE%', 'a date in the future is refused');
select throws_like($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'loan'),
          'a1000000-0000-0000-0000-000000000001', 100, 0, 0, date '1999-12-31')$$, '%INVALID_DATE%', 'and one before 2000');
select throws_like($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'loan'),
          'a1000000-0000-0000-0000-000000000001', 100, 0, 0, (select today from d), repeat('x',201))$$, '%INPUT_TOO_LONG%', 'a long note is refused');
select throws_like($$select public.record_debt_payment(gen_random_uuid(), gen_random_uuid(),
          'a1000000-0000-0000-0000-000000000001', 100, 0, 0, (select today from d))$$, '%DEBT_NOT_FOUND%', 'an unknown debt is refused');
select throws_like($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'loan'),
          gen_random_uuid(), 100, 0, 0, (select today from d))$$, '%ACCOUNT_NOT_FOUND_OR_NOT_OWNED%', 'an unknown account is refused');
select is((select count(*) from public.debt_payments where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 2::bigint, 'the refused calls recorded nothing');
select is((select count(*) from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 2::bigint, 'and posted nothing');

-- No overpaying
select throws_like($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'loan'),
          'a1000000-0000-0000-0000-000000000001', 460001, 0, 0, (select today from d))$$, '%DEBT_OVERPAYMENT%', 'principal above the balance is refused');
select throws_like($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'friend'),
          'a1000000-0000-0000-0000-000000000001', 20001, 0, 0, (select today from d))$$, '%DEBT_OVERPAYMENT%', 'on any debt');
select is((select count(*) from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 2::bigint, 'nothing was posted for the refused overpayment');

-- Paying off
select lives_ok($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'friend'),
          'a2000000-0000-0000-0000-000000000002', 20000, 0, 0, (select today from d))$$, 'paying the exact balance is allowed');
select is(pg_temp.debt_field((select id from ids where name = 'friend'), 'balance'), '0', 'the balance is zero');
select is(pg_temp.debt_field((select id from ids where name = 'friend'), 'is_paid_off'), 'true', 'and the debt is paid off');
select lives_ok($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'friend'),
          'a2000000-0000-0000-0000-000000000002', 0, 0, 500, (select today from d))$$, 'a late fee can still be recorded once paid off');
select throws_like($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'friend'),
          'a2000000-0000-0000-0000-000000000002', 1, 0, 0, (select today from d))$$, '%DEBT_OVERPAYMENT%', 'but no more principal');

-- ======================================================================================================
-- Reversing a payment in Activity reopens the debt
-- ======================================================================================================
insert into ids select 'tx_friend', transaction_id from public.debt_payments
 where debt_id = (select id from ids where name = 'friend') and principal = 20000;
select lives_ok($$select public.reverse_transaction(gen_random_uuid(), (select id from ids where name = 'tx_friend'), 'paid by mistake')$$, 'the ledger entry can be reversed');
select is(pg_temp.debt_field((select id from ids where name = 'friend'), 'balance'), '20000', 'the balance goes back up');
select is(pg_temp.debt_field((select id from ids where name = 'friend'), 'is_paid_off'), 'false', 'and the debt is open again');
select is(pg_temp.debt_field((select id from ids where name = 'friend'), 'principal_paid'), '0', 'the reversed principal no longer counts');
select is(pg_temp.debt_field((select id from ids where name = 'friend'), 'fees_paid'), '500', 'while a fee that was not reversed still does');
select is((select count(*) from jsonb_array_elements(public.get_debt_payments((select id from ids where name = 'friend'))) p where (p ->> 'counts') = 'false'),
          1::bigint, 'the history lists it flagged as no longer counting');
select is(jsonb_array_length(public.get_debt_payments((select id from ids where name = 'friend'))), 2, 'and still lists both payments');

-- ======================================================================================================
-- History
-- ======================================================================================================
select is((public.get_debt_payments((select id from ids where name = 'loan')) -> 0 ->> 'total')::bigint, 3000::bigint, 'the history is newest first and shows the total');
select is((public.get_debt_payments((select id from ids where name = 'loan')) -> 1 ->> 'principal')::bigint, 40000::bigint, 'with the split of each payment');
select is(public.get_debt_payments((select id from ids where name = 'loan')) -> 1 ->> 'note', 'March', 'and the note');
select is(jsonb_array_length(public.get_debt_payments((select id from ids where name = 'loan'), 1)), 1, 'the history can be limited');
select throws_like($$select public.get_debt_payments(gen_random_uuid())$$, '%DEBT_NOT_FOUND%', 'an unknown debt has no history');

-- ======================================================================================================
-- Updating and archiving
-- ======================================================================================================
select lives_ok($$select public.update_debt((select id from ids where name = 'loan'), 'Loan', 'Equity', 600000, null, null)$$, 'a debt can be edited');
select is(pg_temp.debt_field((select id from ids where name = 'loan'), 'balance'), '560000', 'a larger starting balance raises the balance');
select is(pg_temp.debt_field((select id from ids where name = 'loan'), 'minimum_payment'), null, 'details can be cleared');
select throws_like($$select public.update_debt((select id from ids where name = 'loan'), 'Loan', 'Equity', 39999)$$, '%DEBT_BALANCE_BELOW_PAID%', 'the starting balance cannot fall below what was paid');
select throws_like($$select public.update_debt((select id from ids where name = 'loan'), ' ', null, 600000)$$, '%INVALID_NAME%', 'a blank name is refused');
select throws_like($$select public.update_debt((select id from ids where name = 'loan'), 'Loan', null, 0)$$, '%INVALID_AMOUNT%', 'and a zero balance');
select throws_like($$select public.update_debt((select id from ids where name = 'loan'), 'Loan', null, 1, null, 40)$$, '%INVALID_DUE_DAY%', 'and a bad due day');
select throws_like($$select public.update_debt(gen_random_uuid(), 'Loan', null, 1000)$$, '%DEBT_NOT_FOUND%', 'an unknown debt is refused');
select is((select count(*) from public.audit_logs where entity_id = (select id from ids where name = 'loan') and action = 'debt.updated'), 1::bigint, 'the change is audited');

select lives_ok($$select public.set_debt_archived((select id from ids where name = 'loan'), true)$$, 'a debt can be archived');
select is(pg_temp.debt_field((select id from ids where name = 'loan'), 'is_archived'), 'true', 'it is flagged archived');
select throws_like($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'loan'),
          'a1000000-0000-0000-0000-000000000001', 100, 0, 0, (select today from d))$$, '%DEBT_ARCHIVED%', 'an archived debt takes no payments');
select throws_like($$select public.update_debt((select id from ids where name = 'loan'), 'Loan', null, 600000)$$, '%DEBT_ARCHIVED%', 'and no changes');
select is(public.record_debt_payment('11111111-1111-1111-1111-111111111111', (select id from ids where name = 'loan'),
          'a1000000-0000-0000-0000-000000000001', 40000, 8000, 2000, (select today from d), 'March'),
          (select id from ids where name = 'pay1'), 'but a retry of an earlier payment still answers');
select lives_ok($$select public.set_debt_archived((select id from ids where name = 'loan'), true)$$, 'archiving twice does nothing');
select is((select count(*) from public.audit_logs where entity_id = (select id from ids where name = 'loan') and action = 'debt.archived'), 1::bigint, 'and is audited once');
select lives_ok($$select public.set_debt_archived((select id from ids where name = 'loan'), false)$$, 'it can be brought back');
select lives_ok($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'loan'),
          'a1000000-0000-0000-0000-000000000001', 100, 0, 0, (select today from d))$$, 'and takes payments again');
select throws_like($$select public.set_debt_archived(gen_random_uuid(), true)$$, '%DEBT_NOT_FOUND%', 'archiving an unknown debt is refused');

-- ======================================================================================================
-- Append-only
-- ======================================================================================================
reset role;
select throws_like($$update public.debt_payments set principal = 1$$, '%LEDGER_IMMUTABLE%', 'payments cannot be rewritten');
select throws_like($$delete from public.debt_payments$$, '%LEDGER_IMMUTABLE%', 'or deleted');
set local role authenticated;
select throws_like($$insert into public.debts (user_id, name, starting_balance) values ('aaaaaaaa-0000-0000-0000-000000000001', 'Direct', 1)$$, '%permission denied%', 'a client cannot write the table directly');

-- ======================================================================================================
-- Another user sees and changes nothing
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('b1000000-0000-0000-0000-000000000001', 'bbbbbbbb-0000-0000-0000-000000000002', 'B bank', 'bank', 100000);
select is(public.get_debts() -> 'debts', '[]'::jsonb, 'another user sees no debts');
select is((select count(*) from public.debts), 0::bigint, 'nor in the table');
select is((select count(*) from public.debt_payments), 0::bigint, 'nor payments');
select throws_like($$select public.get_debt_payments((select id from ids where name = 'loan'))$$, '%DEBT_NOT_FOUND%', 'nor the history');
select throws_like($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'loan'),
          'b1000000-0000-0000-0000-000000000001', 100, 0, 0, (select today from d))$$, '%DEBT_NOT_FOUND%', 'cannot pay it');
select throws_like($$select public.update_debt((select id from ids where name = 'loan'), 'Mine', null, 1000)$$, '%DEBT_NOT_FOUND%', 'cannot change it');
select throws_like($$select public.set_debt_archived((select id from ids where name = 'loan'), true)$$, '%DEBT_NOT_FOUND%', 'or archive it');
select throws_like($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'friend'),
          'a1000000-0000-0000-0000-000000000001', 100, 0, 0, (select today from d))$$, '%DEBT_NOT_FOUND%', 'and cannot use another debt with their own account');

-- ======================================================================================================
-- Permissions
-- ======================================================================================================
select is(has_function_privilege('authenticated', 'public.debt_balance(uuid, uuid)', 'execute'), false, 'internal helpers are not callable by clients');
select is(has_function_privilege('authenticated', 'public.debt_principal_paid(uuid, uuid)', 'execute'), false, 'including the principal total');
select is(has_function_privilege('authenticated', 'public.debt_payment_counts(uuid, uuid)', 'execute'), false, 'and the counting rule');
select is(has_function_privilege('anon', 'public.record_debt_payment(uuid, uuid, uuid, bigint, bigint, bigint, date, text)', 'execute'), false, 'anon cannot pay');
select is(has_function_privilege('authenticated', 'public.record_debt_payment(uuid, uuid, uuid, bigint, bigint, bigint, date, text)', 'execute'), true, 'a signed-in user can');

set local role anon;
select throws_like($$select public.get_debts()$$, '%permission denied for function%', 'anon cannot read debts');
select throws_like($$select public.create_debt('X', null, 1)$$, '%permission denied for function%', 'anon cannot create one');
select throws_like($$select public.get_debt_payments(gen_random_uuid())$$, '%permission denied for function%', 'anon cannot read payments');
select throws_like($$select count(*) from public.debts$$, '%permission denied for table%', 'anon cannot read the table');

-- ======================================================================================================
-- Read-only while account deletion is pending (user A)
-- ======================================================================================================
reset role;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;
select public.request_account_deletion();
select is(jsonb_array_length(public.get_debts() -> 'debts') > 0, true, 'reading still works');
select is(jsonb_array_length(public.get_debt_payments((select id from ids where name = 'loan'))) > 0, true, 'so does the history');
select throws_like($$select public.create_debt('X', null, 1)$$, '%ACCOUNT_DELETION_PENDING%', 'creating is blocked');
select throws_like($$select public.update_debt((select id from ids where name = 'loan'), 'Loan', null, 600000)$$, '%ACCOUNT_DELETION_PENDING%', 'changing is blocked');
select throws_like($$select public.set_debt_archived((select id from ids where name = 'loan'), true)$$, '%ACCOUNT_DELETION_PENDING%', 'archiving is blocked');
select throws_like($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'loan'),
          'a1000000-0000-0000-0000-000000000001', 100, 0, 0, (select today from d))$$, '%ACCOUNT_DELETION_PENDING%', 'paying is blocked');
select public.cancel_account_deletion();
select lives_ok($$select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'loan'),
          'a1000000-0000-0000-0000-000000000001', 100, 0, 0, (select today from d))$$, 'and it works again after cancelling');

-- ======================================================================================================
-- Limits, and removal with the account (user C)
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', true);
select set_config('request.jwt.claims', '{"sub":"cccccccc-0000-0000-0000-000000000003"}', true);
insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('c1000000-0000-0000-0000-000000000001', 'cccccccc-0000-0000-0000-000000000003', 'C bank', 'bank', 100000);
insert into ids select 'cdebt', public.create_debt('C debt', null, 1000);
select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'cdebt'),
  'c1000000-0000-0000-0000-000000000001', 400, 10, 0, (select today from d));

reset role;
insert into public.debts (user_id, name, starting_balance)
select 'cccccccc-0000-0000-0000-000000000003', 'Filler ' || n, 1 from generate_series(1, 49) n;
set local role authenticated;
select throws_like($$select public.create_debt('One too many', null, 1)$$, '%TOO_MANY_DEBTS%', 'there is a limit of 50 debts');
select lives_ok($$select public.set_debt_archived((select id from public.debts where name = 'Filler 1'),true)$$, 'archiving frees a place');
select lives_ok($$select public.create_debt('Fits now', null, 1)$$, 'so another fits');
select throws_like($$select public.set_debt_archived((select id from public.debts where name = 'Filler 1'),false)$$, '%TOO_MANY_DEBTS%', 'and bringing one back is limited too');

select public.request_account_deletion();
reset role;
update public.profiles set deletion_requested_at = now() - interval '31 days', deletion_scheduled_for = now() - interval '1 day' where id = 'cccccccc-0000-0000-0000-000000000003';
select is(public.purge_deleted_accounts(), 1::integer, 'the purge removes the user');
select is((select count(*) from public.debts where user_id = 'cccccccc-0000-0000-0000-000000000003'), 0::bigint, 'and their debts');
select is((select count(*) from public.debt_payments where user_id = 'cccccccc-0000-0000-0000-000000000003'), 0::bigint, 'and payments');
select is((select count(*) from public.debts where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 2::bigint, 'while other users are untouched');

select * from finish();
rollback;
