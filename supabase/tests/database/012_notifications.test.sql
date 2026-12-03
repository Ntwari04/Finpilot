-- pgTAP: in-app notifications and reminders.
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

create function pg_temp.n_count(p_kind text default null) returns bigint language sql as $$
  select count(*) from public.notifications
   where user_id = 'aaaaaaaa-0000-0000-0000-000000000001' and (p_kind is null or kind = p_kind)
$$;

insert into auth.users (id) values
  ('aaaaaaaa-0000-0000-0000-000000000001'),
  ('bbbbbbbb-0000-0000-0000-000000000002'),
  ('cccccccc-0000-0000-0000-000000000003');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;

insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Bank', 'bank', 1000000);

-- ======================================================================================================
-- Preferences
-- ======================================================================================================
select is((public.get_notification_preferences() ->> 'lead_days')::int, 3, 'the default is three days ahead');
select is((public.get_notification_preferences() ->> 'bills_enabled')::boolean, true, 'every kind is on by default');
select is((public.get_notification_preferences() ->> 'quiet_hours_enabled')::boolean, false, 'quiet hours are off by default');
select is(public.get_notification_preferences() ->> 'quiet_start', '21:00', 'the quiet period defaults to 21:00');
select is(public.get_notification_preferences() ->> 'quiet_end', '07:00', 'to 07:00');
select is((select count(*) from public.notification_preferences), 0::bigint, 'reading the defaults saves nothing');

select throws_like($$select public.set_notification_preferences(true,true,true,15,false,time '21:00',time '07:00')$$, '%INVALID_LEAD_DAYS%', 'more than 14 days ahead is refused');
select throws_like($$select public.set_notification_preferences(true,true,true,-1,false,time '21:00',time '07:00')$$, '%INVALID_LEAD_DAYS%', 'negative is refused');
select throws_like($$select public.set_notification_preferences(true,true,true,null,false,time '21:00',time '07:00')$$, '%INVALID_LEAD_DAYS%', 'and missing');
select throws_like($$select public.set_notification_preferences(true,true,true,3,true,time '08:00',time '08:00')$$, '%INVALID_QUIET_HOURS%', 'quiet hours that start and end together are refused');
select throws_like($$select public.set_notification_preferences(true,true,true,3,true,null,time '08:00')$$, '%INVALID_QUIET_HOURS%', 'and missing times');
select throws_like($$select public.set_notification_preferences(null,true,true,3,false,time '21:00',time '07:00')$$, '%INVALID_ARGUMENT%', 'a missing switch is refused');
select is((select count(*) from public.notification_preferences), 0::bigint, 'the refused calls saved nothing');

-- ======================================================================================================
-- Bills
-- ======================================================================================================
select is(public.generate_my_notifications(), 0, 'nothing to remind about to begin with');
select is((public.get_notifications() ->> 'unread')::int, 0, 'and nothing unread');

insert into ids select 'rent', public.create_recurring_item('bill', 'Rent', 80000, 'monthly', (select today + 2 from d), null,
  (select id from public.categories where is_system and name = 'Housing'));
select is(public.generate_my_notifications(), 1, 'a bill due in two days gets a reminder');
select is(pg_temp.n_count('bill_due'), 1::bigint, 'of the due kind');
select is((select title from public.notifications where kind = 'bill_due'), 'Rent is due in 2 days', 'saying what and when');
select matches((select body from public.notifications where kind = 'bill_due'), '^RWF 80,000 to pay by', 'and how much');
select is((select due_on from public.notifications where kind = 'bill_due'), (select today + 2 from d), 'with its due date');
select is(public.generate_my_notifications(), 0, 'generating again creates nothing new');
select is(pg_temp.n_count(), 1::bigint, 'so there is still one record');

insert into ids select 'far', public.create_recurring_item('bill', 'Far away', 1000, 'monthly', (select today + 10 from d), null,
  (select id from public.categories where is_system and name = 'Housing'));
select is(public.generate_my_notifications(), 0, 'a bill beyond the lead time gets none yet');

insert into ids select 'today', public.create_recurring_item('bill', 'Due today', 1000, 'yearly', (select today from d), null,
  (select id from public.categories where is_system and name = 'Housing'));
