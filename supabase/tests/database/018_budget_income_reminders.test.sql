-- pgTAP: budget and expected-income reminders (migration 023).
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

create temp table d as select (now() at time zone 'Africa/Kigali')::date as today,
       (date_trunc('month', now() at time zone 'Africa/Kigali'))::date as cur;
grant all on d to anon, authenticated;
do $$
begin
  if pg_my_temp_schema() <> 0 then
    execute 'grant all on all tables in schema pg_temp to anon, authenticated';
  end if;
end $$;

create function pg_temp.n(p_kind text) returns bigint language sql as $$
  select count(*) from public.notifications
   where user_id = 'aaaaaaaa-0000-0000-0000-000000000001' and kind = p_kind
$$;

insert into auth.users (id) values
  ('aaaaaaaa-0000-0000-0000-000000000001'),
  ('bbbbbbbb-0000-0000-0000-000000000002');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;

insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Bank', 'bank', 1000000);

-- ======================================================================================================
-- Preferences: two new switches, on by default, old calls keep working
-- ======================================================================================================
select is((public.get_notification_preferences() ->> 'budgets_enabled')::boolean, true, 'budget reminders are on by default');
select is((public.get_notification_preferences() ->> 'income_enabled')::boolean, true, 'income reminders are on by default');
select lives_ok($$select public.set_notification_preferences(true,true,true,3,false,time '21:00',time '07:00')$$, 'the seven-argument call still works');
select is((public.get_notification_preferences() ->> 'budgets_enabled')::boolean, true, 'and leaves the new switches as they were');
select lives_ok($$select public.set_notification_preferences(true,true,true,3,false,time '21:00',time '07:00',false,true)$$, 'switching budget reminders off is accepted');
select is((public.get_notification_preferences() ->> 'budgets_enabled')::boolean, false, 'and saved');
select is((public.get_notification_preferences() ->> 'income_enabled')::boolean, true, 'income stays on');
select lives_ok($$select public.set_notification_preferences(true,true,true,5,false,time '21:00',time '07:00')$$, 'a later seven-argument call');
select is((public.get_notification_preferences() ->> 'budgets_enabled')::boolean, false, 'does not switch them back on');
select lives_ok($$select public.set_notification_preferences(true,true,true,3,false,time '21:00',time '07:00',true,true)$$, 'back on for the tests below');

-- ======================================================================================================
-- Budget reminders
-- ======================================================================================================
select public.post_transaction(gen_random_uuid(),'a1000000-0000-0000-0000-000000000001',300000,'income','Salary',now());
select public.set_budget_allocation((select cur from d),(select id from public.categories where is_system and name = 'Food'),10000);
select public.set_budget_allocation((select cur from d),(select id from public.categories where is_system and name = 'Transport'),10000);

select is(public.generate_my_notifications(), 0, 'nothing is spent yet, so no budget reminder');

select public.post_transaction(gen_random_uuid(),'a1000000-0000-0000-0000-000000000001',7900,'expense','Lunch',now(),
  (select id from public.categories where is_system and name = 'Food'));
select is(public.generate_my_notifications(), 0, '79% of a category is below the threshold');

select public.post_transaction(gen_random_uuid(),'a1000000-0000-0000-0000-000000000001',100,'expense','Water',now(),
  (select id from public.categories where is_system and name = 'Food'));
select is(public.generate_my_notifications(), 1, 'exactly 80% creates a warning');
select is(pg_temp.n('budget_warning'), 1::bigint, 'of the warning kind');
select is((select title from public.notifications where kind = 'budget_warning'), 'Food has used 80% of its plan', 'saying which category and how much');
select is((select body from public.notifications where kind = 'budget_warning'), 'RWF 2,000 left of the RWF 10,000 assigned this month.', 'and what is left');
select is((select entity_type from public.notifications where kind = 'budget_warning'), 'budget_allocation', 'pointing at the allocation');
select is(public.generate_my_notifications(), 0, 'generating again creates nothing');

select public.post_transaction(gen_random_uuid(),'a1000000-0000-0000-0000-000000000001',2000,'expense','Dinner',now(),
  (select id from public.categories where is_system and name = 'Food'));
select is(public.generate_my_notifications(), 0, 'spending exactly the whole amount is not yet "over"; the warning already exists');
select public.post_transaction(gen_random_uuid(),'a1000000-0000-0000-0000-000000000001',500,'expense','Snack',now(),
  (select id from public.categories where is_system and name = 'Food'));
select is(public.generate_my_notifications(), 1, 'one franc past the plan creates an "over" reminder');
select is((select title from public.notifications where kind = 'budget_over'), 'Food is over its plan', 'saying so');
select is((select body from public.notifications where kind = 'budget_over'), 'RWF 500 over the RWF 10,000 assigned this month.', 'and by how much');
select is(public.generate_my_notifications(), 0, 'and not again');

select public.post_transaction(gen_random_uuid(),'a1000000-0000-0000-0000-000000000001',9000,'expense','Bus',now(),
  (select id from public.categories where is_system and name = 'Transport'));
select is(public.generate_my_notifications(), 1, 'a second category at 90% gets its own warning');
select is((select count(*) from public.notifications where kind = 'budget_over'), 1::bigint, 'and the first category has no second reminder');

select public.post_transaction(gen_random_uuid(),'a1000000-0000-0000-0000-000000000001',50000,'expense','Uncategorised spending',now());
select is(public.generate_my_notifications(), 0, 'spending with no category never triggers a budget reminder');

-- A category with no allocation never warns.
select public.post_transaction(gen_random_uuid(),'a1000000-0000-0000-0000-000000000001',90000,'expense','Shopping',now(),
  (select id from public.categories where is_system and name = 'Shopping'));
