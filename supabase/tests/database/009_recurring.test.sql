-- pgTAP: recurring income and bills.
-- Dates are relative to "today" in Kigali, so the test does not depend on when it runs.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

create temp table d as
select (now() at time zone 'Africa/Kigali')::date as today;
grant all on d to anon, authenticated;
do $$
begin
  if pg_my_temp_schema() <> 0 then
    execute 'grant all on all tables in schema pg_temp to anon, authenticated';
    execute 'grant all on all sequences in schema pg_temp to anon, authenticated';
  end if;
end $$;


create function pg_temp.occ_field(p_id uuid, p_col text) returns text language sql as $$
  select o ->> p_col from jsonb_array_elements(public.get_recurring_overview() -> 'occurrences') o where o ->> 'id' = p_id::text
$$;

insert into auth.users (id) values
  ('aaaaaaaa-0000-0000-0000-000000000001'),
  ('bbbbbbbb-0000-0000-0000-000000000002'),
  ('cccccccc-0000-0000-0000-000000000003');

-- ======================================================================================================
-- Due dates: month ends, leap years, other frequencies (internal helper, called as the owner role)
-- ======================================================================================================
select is((select array_agg(x order by x) from public.recurring_due_dates('monthly', date '2027-01-31', date '2027-01-01', date '2027-05-31') x),
          array[date '2027-01-31', date '2027-02-28', date '2027-03-31', date '2027-04-30', date '2027-05-31'],
          'a monthly schedule on the 31st uses the last day of shorter months and returns to the 31st');
select is((select array_agg(x order by x) from public.recurring_due_dates('yearly', date '2028-02-29', date '2028-01-01', date '2032-12-31') x),
          array[date '2028-02-29', date '2029-02-28', date '2030-02-28', date '2031-02-28', date '2032-02-29'],
          'a yearly schedule on 29 February uses 28 February in other years');
select is((select array_agg(x order by x) from public.recurring_due_dates('quarterly', date '2027-01-31', date '2027-01-01', date '2027-12-31') x),
          array[date '2027-01-31', date '2027-04-30', date '2027-07-31', date '2027-10-31'],
          'quarterly');
select is((select array_agg(x order by x) from public.recurring_due_dates('weekly', date '2027-01-01', date '2027-01-01', date '2027-01-29') x),
          array[date '2027-01-01', date '2027-01-08', date '2027-01-15', date '2027-01-22', date '2027-01-29'],
          'weekly');
select is((select array_agg(x order by x) from public.recurring_due_dates('biweekly', date '2027-01-01', date '2027-01-02', date '2027-02-15') x),
          array[date '2027-01-15', date '2027-01-29', date '2027-02-12'],
          'biweekly, only inside the requested range');
select is((select count(*) from public.recurring_due_dates('monthly', date '2027-03-15', date '2027-01-01', date '2027-02-28')), 0::bigint,
          'nothing is due before the start date');

-- ======================================================================================================
-- User A: setup
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;

insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Bank', 'bank', 500000),
  ('a2000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-000000000001', 'Old', 'cash', 0);
create temp table ids (name text primary key, id uuid);
grant all on ids to anon, authenticated;

-- ======================================================================================================
-- Creating a bill
-- ======================================================================================================
select is(public.get_recurring_overview() -> 'items', '[]'::jsonb, 'no schedules to begin with');
select is(public.get_recurring_overview() -> 'occurrences', '[]'::jsonb, 'and nothing due');

insert into ids select 'rent', public.create_recurring_item('bill', '  Rent  ', 80000, 'monthly', (select today + 5 from d), 'a1000000-0000-0000-0000-000000000001',
  (select id from public.categories where is_system and name = 'Housing'));
create temp table occ as
select id, due_date from public.recurring_occurrences where item_id = (select id from ids where name = 'rent') order by due_date;
grant all on occ to anon, authenticated;

select is((select name from public.recurring_items where id = (select id from ids where name = 'rent')), 'Rent', 'the name is trimmed');
select is((select status from public.recurring_items where id = (select id from ids where name = 'rent')), 'active', 'new schedules are active');
select is((select count(*) from public.recurring_occurrences where item_id = (select id from ids where name = 'rent')), 2::bigint,
          'occurrences exist for the next 60 days: this month''s due date and the next');