insert into ids select 'tomorrow', public.create_recurring_item('bill', 'Due tomorrow', 1000, 'yearly', (select today + 1 from d), null,
  (select id from public.categories where is_system and name = 'Housing'));
select is(public.generate_my_notifications(), 2, 'a bill due today and one due tomorrow each get one');
select is((select title from public.notifications where title like 'Due today%'), 'Due today is due today', 'one says today');
select is((select title from public.notifications where title like 'Due tomorrow%'), 'Due tomorrow is due tomorrow', 'and one says tomorrow');

-- Paid in full, skipped and paused bills are left alone
insert into ids select 'paid', public.create_recurring_item('bill', 'Paid bill', 3000, 'yearly', (select today + 1 from d), null,
  (select id from public.categories where is_system and name = 'Housing'));
select public.record_recurring_payment(gen_random_uuid(),
  (select id from public.recurring_occurrences where item_id = (select id from ids where name = 'paid')),
  'a1000000-0000-0000-0000-000000000001', 3000, now());
insert into ids select 'skipped', public.create_recurring_item('bill', 'Skipped bill', 3000, 'yearly', (select today + 1 from d), null,
  (select id from public.categories where is_system and name = 'Housing'));
select public.set_occurrence_skipped((select id from public.recurring_occurrences where item_id = (select id from ids where name = 'skipped')), true);
insert into ids select 'paused', public.create_recurring_item('bill', 'Paused bill', 3000, 'yearly', (select today + 1 from d), null,
  (select id from public.categories where is_system and name = 'Housing'));
select public.set_recurring_status((select id from ids where name = 'paused'), 'paused');
select is(public.generate_my_notifications(), 0, 'a bill already paid, one skipped and one paused get no reminder');

-- A partly paid bill is reminded about what is left
insert into ids select 'partial', public.create_recurring_item('bill', 'Partly paid', 10000, 'yearly', (select today + 1 from d), null,
  (select id from public.categories where is_system and name = 'Housing'));
select public.record_recurring_payment(gen_random_uuid(),
  (select id from public.recurring_occurrences where item_id = (select id from ids where name = 'partial')),
  'a1000000-0000-0000-0000-000000000001', 4000, now());
select is(public.generate_my_notifications(), 1, 'a partly paid bill is reminded about');
select matches((select body from public.notifications where title like 'Partly paid%'), '^RWF 6,000 to pay by', 'for what is left');

-- Overdue bills: reminded once, and only for the last 30 days
insert into ids select 'late', public.create_recurring_item('bill', 'Late bill', 5000, 'yearly', (select today + 40 from d), null,
  (select id from public.categories where is_system and name = 'Housing'));
reset role;
insert into public.recurring_occurrences (user_id, item_id, due_date, expected_amount)
values ('aaaaaaaa-0000-0000-0000-000000000001', (select id from ids where name = 'late'), (select today - 5 from d), 5000),
       ('aaaaaaaa-0000-0000-0000-000000000001', (select id from ids where name = 'late'), (select today - 40 from d), 5000);
set local role authenticated;
select is(public.generate_my_notifications(), 1, 'a bill five days overdue gets a reminder; one forty days overdue does not');
select is((select title from public.notifications where kind = 'bill_overdue'), 'Late bill is overdue', 'it says overdue');
select matches((select body from public.notifications where kind = 'bill_overdue'), '^RWF 5,000 was due on', 'and how much was due');
select is(public.generate_my_notifications(), 0, 'and only once');

-- ======================================================================================================
-- Debts
-- ======================================================================================================
create temp table due as
select extract(day from (select today + 2 from d))::int as day2, extract(day from (select today + 1 from d))::int as day1;
grant all on due to anon, authenticated;

insert into ids select 'loan', public.create_debt('Bank loan', null, 300000, 30000, (select day2 from due));
select is(public.generate_my_notifications(), 1, 'a debt due in two days gets a reminder');
select is((select title from public.notifications where kind = 'debt_due'), 'Payment on Bank loan is due in 2 days', 'saying which and when');
select is((select body from public.notifications where kind = 'debt_due'), 'Minimum RWF 30,000; RWF 300,000 still owed.', 'with the minimum and what is owed');
select is(public.generate_my_notifications(), 0, 'only once');