select is(public.generate_my_notifications(), 0, 'a category with no assigned amount has no plan to go over');

-- A reversal that brings spending back under the line does not delete the record, and nothing is posted by reminders.
select is((select count(*) from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 8::bigint,
  'reminders posted nothing (only the eight entries made in this test)');

-- ======================================================================================================
-- The switch turns budget reminders off
-- ======================================================================================================
select public.set_budget_allocation((select cur from d),(select id from public.categories where is_system and name = 'Healthcare'),1000);
select public.post_transaction(gen_random_uuid(),'a1000000-0000-0000-0000-000000000001',2000,'expense','Pharmacy',now(),
  (select id from public.categories where is_system and name = 'Healthcare'));
select public.set_notification_preferences(true,true,true,3,false,time '21:00',time '07:00',false,true);
select is(public.generate_my_notifications(), 0, 'with budget reminders off, going over creates nothing');
select public.set_notification_preferences(true,true,true,3,false,time '21:00',time '07:00',true,true);
select is(public.generate_my_notifications(), 1, 'and switching them on creates it at the next refresh');

-- ======================================================================================================
-- Expected income
-- ======================================================================================================
create temp table inc (id uuid);
grant all on inc to anon, authenticated;
insert into inc select public.create_recurring_item('income', 'Salary', 300000, 'monthly', (select today + 2 from d), null, null);
select is(public.generate_my_notifications(), 1, 'income due in two days gets a reminder');
select is(pg_temp.n('income_due'), 1::bigint, 'of the income kind');
select is((select title from public.notifications where kind = 'income_due'), 'Salary is expected in 2 days', 'saying it is expected');
select matches((select body from public.notifications where kind = 'income_due'), 'This is a forecast, not money received\.$', 'and that it is only a forecast');
select matches((select body from public.notifications where kind = 'income_due'), '^Expected RWF 300,000 on ', 'with the amount expected');
select is(public.generate_my_notifications(), 0, 'not repeated');

insert into inc select public.create_recurring_item('income', 'Far pay', 1000, 'monthly', (select today + 9 from d), null, null);
select is(public.generate_my_notifications(), 0, 'income beyond the lead time gets none yet');

insert into inc select public.create_recurring_item('income', 'Received pay', 5000, 'yearly', (select today + 1 from d), null, null);
select public.record_recurring_payment(gen_random_uuid(),
  (select id from public.recurring_occurrences where item_id = (select id from public.recurring_items where name = 'Received pay')),
  'a1000000-0000-0000-0000-000000000001', 5000, now());
select is(public.generate_my_notifications(), 0, 'income that has already arrived gets none');

select public.set_notification_preferences(true,true,true,3,false,time '21:00',time '07:00',true,false);
insert into inc select public.create_recurring_item('income', 'Switched off', 1000, 'yearly', (select today + 1 from d), null, null);
select is(public.generate_my_notifications(), 0, 'with income reminders off nothing is created');
select public.set_notification_preferences(true,true,true,3,false,time '21:00',time '07:00',true,true);

-- Reminders never move money: income reminders do not count as received.
select is((public.get_budget_status((select cur from d)) ->> 'received_income')::bigint, 305000::bigint,
  'received income counts only the salary and the payment recorded, not any expected income');

-- ======================================================================================================
-- Quiet hours move push_after for the new kinds too
-- ======================================================================================================
select public.set_notification_preferences(true,true,true,3,true,time '00:00',time '23:59',true,true);
insert into inc select public.create_recurring_item('income', 'Quiet pay', 1000, 'yearly', (select today + 1 from d), null, null);
select is(public.generate_my_notifications(), 2, 'generated during quiet hours (this also picks up the income that was switched off earlier)');
select is((select push_after > now() from public.notifications where title like 'Quiet pay%'), true, 'but its push copy waits for quiet hours to end');
select is((select count(*) from public.notifications where title like 'Quiet pay%'), 1::bigint, 'while the in-app record exists at once');
select public.set_notification_preferences(true,true,true,3,false,time '21:00',time '07:00',true,true);

-- ======================================================================================================
-- Isolation and permissions
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
select is(public.generate_my_notifications(), 0, 'another person gets nothing from my budget or income');
select is((public.get_notifications() ->> 'unread')::int, 0, 'and sees none of my reminders');
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);

select is(has_function_privilege('authenticated', 'public.generate_extra_notifications_for(uuid)', 'execute'), false, 'the new generator is not callable by clients');
select is(has_function_privilege('authenticated', 'public.generate_basic_notifications_for(uuid)', 'execute'), false, 'nor the original one under its new name');
select is(has_function_privilege('authenticated', 'public.generate_notifications_for(uuid)', 'execute'), false, 'nor the combined one');
select is(has_function_privilege('anon', 'public.set_notification_preferences(boolean,boolean,boolean,integer,boolean,time,time,boolean,boolean)', 'execute'), false, 'anon cannot set preferences');
select is(has_function_privilege('authenticated', 'public.set_notification_preferences(boolean,boolean,boolean,integer,boolean,time,time,boolean,boolean)', 'execute'), true, 'a signed-in person can');
reset role;
select is((public.push_message('budget_over') ->> 'title'), 'A budget has gone over', 'the lock screen says only that a budget went over');
select is((public.push_message('income_due') ->> 'body'), 'Open FinPilot to see the details.', 'and never names an amount or a source');
set local role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);

-- ======================================================================================================
-- During the deletion grace period nothing is generated
-- ======================================================================================================
reset role;
update public.profiles set deletion_requested_at = now(), deletion_scheduled_for = now() + interval '30 days'
 where id = 'aaaaaaaa-0000-0000-0000-000000000001';
set local role authenticated;
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
select is(public.generate_my_notifications(), 0, 'nothing is generated while deletion is pending');

select * from finish();
rollback;