select is((select min(due_date) from public.recurring_occurrences where item_id = (select id from ids where name = 'rent')), (select today + 5 from d), 'the first is the start date');
select is((select min(expected_amount) from public.recurring_occurrences where item_id = (select id from ids where name = 'rent')), 80000::bigint, 'each records what is expected');
select is((select count(*) from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001' and description = 'Rent'), 0::bigint, 'a schedule posts nothing');
select is((select current_balance::bigint from public.account_balances where account_id = 'a1000000-0000-0000-0000-000000000001'), 500000::bigint, 'and changes no balance');

select is((public.get_recurring_overview() -> 'items' -> 0 ->> 'next_due')::date, (select today + 5 from d), 'next due is reported');
select is(pg_temp.occ_field((select id from occ order by due_date limit 1), 'status'), 'upcoming', 'an unpaid future occurrence is upcoming');
select is((pg_temp.occ_field((select id from occ order by due_date limit 1), 'paid_amount')::bigint)::bigint, 0::bigint, 'with nothing paid');
select is((public.get_recurring_overview() ->> 'today')::date, (select today from d), 'today is in the profile''s time zone');

-- A start date in the past: nothing is created for the past, the first one is the next date on the schedule
insert into ids select 'salary', public.create_recurring_item('income', 'Salary', 50000, 'weekly', (select today - 3 from d), null,
  (select id from public.categories where is_system and category_type = 'income' order by name limit 1));
select is((select min(due_date) from public.recurring_occurrences where item_id = (select id from ids where name = 'salary')), (select today + 4 from d), 'a past start date is not backfilled');
select is((select count(*) from public.recurring_occurrences where item_id = (select id from ids where name = 'salary')), 9::bigint, 'weekly: nine dates in the next 60 days');

-- Starting today counts today
insert into ids select 'today', public.create_recurring_item('bill', 'Due today', 1000, 'yearly', (select today from d));
select is((select min(due_date) from public.recurring_occurrences where item_id = (select id from ids where name = 'today')), (select today from d), 'a bill that starts today is due today');

-- Month schedule: expected, never received
select is((public.get_month_schedule(date_trunc('month', (select today + 5 from d))::date) ->> 'scheduled_bills')::bigint >= 80000, true, 'the month schedule includes the bill');
select is(public.get_month_schedule(date_trunc('month', (select today + 5 from d))::date) ->> 'scheduled_income' is not null, true, 'and reports income');
select is((public.get_budget_status(date_trunc('month', (select today from d))::date) ->> 'received_income')::bigint, 0::bigint, 'expected income is never counted as received');
select throws_like($$select public.get_month_schedule(date '2027-01-15')$$, '%INVALID_MONTH%', 'a month must be the first day');
select throws_like($$select public.get_month_schedule(null)$$, '%INVALID_MONTH%', 'or given');
-- Far ahead, where no occurrences exist yet, the current schedule is projected
select is((public.get_month_schedule(date_trunc('month', (select today + 240 from d))::date) ->> 'scheduled_bills')::bigint, 80000::bigint, 'later months project the monthly bill once');
select is((public.get_month_schedule(date_trunc('month', (select today + 240 from d))::date) ->> 'scheduled_income')::bigint in (200000, 250000), true, 'and weekly income four or five times');

-- ======================================================================================================
-- Validation
-- ======================================================================================================
select throws_like($$select public.create_recurring_item('loan','X',1,'monthly',current_date)$$, '%INVALID_RECURRING_KIND%', 'kind must be income or bill');
select throws_like($$select public.create_recurring_item('bill','   ',1,'monthly',current_date)$$, '%INVALID_NAME%', 'a blank name is refused');
select throws_like($$select public.create_recurring_item('bill',repeat('x',81),1,'monthly',current_date)$$, '%INVALID_NAME%', 'a name over 80 characters is refused');
select throws_like($$select public.create_recurring_item('bill','X',0,'monthly',current_date)$$, '%INVALID_AMOUNT%', 'amount must be above zero');
select throws_like($$select public.create_recurring_item('bill','X',-5,'monthly',current_date)$$, '%INVALID_AMOUNT%', 'not negative');
select throws_like($$select public.create_recurring_item('bill','X',null,'monthly',current_date)$$, '%INVALID_AMOUNT%', 'and present');
select throws_like($$select public.create_recurring_item('bill','X',1,'daily',current_date)$$, '%INVALID_FREQUENCY%', 'frequency must be known');
select throws_like($$select public.create_recurring_item('bill','X',1,'monthly',(select today - 400 from d))$$, '%INVALID_START_DATE%', 'a start date more than a year back is refused');
select throws_like($$select public.create_recurring_item('bill','X',1,'monthly',(select today + 2000 from d))$$, '%INVALID_START_DATE%', 'and one more than three years ahead');
select throws_like($$select public.create_recurring_item('bill','X',1,'monthly',null)$$, '%INVALID_START_DATE%', 'a start date is required');
select throws_like($$select public.create_recurring_item('bill','X',1,'monthly',current_date,gen_random_uuid())$$, '%ACCOUNT_NOT_FOUND_OR_NOT_OWNED%', 'an unknown account is refused');
select throws_like($$select public.create_recurring_item('bill','X',1,'monthly',current_date,null,gen_random_uuid())$$, '%CATEGORY_NOT_FOUND%', 'an unknown category is refused');
select throws_like($$select public.create_recurring_item('bill','X',1,'monthly',current_date,null,(select id from public.categories where is_system and category_type = 'income' limit 1))$$, '%CATEGORY_TYPE_MISMATCH%', 'a bill needs a spending category');
select throws_like($$select public.create_recurring_item('income','X',1,'monthly',current_date,null,(select id from public.categories where is_system and category_type = 'expense' limit 1))$$, '%CATEGORY_TYPE_MISMATCH%', 'income needs an income category');
select is((select count(*) from public.recurring_items where name = 'X'), 0::bigint, 'nothing was created by the refused calls');

reset role;
update public.financial_accounts set is_active = false where id = 'a2000000-0000-0000-0000-000000000002';
set local role authenticated;
select throws_like($$select public.create_recurring_item('bill','X',1,'monthly',current_date,'a2000000-0000-0000-0000-000000000002')$$, '%ACCOUNT_ARCHIVED%', 'an archived account is refused');

-- ======================================================================================================
-- Paying: partial payments, a replay, completing, undoing
-- ======================================================================================================
insert into ids select 'pay1', public.record_recurring_payment('50000000-0000-0000-0000-000000000001', (select id from occ order by due_date limit 1),
  'a1000000-0000-0000-0000-000000000001', 30000, now());
select is((select transaction_type from public.transactions where id = (select id from ids where name = 'pay1')), 'expense', 'paying a bill posts an expense');
select is((select amount from public.transactions where id = (select id from ids where name = 'pay1')), 30000::bigint, 'for the amount paid');
select is((select description from public.transactions where id = (select id from ids where name = 'pay1')), 'Rent', 'named after the bill');
select is((select category_id from public.transactions where id = (select id from ids where name = 'pay1')), (select id from public.categories where is_system and name = 'Housing'), 'in the bill''s category');
select is((select current_balance::bigint from public.account_balances where account_id = 'a1000000-0000-0000-0000-000000000001'), 470000::bigint, 'and reduces the balance by that amount');
select is((pg_temp.occ_field((select id from occ order by due_date limit 1), 'paid_amount')::bigint)::bigint, 30000::bigint, 'the occurrence shows what has been paid');
select is(pg_temp.occ_field((select id from occ order by due_date limit 1), 'status'), 'partial', 'part paid is partial');
select is((pg_temp.occ_field((select id from occ order by due_date limit 1), 'expected_amount')::bigint)::bigint, 80000::bigint, 'against what was expected');

select is(public.record_recurring_payment('50000000-0000-0000-0000-000000000001', (select id from occ order by due_date limit 1),
  'a1000000-0000-0000-0000-000000000001', 30000, (select transaction_date from public.transactions where id = (select id from ids where name = 'pay1'))),
  (select id from ids where name = 'pay1'), 'a retry with the same operation id returns the same transaction');
select is((select count(*) from public.recurring_payments where occurrence_id = (select id from occ order by due_date limit 1)), 1::bigint, 'and adds no second link');
select is((select current_balance::bigint from public.account_balances where account_id = 'a1000000-0000-0000-0000-000000000001'), 470000::bigint, 'nor a second debit');

insert into ids select 'pay2', public.record_recurring_payment('50000000-0000-0000-0000-000000000002', (select id from occ order by due_date limit 1),
  'a1000000-0000-0000-0000-000000000001', 50000, now(), 'Rent, rest');
select is((select description from public.transactions where id = (select id from ids where name = 'pay2')), 'Rent, rest', 'a description can be given');
select is(pg_temp.occ_field((select id from occ order by due_date limit 1), 'status'), 'paid', 'paying the rest settles it');
select is((pg_temp.occ_field((select id from occ order by due_date limit 1), 'paid_amount')::bigint)::bigint, 80000::bigint, 'the payments add up');

select public.reverse_transaction('60000000-0000-0000-0000-000000000001', (select id from ids where name = 'pay2'), 'paid twice by mistake');
select is((pg_temp.occ_field((select id from occ order by due_date limit 1), 'paid_amount')::bigint)::bigint, 30000::bigint, 'a reversed payment stops counting');
select is(pg_temp.occ_field((select id from occ order by due_date limit 1), 'status'), 'partial', 'and the occurrence is partly paid again');

select throws_like($$select public.record_recurring_payment(gen_random_uuid(), gen_random_uuid(), 'a1000000-0000-0000-0000-000000000001', 1, now())$$, '%OCCURRENCE_NOT_FOUND%', 'an unknown occurrence is refused');
select throws_like($$select public.record_recurring_payment(gen_random_uuid(), (select id from occ order by due_date limit 1), 'a1000000-0000-0000-0000-000000000001', 0, now())$$, '%INVALID_AMOUNT%', 'a zero payment is refused');
select throws_like($$select public.record_recurring_payment(gen_random_uuid(), (select id from occ order by due_date limit 1), gen_random_uuid(), 1, now())$$, '%ACCOUNT_NOT_FOUND_OR_NOT_OWNED%', 'paying from an unknown account is refused');
select is((select count(*) from public.recurring_payments), 2::bigint, 'refused payments add no links');

-- Income is received with the income type
insert into ids select 'recv', public.record_recurring_payment('50000000-0000-0000-0000-000000000003', (select id from public.recurring_occurrences where item_id = (select id from ids where name = 'salary') order by due_date limit 1),
  'a1000000-0000-0000-0000-000000000001', 50000, now());
select is((select transaction_type from public.transactions where id = (select id from ids where name = 'recv')), 'income', 'receiving scheduled income posts income');
select is((public.get_budget_status(date_trunc('month', (select today from d))::date) ->> 'received_income')::bigint, 50000::bigint, 'and only now does it count as received');

-- ======================================================================================================
-- Skipping
-- ======================================================================================================
select throws_like($$select public.set_occurrence_skipped((select id from occ order by due_date limit 1), true)$$, '%OCCURRENCE_HAS_PAYMENTS%', 'an occurrence with a payment cannot be skipped');
select lives_ok($$select public.set_occurrence_skipped((select id from occ order by due_date desc limit 1), true)$$, 'an untouched one can');
select is((select state from public.recurring_occurrences where id = (select id from occ order by due_date desc limit 1)), 'skipped', 'it is marked skipped');
select is(pg_temp.occ_field((select id from occ order by due_date desc limit 1), 'status'), 'skipped', 'and reported as skipped');
select throws_like($$select public.record_recurring_payment(gen_random_uuid(), (select id from occ order by due_date desc limit 1), 'a1000000-0000-0000-0000-000000000001', 1, now())$$, '%OCCURRENCE_SKIPPED%', 'a skipped occurrence cannot be paid');
select lives_ok($$select public.set_occurrence_skipped((select id from occ order by due_date desc limit 1), true)$$, 'skipping twice is harmless');
select is((select count(*) from public.audit_logs where action = 'recurring.occurrence_skipped' and entity_id = (select id from occ order by due_date desc limit 1)), 1::bigint, 'and audited once');
select lives_ok($$select public.set_occurrence_skipped((select id from occ order by due_date desc limit 1), false)$$, 'it can be brought back');
select is((select state from public.recurring_occurrences where id = (select id from occ order by due_date desc limit 1)), 'open', 'open again');
select throws_like($$select public.set_occurrence_skipped(gen_random_uuid(), true)$$, '%OCCURRENCE_NOT_FOUND%', 'an unknown occurrence is refused');

-- ======================================================================================================
-- Changing a schedule: the past keeps what was expected, the future follows
-- ======================================================================================================
select lives_ok($$select public.update_recurring_item((select id from ids where name = 'rent'), 'Rent', 90000, 'monthly', (select today + 5 from d), 'a1000000-0000-0000-0000-000000000001', (select id from public.categories where is_system and name = 'Housing'))$$, 'raise the rent');
select is((select expected_amount from public.recurring_occurrences where id = (select id from occ order by due_date limit 1)), 80000::bigint, 'an occurrence with a payment keeps its old amount');
select is((select expected_amount from public.recurring_occurrences where id = (select id from occ order by due_date desc limit 1)), 90000::bigint, 'a later untouched one follows the new amount');
select is((select amount from public.recurring_items where id = (select id from ids where name = 'rent')), 90000::bigint, 'the schedule has the new amount');
select is((select count(*) from public.transactions where description = 'Rent' and amount = 30000), 1::bigint, 'the payment already made was not rewritten');
select is((select count(*) from public.audit_logs where action = 'recurring.updated'), 1::bigint, 'the change is audited');
select is((public.get_month_schedule(date_trunc('month', (select today + 240 from d))::date) ->> 'scheduled_bills')::bigint, 90000::bigint, 'later months project the new amount');

-- Changing the frequency drops untouched future occurrences and regenerates them
insert into ids select 'internet', public.create_recurring_item('bill', 'Internet', 20000, 'monthly', (select today + 2 from d));
select is((select count(*) from public.recurring_occurrences where item_id = (select id from ids where name = 'internet')), 2::bigint, 'two monthly occurrences');
select lives_ok($$select public.update_recurring_item((select id from ids where name = 'internet'), 'Internet', 20000, 'weekly', (select today + 2 from d))$$, 'make it weekly');
select is((select count(*) from public.recurring_occurrences where item_id = (select id from ids where name = 'internet')), 9::bigint, 'it now has nine weekly occurrences');
select is((select count(distinct due_date) from public.recurring_occurrences where item_id = (select id from ids where name = 'internet')), 9::bigint, 'with no duplicates');

-- An occurrence that was paid survives a schedule change
insert into ids select 'pay3', public.record_recurring_payment('50000000-0000-0000-0000-000000000004', (select id from public.recurring_occurrences where item_id = (select id from ids where name = 'internet') order by due_date limit 1),
  'a1000000-0000-0000-0000-000000000001', 5000, now());
select lives_ok($$select public.update_recurring_item((select id from ids where name = 'internet'), 'Internet', 25000, 'biweekly', (select today + 2 from d))$$, 'change it again');
select is((select count(*) from public.recurring_occurrences o where item_id = (select id from ids where name = 'internet') and exists (select 1 from public.recurring_payments p where p.occurrence_id = o.id)), 1::bigint, 'the paid occurrence is still there');
select is((select expected_amount from public.recurring_occurrences where item_id = (select id from ids where name = 'internet') order by due_date limit 1), 20000::bigint, 'with the amount that was expected then');

select throws_like($$select public.update_recurring_item(gen_random_uuid(),'X',1,'monthly',current_date)$$, '%RECURRING_ITEM_NOT_FOUND%', 'an unknown schedule is refused');
select throws_like($$select public.update_recurring_item((select id from ids where name = 'rent'),'  ',1,'monthly',(select today + 5 from d))$$, '%INVALID_NAME%', 'a blank name is refused on update too');
select throws_like($$select public.update_recurring_item((select id from ids where name = 'rent'),'Rent',1,'monthly',(select today - 900 from d))$$, '%INVALID_START_DATE%', 'a bad new start date is refused');
select lives_ok($$select public.update_recurring_item((select id from ids where name = 'rent'),'Rent',90000,'monthly',(select today + 5 from d))$$, 'saving without changes is fine');
select lives_ok($$select public.update_recurring_item((select id from ids where name = 'rent'),'Rent',90000,'monthly',(select today + 5 from d), null, null)$$, 'links can be cleared');
select is((select account_id from public.recurring_items where id = (select id from ids where name = 'rent')), null::uuid, 'the account is cleared');

-- ======================================================================================================
-- Pause, resume, cancel
-- ======================================================================================================
insert into ids select 'gym', public.create_recurring_item('bill', 'Gym', 10000, 'weekly', (select today + 1 from d));
-- Make one occurrence overdue (history), as time passing would.
reset role;
update public.recurring_occurrences set due_date = (select today - 3 from d)
 where id = (select id from public.recurring_occurrences where item_id = (select id from ids where name = 'gym') order by due_date limit 1);
set local role authenticated;
select is((select status from jsonb_to_recordset(public.get_recurring_overview() -> 'occurrences') as x(item_id uuid, status text) where item_id = (select id from ids where name = 'gym') limit 1), 'overdue', 'an unpaid past occurrence is overdue');

select lives_ok($$select public.set_recurring_status((select id from ids where name = 'gym'), 'paused')$$, 'pause');
select is((select status from public.recurring_items where id = (select id from ids where name = 'gym')), 'paused', 'it is paused');
select is((select count(*) from public.recurring_occurrences where item_id = (select id from ids where name = 'gym') and due_date >= (select today from d)), 0::bigint, 'future untouched occurrences are removed');
select is((select count(*) from public.recurring_occurrences where item_id = (select id from ids where name = 'gym')), 1::bigint, 'the overdue one stays as history');
select is((select x.next_due from jsonb_to_recordset(public.get_recurring_overview() -> 'items') as x(id uuid, next_due date) where x.id = (select id from ids where name = 'gym')), null::date, 'a paused schedule has no next due date');
select is((select count(*) from jsonb_to_recordset(public.get_recurring_overview() -> 'occurrences') as x(item_id uuid) where item_id = (select id from ids where name = 'gym')), 1::bigint, 'and the overdue occurrence is still listed');
select is((select count(*) from public.recurring_occurrences where item_id = (select id from ids where name = 'gym')), 1::bigint, 'reading while paused creates nothing');
select lives_ok($$select public.set_recurring_status((select id from ids where name = 'gym'), 'paused')$$, 'pausing again does nothing');
select is((select count(*) from public.audit_logs where action = 'recurring.paused' and entity_id = (select id from ids where name = 'gym')), 1::bigint, 'and is audited once');

select lives_ok($$select public.set_recurring_status((select id from ids where name = 'gym'), 'active')$$, 'resume');
select is((select count(*) from public.recurring_occurrences where item_id = (select id from ids where name = 'gym') and due_date >= (select today from d)), 9::bigint, 'future occurrences are back, from today');
select is((select count(*) from public.recurring_occurrences where item_id = (select id from ids where name = 'gym')), 10::bigint, 'plus the old overdue one, and nothing was invented for the paused time');
select lives_ok($$select public.set_recurring_status((select id from ids where name = 'gym'), 'cancelled')$$, 'cancel');
select is((select count(*) from public.recurring_occurrences where item_id = (select id from ids where name = 'gym') and due_date >= (select today from d)), 0::bigint, 'future occurrences are removed');
select is((select count(*) from public.recurring_occurrences where item_id = (select id from ids where name = 'gym')), 1::bigint, 'history stays');
select throws_like($$select public.set_recurring_status((select id from ids where name = 'gym'), 'active')$$, '%RECURRING_CANCELLED%', 'cancelled is final');
select throws_like($$select public.update_recurring_item((select id from ids where name = 'gym'),'Gym',1,'weekly',current_date)$$, '%RECURRING_CANCELLED%', 'and cannot be edited');
select lives_ok($$select public.set_recurring_status((select id from ids where name = 'gym'), 'cancelled')$$, 'cancelling again does nothing');
select throws_like($$select public.set_recurring_status((select id from ids where name = 'gym'), 'archived')$$, '%INVALID_RECURRING_STATUS%', 'an unknown status is refused');
select throws_like($$select public.set_recurring_status(gen_random_uuid(), 'paused')$$, '%RECURRING_ITEM_NOT_FOUND%', 'an unknown schedule is refused');
select is((select count(*) from public.recurring_occurrences o join public.recurring_items i on i.id = o.item_id where i.status = 'cancelled' and o.due_date >= (select today from d)), 0::bigint, 'a cancelled schedule never gets new occurrences');
select is((public.get_month_schedule(date_trunc('month', (select today + 240 from d))::date) ->> 'scheduled_bills')::bigint in (140000, 165000), true, 'a cancelled schedule is not projected (only the rent and the biweekly internet appear)');

-- ======================================================================================================
-- Isolation between users
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
insert into public.financial_accounts (id, user_id, name, account_type) values ('b1000000-0000-0000-0000-000000000001','bbbbbbbb-0000-0000-0000-000000000002','B bank','bank');

select is((select count(*) from public.recurring_items), 0::bigint, 'B sees none of A''s schedules');
select is((select count(*) from public.recurring_occurrences), 0::bigint, 'or occurrences');
select is((select count(*) from public.recurring_payments), 0::bigint, 'or payments');
select is(public.get_recurring_overview() -> 'items', '[]'::jsonb, 'B''s overview is empty');
select is((public.get_month_schedule(date_trunc('month', (select today + 240 from d))::date) ->> 'scheduled_bills')::bigint, 0::bigint, 'and so is B''s month');
select throws_like($$select public.update_recurring_item((select id from ids where name = 'rent'),'Mine',1,'monthly',current_date)$$, '%RECURRING_ITEM_NOT_FOUND%', 'B cannot change A''s schedule');
select throws_like($$select public.set_recurring_status((select id from ids where name = 'rent'),'paused')$$, '%RECURRING_ITEM_NOT_FOUND%', 'or pause it');
select throws_like($$select public.set_occurrence_skipped((select id from occ order by due_date desc limit 1), true)$$, '%OCCURRENCE_NOT_FOUND%', 'or skip its occurrences');
select throws_like($$select public.record_recurring_payment(gen_random_uuid(), (select id from occ order by due_date desc limit 1), 'b1000000-0000-0000-0000-000000000001', 1, now())$$, '%OCCURRENCE_NOT_FOUND%', 'or pay them');
select throws_like($$select public.create_recurring_item('bill','X',1,'monthly',current_date,'a1000000-0000-0000-0000-000000000001')$$, '%ACCOUNT_NOT_FOUND_OR_NOT_OWNED%', 'B cannot attach A''s account to a schedule');
select throws_like($$insert into public.recurring_items (user_id, kind, name, amount, frequency, start_date, generated_through) values ('bbbbbbbb-0000-0000-0000-000000000002','bill','Direct',1,'monthly',current_date,current_date)$$, '%permission denied%', 'tables cannot be written directly');
select throws_like($$update public.recurring_items set amount = 1$$, '%permission denied%', 'nor updated');
select throws_like($$delete from public.recurring_occurrences$$, '%permission denied%', 'nor deleted from');

-- ======================================================================================================
-- Permissions and append-only history
-- ======================================================================================================
select throws_like($$select * from public.recurring_due_dates('weekly', current_date, current_date, current_date)$$, '%permission denied for function%', 'internal helpers are not callable by clients');
select throws_like($$select public.ensure_recurring_occurrences(gen_random_uuid())$$, '%permission denied for function%', 'not even the generator');
select throws_like($$select public.recurring_paid_amount(gen_random_uuid(), gen_random_uuid())$$, '%permission denied for function%', 'or the paid-amount helper');

reset role;
set local role anon;
select throws_like($$select public.get_recurring_overview()$$, '%permission denied for function%', 'anon cannot read schedules');
select throws_like($$select public.create_recurring_item('bill','X',1,'monthly',current_date)$$, '%permission denied for function%', 'anon cannot create one');
select throws_like($$select public.get_month_schedule(current_date)$$, '%permission denied for function%', 'anon cannot read a month');
select throws_like($$select public.record_recurring_payment(gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), 1, now())$$, '%permission denied for function%', 'anon cannot pay');
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub', '', true);
select set_config('request.jwt.claims', '', true);
select throws_like($$select public.get_recurring_overview()$$, '%AUTHENTICATION_REQUIRED%', 'a missing identity is rejected');
select throws_like($$select public.create_recurring_item('bill','X',1,'monthly',current_date)$$, '%AUTHENTICATION_REQUIRED%', 'on every call');

reset role;
select throws_like($$update public.recurring_payments set occurrence_id = occurrence_id$$, '%LEDGER_IMMUTABLE%', 'payment links cannot be rewritten');
select throws_like($$delete from public.recurring_payments$$, '%LEDGER_IMMUTABLE%', 'or deleted');

-- ======================================================================================================
-- Read-only while account deletion is pending (user A)
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;
select public.request_account_deletion();
select is(jsonb_array_length(public.get_recurring_overview() -> 'items') > 0, true, 'reading still works');
select is((public.get_month_schedule(date_trunc('month', (select today + 240 from d))::date) ->> 'scheduled_bills')::bigint > 0, true, 'so does the month schedule');
select throws_like($$select public.create_recurring_item('bill','X',1,'monthly',current_date)$$, '%ACCOUNT_DELETION_PENDING%', 'creating is blocked');
select throws_like($$select public.update_recurring_item((select id from ids where name = 'rent'),'Rent',1,'monthly',(select today + 5 from d))$$, '%ACCOUNT_DELETION_PENDING%', 'changing is blocked');
select throws_like($$select public.set_recurring_status((select id from ids where name = 'rent'),'paused')$$, '%ACCOUNT_DELETION_PENDING%', 'pausing is blocked');
select throws_like($$select public.set_occurrence_skipped((select id from occ order by due_date desc limit 1), true)$$, '%ACCOUNT_DELETION_PENDING%', 'skipping is blocked');
select throws_like($$select public.record_recurring_payment(gen_random_uuid(), (select id from occ order by due_date desc limit 1), 'a1000000-0000-0000-0000-000000000001', 1, now())$$, '%ACCOUNT_DELETION_PENDING%', 'paying is blocked');
select public.cancel_account_deletion();
select lives_ok($$select public.set_occurrence_skipped((select id from occ order by due_date desc limit 1), true)$$, 'and it works again after cancelling');

-- ======================================================================================================
-- Limits, and removal with the account (user C)
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', true);
select set_config('request.jwt.claims', '{"sub":"cccccccc-0000-0000-0000-000000000003"}', true);
set local role authenticated;
insert into public.financial_accounts (id, user_id, name, account_type) values ('c1000000-0000-0000-0000-000000000001','cccccccc-0000-0000-0000-000000000003','C bank','bank');
insert into ids select 'c1', public.create_recurring_item('bill', 'C bill', 100, 'monthly', (select today from d), 'c1000000-0000-0000-0000-000000000001');
select public.record_recurring_payment('c0000000-0000-0000-0000-000000000001', (select id from public.recurring_occurrences where item_id = (select id from ids where name = 'c1') order by due_date limit 1), 'c1000000-0000-0000-0000-000000000001', 100, now());

reset role;
insert into public.recurring_items (user_id, kind, name, amount, frequency, start_date, generated_through)
select 'cccccccc-0000-0000-0000-000000000003', 'bill', 'Filler ' || n, 1, 'yearly', (select today + 300 from d), (select today + 400 from d)
  from generate_series(1, 199) n;
set local role authenticated;
select throws_like($$select public.create_recurring_item('bill','One too many',1,'monthly',current_date)$$, '%TOO_MANY_RECURRING_ITEMS%', 'there is a limit of 200 schedules');
select lives_ok($$select public.set_recurring_status((select id from public.recurring_items where name = 'Filler 1'),'cancelled')$$, 'cancelling frees a place');
select lives_ok($$select public.create_recurring_item('bill','Fits now',1,'monthly',current_date)$$, 'so another fits');

select public.request_account_deletion();
reset role;
update public.profiles set deletion_requested_at = now() - interval '31 days', deletion_scheduled_for = now() - interval '1 day' where id = 'cccccccc-0000-0000-0000-000000000003';
select is(public.purge_deleted_accounts(), 1::integer, 'the purge removes the user');
select is((select count(*) from public.recurring_items where user_id = 'cccccccc-0000-0000-0000-000000000003'), 0::bigint, 'and their schedules');
select is((select count(*) from public.recurring_occurrences where user_id = 'cccccccc-0000-0000-0000-000000000003'), 0::bigint, 'and occurrences');
select is((select count(*) from public.recurring_payments where user_id = 'cccccccc-0000-0000-0000-000000000003'), 0::bigint, 'and payment links');
select is((select count(*) from public.recurring_items where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 5::bigint, 'while other users are untouched');

select * from finish();
rollback;