insert into ids select 'nomin', public.create_debt('Friend', null, 20000, null, (select day2 from due));
select is(public.generate_my_notifications(), 1, 'a debt with no minimum is reminded about too');
select is((select body from public.notifications where title like 'Payment on Friend%'), 'RWF 20,000 still owed.', 'without a minimum in the text');

insert into ids select 'paidoff', public.create_debt('Paid off', null, 5000, null, (select day2 from due));
select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'paidoff'),
  'a1000000-0000-0000-0000-000000000001', 5000, 0, 0, (select today from d));
insert into ids select 'recent', public.create_debt('Recently paid', null, 50000, null, (select day1 from due));
select public.record_debt_payment(gen_random_uuid(), (select id from ids where name = 'recent'),
  'a1000000-0000-0000-0000-000000000001', 1000, 0, 0, (select today from d));
insert into ids select 'archived', public.create_debt('Archived debt', null, 50000, null, (select day2 from due));
select public.set_debt_archived((select id from ids where name = 'archived'), true);
insert into ids select 'nodue', public.create_debt('No due day', null, 50000);
select is(public.generate_my_notifications(), 0, 'a paid-off debt, one paid since its last due date, an archived one and one with no due day get none');

-- ======================================================================================================
-- Savings goals
-- ======================================================================================================
insert into ids select 'goal', public.create_savings_goal('Phone', 300000, (select today + 2 from d));
select is(public.generate_my_notifications(), 1, 'a goal whose date is two days away gets a reminder');
select is((select title from public.notifications where kind = 'goal_due'), 'Phone target date is in 2 days', 'saying when');
select is((select body from public.notifications where kind = 'goal_due'), 'RWF 300,000 still to set aside.', 'and what is left');
select is(public.generate_my_notifications(), 0, 'only once');

insert into ids select 'done', public.create_savings_goal('Reached', 1000, (select today + 2 from d));
select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'done'), 'contribution', 1000, (select today from d));
insert into ids select 'farg', public.create_savings_goal('Far goal', 1000, (select today + 20 from d));
insert into ids select 'archg', public.create_savings_goal('Archived goal', 1000, (select today + 2 from d));
select public.set_goal_archived((select id from ids where name = 'archg'), true);
insert into ids select 'nodate', public.create_savings_goal('No date', 1000);
select is(public.generate_my_notifications(), 0, 'a reached goal, a far one, an archived one and one with no date get none');

-- ======================================================================================================
-- Preferences decide what is created
-- ======================================================================================================
select lives_ok($$select public.set_notification_preferences(false,false,false,3,false,time '21:00',time '07:00')$$, 'preferences can be saved');
insert into ids select 'quiet1', public.create_recurring_item('bill', 'Switched off', 1000, 'yearly', (select today + 1 from d), null,
  (select id from public.categories where is_system and name = 'Housing'));
insert into ids select 'goalq', public.create_savings_goal('Switched off goal', 1000, (select today + 1 from d));
insert into ids select 'debtq', public.create_debt('Switched off debt', null, 1000, null, (select day1 from due));
select is(public.generate_my_notifications(), 0, 'with every kind off nothing is created');
select lives_ok($$select public.set_notification_preferences(true,false,false,3,false,time '21:00',time '07:00')$$, 'bills on');
select is(public.generate_my_notifications(), 1, 'only bills are created');
select lives_ok($$select public.set_notification_preferences(true,true,false,3,false,time '21:00',time '07:00')$$, 'debts on');
select is(public.generate_my_notifications(), 1, 'then the debt');
select lives_ok($$select public.set_notification_preferences(true,true,true,3,false,time '21:00',time '07:00')$$, 'goals on');
select is(public.generate_my_notifications(), 1, 'then the goal');

-- The lead time
insert into ids select 'fiveday', public.create_recurring_item('bill', 'Five days out', 1000, 'yearly', (select today + 5 from d), null,
  (select id from public.categories where is_system and name = 'Housing'));
select is(public.generate_my_notifications(), 0, 'a bill five days out is not yet reminded about at three days ahead');
select lives_ok($$select public.set_notification_preferences(true,true,true,5,false,time '21:00',time '07:00')$$, 'five days ahead');
select is(public.generate_my_notifications(), 1, 'now it is');
select lives_ok($$select public.set_notification_preferences(true,true,true,0,false,time '21:00',time '07:00')$$, 'on the day only is allowed');
select is((public.get_notification_preferences() ->> 'lead_days')::int, 0, 'and is saved');
select lives_ok($$select public.set_notification_preferences(true,true,true,3,true,time '22:30',time '06:15')$$, 'quiet hours can be set');
select is(public.get_notification_preferences() ->> 'quiet_start', '22:30', 'the start is saved');
select is(public.get_notification_preferences() ->> 'quiet_end', '06:15', 'and the end');
select is((select count(*) from public.audit_logs where action = 'notification_preferences.updated'), 7::bigint, 'each change is audited');

-- ======================================================================================================
-- Quiet hours move only the time a push copy may be sent
-- ======================================================================================================
reset role;
update public.notification_preferences set quiet_hours_enabled = true, quiet_start = time '21:00', quiet_end = time '07:00'
 where user_id = 'aaaaaaaa-0000-0000-0000-000000000001';
select is(public.notification_push_time('aaaaaaaa-0000-0000-0000-000000000001', timestamptz '2027-03-10 20:00:00+02'),
          timestamptz '2027-03-10 20:00:00+02', 'before the quiet period it is sent now');
select is(public.notification_push_time('aaaaaaaa-0000-0000-0000-000000000001', timestamptz '2027-03-10 22:00:00+02'),
          timestamptz '2027-03-11 07:00:00+02', 'late evening waits until the morning');
select is(public.notification_push_time('aaaaaaaa-0000-0000-0000-000000000001', timestamptz '2027-03-10 03:00:00+02'),
          timestamptz '2027-03-10 07:00:00+02', 'the small hours wait until the same morning');
select is(public.notification_push_time('aaaaaaaa-0000-0000-0000-000000000001', timestamptz '2027-03-10 07:00:00+02'),
          timestamptz '2027-03-10 07:00:00+02', 'the end of the period is not quiet');
select is(public.notification_push_time('aaaaaaaa-0000-0000-0000-000000000001', timestamptz '2027-03-10 21:00:00+02'),
          timestamptz '2027-03-11 07:00:00+02', 'the start of the period is quiet');
update public.notification_preferences set quiet_start = time '13:00', quiet_end = time '15:00'
 where user_id = 'aaaaaaaa-0000-0000-0000-000000000001';
select is(public.notification_push_time('aaaaaaaa-0000-0000-0000-000000000001', timestamptz '2027-03-10 14:00:00+02'),
          timestamptz '2027-03-10 15:00:00+02', 'a period inside one day works too');
select is(public.notification_push_time('aaaaaaaa-0000-0000-0000-000000000001', timestamptz '2027-03-10 15:00:00+02'),
          timestamptz '2027-03-10 15:00:00+02', 'and ends exactly');
update public.notification_preferences set quiet_hours_enabled = false
 where user_id = 'aaaaaaaa-0000-0000-0000-000000000001';
select is(public.notification_push_time('aaaaaaaa-0000-0000-0000-000000000001', timestamptz '2027-03-10 14:00:00+02'),
          timestamptz '2027-03-10 14:00:00+02', 'with quiet hours off it is always now');
select is(public.notification_push_time('bbbbbbbb-0000-0000-0000-000000000002', timestamptz '2027-03-10 23:00:00+02'),
          timestamptz '2027-03-10 23:00:00+02', 'and for someone who never set any');
-- A reminder made during quiet hours is still in the inbox, just held back for push
update public.notification_preferences set quiet_hours_enabled = true, quiet_start = time '00:00', quiet_end = time '23:59'
 where user_id = 'aaaaaaaa-0000-0000-0000-000000000001';
set local role authenticated;
insert into ids select 'q2', public.create_recurring_item('bill', 'Held back', 1000, 'yearly', (select today + 1 from d), null,
  (select id from public.categories where is_system and name = 'Housing'));
select is(public.generate_my_notifications(), 1, 'a reminder is still created during quiet hours');
select is((select push_after >= now() - interval '1 second' from public.notifications where title like 'Held back%'), true, 'with a push time that is not in the past');
select is((select count(*) from public.notifications where title like 'Held back%'), 1::bigint, 'and it is in the inbox');
reset role;
update public.notification_preferences set quiet_hours_enabled = false where user_id = 'aaaaaaaa-0000-0000-0000-000000000001';
set local role authenticated;

-- ======================================================================================================
-- Reading and marking read
-- ======================================================================================================
create temp table inbox as select public.get_notifications() as j;
grant all on inbox to anon, authenticated;
select is((select (j ->> 'unread')::int from inbox), (select count(*)::int from public.notifications), 'everything starts unread');
select is(jsonb_array_length((select j -> 'items' from inbox)), (select count(*)::int from public.notifications), 'and is listed');
select is(jsonb_array_length(public.get_notifications(2) -> 'items'), 2, 'the list can be limited');
select is((select (j -> 'items' -> 0 ->> 'is_read')::boolean from inbox), false, 'an item says it is unread');

select lives_ok($$select public.mark_notification_read((select id from public.notifications where kind = 'bill_overdue'))$$, 'one can be marked read');
select is((public.get_notifications() ->> 'unread')::int, (select count(*)::int - 1 from public.notifications), 'the unread count falls by one');
select lives_ok($$select public.mark_notification_read((select id from public.notifications where kind = 'bill_overdue'))$$, 'marking twice is harmless');
select is((select count(*) from public.notifications where read_at is not null), 1::bigint, 'still one read');
select throws_like($$select public.mark_notification_read(gen_random_uuid())$$, '%NOTIFICATION_NOT_FOUND%', 'an unknown one is refused');
select is(public.mark_all_notifications_read(), (select count(*)::int - 1 from public.notifications), 'all the rest can be marked read');
select is((public.get_notifications() ->> 'unread')::int, 0, 'nothing is unread');
select is(public.mark_all_notifications_read(), 0, 'and marking all again changes nothing');
select is(public.generate_my_notifications(), 0, 'generating does not bring back what was read');

-- Nothing here touches the ledger
select is((select count(*) from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 4::bigint, 'reminders posted nothing (only the four payments made in this test)');

-- ======================================================================================================
-- Append-only and direct writes
-- ======================================================================================================
select throws_like($$update public.notifications set read_at = null$$, '%permission denied%', 'a client cannot edit a notification directly');
select throws_like($$delete from public.notifications$$, '%permission denied%', 'or delete one');
select throws_like($$insert into public.notifications (user_id, kind, title, body, entity_type, entity_id, dedupe_key) values ('aaaaaaaa-0000-0000-0000-000000000001', 'bill_due', 'x', 'y', 'debt', gen_random_uuid(), 'k')$$, '%permission denied%', 'or write one');
select throws_like($$insert into public.notification_preferences (user_id) values ('aaaaaaaa-0000-0000-0000-000000000001')$$, '%permission denied%', 'or write the preferences directly');

-- ======================================================================================================
-- Another user sees nothing and changes nothing
-- ======================================================================================================
insert into ids select 'unread1', public.create_recurring_item('bill', 'Left unread', 1000, 'yearly', (select today + 1 from d), null,
  (select id from public.categories where is_system and name = 'Housing'));
select is(public.generate_my_notifications(), 1, 'I have one unread reminder');
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
select is((public.get_notifications() ->> 'unread')::int, 0, 'another user has none unread');
select is(jsonb_array_length(public.get_notifications() -> 'items'), 0, 'and none listed');
select is((select count(*) from public.notifications), 0::bigint, 'nor in the table');
select throws_like($$select public.mark_notification_read((select id from ids where name = 'rent'))$$, '%NOTIFICATION_NOT_FOUND%', 'they cannot mark mine read');
select is(public.mark_all_notifications_read(), 0, 'marking all read touches only their own');
select is(public.generate_my_notifications(), 0, 'and generating for them creates nothing from my data');
select is((public.get_notification_preferences() ->> 'lead_days')::int, 3, 'their preferences are their own');
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
select is((public.get_notifications() ->> 'unread')::int, 1, 'my unread reminder was not marked read or removed by that');
select is((select count(*) from public.notifications where user_id = 'aaaaaaaa-0000-0000-0000-000000000001' and read_at is not null) > 5, true, 'and are still read');

-- ======================================================================================================
-- Permissions
-- ======================================================================================================
select is(has_function_privilege('authenticated', 'public.generate_notifications_for(uuid)', 'execute'), false, 'a client cannot generate for another user');
select is(has_function_privilege('authenticated', 'public.generate_all_notifications()', 'execute'), false, 'or for everyone');
select is(has_function_privilege('anon', 'public.generate_all_notifications()', 'execute'), false, 'and neither can anon');
select is(has_function_privilege('authenticated', 'public.notification_push_time(uuid, timestamptz)', 'execute'), false, 'the push time helper is internal');
select is(has_function_privilege('authenticated', 'public.notification_prefs(uuid)', 'execute'), false, 'so are the preferences in force');
select is(has_function_privilege('authenticated', 'public.generate_my_notifications()', 'execute'), true, 'a signed-in user can generate their own');
set local role anon;
select throws_like($$select public.get_notifications()$$, '%permission denied for function%', 'anon cannot read notifications');
select throws_like($$select public.generate_my_notifications()$$, '%permission denied for function%', 'or generate');
select throws_like($$select public.mark_all_notifications_read()$$, '%permission denied for function%', 'or mark read');
select throws_like($$select public.set_notification_preferences(true,true,true,3,false,time '21:00',time '07:00')$$, '%permission denied for function%', 'or set preferences');
select throws_like($$select count(*) from public.notifications$$, '%permission denied for table%', 'or read the table');

-- The scheduler entry point works as the owner, for every person
reset role;
select is(public.generate_all_notifications() >= 0, true, 'the scheduler entry point runs for everyone');

-- ======================================================================================================
-- Read-only while account deletion is pending (user A)
-- ======================================================================================================
set local role authenticated;
insert into ids select 'pending_bill', public.create_recurring_item('bill', 'While pending', 1000, 'yearly', (select today + 1 from d), null,
  (select id from public.categories where is_system and name = 'Housing'));
select public.request_account_deletion();
select is(public.generate_my_notifications(), 0, 'nothing is generated');
select is((select count(*) from public.notifications where title like 'While pending%'), 0::bigint, 'so no reminder exists for it');
select is(jsonb_array_length(public.get_notifications() -> 'items') > 0, true, 'reading still works');
select is(public.get_notification_preferences() ->> 'quiet_start', '00:00', 'so do the preferences');
select throws_like($$select public.set_notification_preferences(true,true,true,3,false,time '21:00',time '07:00')$$, '%ACCOUNT_DELETION_PENDING%', 'changing them is blocked');
select throws_like($$select public.mark_notification_read((select id from public.notifications where kind = 'bill_overdue'))$$, '%ACCOUNT_DELETION_PENDING%', 'marking read is blocked');
select public.cancel_account_deletion();
select is(public.generate_my_notifications(), 1, 'after cancelling the reminder is created');

-- ======================================================================================================
-- Removal with the account (user C)
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', true);
select set_config('request.jwt.claims', '{"sub":"cccccccc-0000-0000-0000-000000000003"}', true);
insert into ids select 'cgoal', public.create_savings_goal('C goal', 1000, (select today + 1 from d));
select public.set_notification_preferences(true,true,true,3,true,time '21:00',time '07:00');
select is(public.generate_my_notifications(), 1, 'user C gets a reminder');
select public.request_account_deletion();
reset role;
update public.profiles set deletion_requested_at = now() - interval '31 days', deletion_scheduled_for = now() - interval '1 day' where id = 'cccccccc-0000-0000-0000-000000000003';
select is(public.purge_deleted_accounts(), 1::integer, 'the purge removes the user');
select is((select count(*) from public.notifications where user_id = 'cccccccc-0000-0000-0000-000000000003'), 0::bigint, 'and their notifications');
select is((select count(*) from public.notification_preferences where user_id = 'cccccccc-0000-0000-0000-000000000003'), 0::bigint, 'and preferences');
select is((select count(*) from public.notifications where user_id = 'aaaaaaaa-0000-0000-0000-000000000001') > 5, true, 'while other users are untouched');

select * from finish();
rollback;
