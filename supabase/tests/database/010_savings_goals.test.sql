-- pgTAP: savings goals.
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

create function pg_temp.goal_field(p_id uuid, p_col text) returns text language sql as $$
  select g ->> p_col from jsonb_array_elements(public.get_savings_goals() -> 'goals') g where g ->> 'id' = p_id::text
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
  ('a2000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-000000000001', 'Savings', 'savings', 0),
  ('a3000000-0000-0000-0000-000000000003', 'aaaaaaaa-0000-0000-0000-000000000001', 'Old', 'savings', 0);

-- ======================================================================================================
-- Creating a goal
-- ======================================================================================================
select is(public.get_savings_goals() -> 'goals', '[]'::jsonb, 'no goals to begin with');
select is((public.get_savings_goals() ->> 'today')::date, (select today from d), 'today is in the profile''s time zone');

insert into ids select 'phone', public.create_savings_goal('  New phone  ', 300000, (select today + 90 from d));
select is((select name from public.savings_goals where id = (select id from ids where name = 'phone')), 'New phone', 'the name is trimmed');
select is(pg_temp.goal_field((select id from ids where name = 'phone'), 'saved'), '0', 'nothing is saved yet');
select is(pg_temp.goal_field((select id from ids where name = 'phone'), 'remaining'), '300000', 'all of it remains');
select is(pg_temp.goal_field((select id from ids where name = 'phone'), 'is_complete'), 'false', 'not complete');
select is(pg_temp.goal_field((select id from ids where name = 'phone'), 'days_left'), '90', 'days left are counted from today');
-- 300000 over 90 days at 30.4375 days a month = 101,458.33 -> 101,459
select is(pg_temp.goal_field((select id from ids where name = 'phone'), 'monthly_needed'), '101459', 'what is needed each month is rounded up');
select is(pg_temp.goal_field((select id from ids where name = 'phone'), 'is_overdue'), 'false', 'not overdue');

insert into ids select 'open', public.create_savings_goal('Emergency fund', 1000000);
select is(pg_temp.goal_field((select id from ids where name = 'open'), 'monthly_needed'), null, 'no target date means no monthly amount');
select is(pg_temp.goal_field((select id from ids where name = 'open'), 'days_left'), null, 'and no days left');
insert into ids select 'today', public.create_savings_goal('Due today', 5000, (select today from d));
select is(pg_temp.goal_field((select id from ids where name = 'today'), 'monthly_needed'), '5000', 'a goal due today needs all of it now');
select is((select count(*) from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 0::bigint, 'goals post nothing');

select throws_like($$select public.create_savings_goal('   ',1)$$, '%INVALID_NAME%', 'a blank name is refused');
select throws_like($$select public.create_savings_goal(repeat('x',81),1)$$, '%INVALID_NAME%', 'a name over 80 characters is refused');
select throws_like($$select public.create_savings_goal('X',0)$$, '%INVALID_AMOUNT%', 'the target must be above zero');
select throws_like($$select public.create_savings_goal('X',-1)$$, '%INVALID_AMOUNT%', 'not negative');
select throws_like($$select public.create_savings_goal('X',null)$$, '%INVALID_AMOUNT%', 'and present');
select throws_like($$select public.create_savings_goal('X',1,(select today - 1 from d))$$, '%INVALID_TARGET_DATE%', 'a target date in the past is refused');
select throws_like($$select public.create_savings_goal('X',1,(select today + 20000 from d))$$, '%INVALID_TARGET_DATE%', 'and one more than fifty years away');
select throws_like($$select public.create_savings_goal('X',1,null,gen_random_uuid())$$, '%ACCOUNT_NOT_FOUND_OR_NOT_OWNED%', 'an unknown account is refused');
select is((select count(*) from public.savings_goals where name = 'X'), 0::bigint, 'nothing was created by the refused calls');

reset role;
update public.financial_accounts set is_active = false where id = 'a3000000-0000-0000-0000-000000000003';
set local role authenticated;
select throws_like($$select public.create_savings_goal('X',1,null,'a3000000-0000-0000-0000-000000000003')$$, '%ACCOUNT_ARCHIVED%', 'an archived account is refused');

-- ======================================================================================================
-- Contributions are planning records, not ledger movements
-- ======================================================================================================
create temp table before_figures as
select (select current_balance::bigint from public.account_balances where account_id = 'a1000000-0000-0000-0000-000000000001') as bank,
       (select count(*) from public.transactions) as txs,
       (public.get_budget_status(date_trunc('month', (select today from d))::date) ->> 'received_income')::bigint as received,
       (public.get_budget_status(date_trunc('month', (select today from d))::date) ->> 'total_spent')::bigint as spent;
grant all on before_figures to anon, authenticated;

insert into ids select 'c1', public.add_goal_contribution('10000000-0000-0000-0000-000000000001', (select id from ids where name = 'phone'), 'contribution', 100000, (select today - 2 from d), 'first part');
select is(pg_temp.goal_field((select id from ids where name = 'phone'), 'saved'), '100000', 'a contribution is saved');
select is(pg_temp.goal_field((select id from ids where name = 'phone'), 'remaining'), '200000', 'and reduces what remains');
select is(pg_temp.goal_field((select id from ids where name = 'phone'), 'last_contribution_on')::date, (select today - 2 from d), 'the last contribution date is reported');
select is((select count(*) from public.transactions), (select txs from before_figures), 'it posts no transaction');
select is((select current_balance::bigint from public.account_balances where account_id = 'a1000000-0000-0000-0000-000000000001'), (select bank from before_figures), 'and changes no balance');
select is((public.get_budget_status(date_trunc('month', (select today from d))::date) ->> 'received_income')::bigint, (select received from before_figures), 'it is not income');
select is((public.get_budget_status(date_trunc('month', (select today from d))::date) ->> 'total_spent')::bigint, (select spent from before_figures), 'and not spending');

select is(public.add_goal_contribution('10000000-0000-0000-0000-000000000001', (select id from ids where name = 'phone'), 'contribution', 100000, (select today - 2 from d), 'first part'), (select id from ids where name = 'c1'), 'a retry with the same operation id returns the same record');
select is((select count(*) from public.goal_contributions where goal_id = (select id from ids where name = 'phone')), 1::bigint, 'and adds no second one');
select throws_like($$select public.add_goal_contribution('10000000-0000-0000-0000-000000000001', (select id from ids where name = 'phone'), 'contribution', 5, (select today from d))$$, '%IDEMPOTENCY_KEY_REUSED%', 'the same id with different details is refused');

select lives_ok($$select public.add_goal_contribution('10000000-0000-0000-0000-000000000002', (select id from ids where name = 'phone'), 'contribution', 50000, (select today from d))$$, 'another contribution');
select is(pg_temp.goal_field((select id from ids where name = 'phone'), 'saved'), '150000', 'they add up');
select is((select note from public.goal_contributions where operation_id = '10000000-0000-0000-0000-000000000002'), null, 'a note is optional');

select lives_ok($$select public.add_goal_contribution('10000000-0000-0000-0000-000000000003', (select id from ids where name = 'phone'), 'withdrawal', 20000, (select today from d), 'bought a case')$$, 'money can be taken back out');
select is(pg_temp.goal_field((select id from ids where name = 'phone'), 'saved'), '130000', 'a withdrawal reduces what is saved');
select throws_like($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'phone'), 'withdrawal', 130001, (select today from d))$$, '%GOAL_INSUFFICIENT_SAVED%', 'a withdrawal cannot exceed what is saved');
select lives_ok($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'phone'), 'withdrawal', 130000, (select today from d))$$, 'but all of it can be taken out');
select is(pg_temp.goal_field((select id from ids where name = 'phone'), 'saved'), '0', 'leaving nothing saved');

select throws_like($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'phone'), 'gift', 1, (select today from d))$$, '%INVALID_CONTRIBUTION_KIND%', 'the kind must be known');
select throws_like($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'phone'), 'contribution', 0, (select today from d))$$, '%INVALID_AMOUNT%', 'an amount above zero is required');
select throws_like($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'phone'), 'contribution', 1, (select today + 1 from d))$$, '%INVALID_DATE%', 'a future date is refused');
select throws_like($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'phone'), 'contribution', 1, date '1999-12-31')$$, '%INVALID_DATE%', 'and one before 2000');
select throws_like($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'phone'), 'contribution', 1, null)$$, '%INVALID_DATE%', 'a date is required');
select throws_like($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'phone'), 'contribution', 1, (select today from d), repeat('x', 201))$$, '%INPUT_TOO_LONG%', 'a note over 200 characters is refused');
select throws_like($$select public.add_goal_contribution(null, (select id from ids where name = 'phone'), 'contribution', 1, (select today from d))$$, '%OPERATION_ID_REQUIRED%', 'an operation id is required');
select throws_like($$select public.add_goal_contribution(gen_random_uuid(), gen_random_uuid(), 'contribution', 1, (select today from d))$$, '%GOAL_NOT_FOUND%', 'an unknown goal is refused');

-- Complete
select lives_ok($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'today'), 'contribution', 5000, (select today from d))$$, 'fund a small goal in full');
select is(pg_temp.goal_field((select id from ids where name = 'today'), 'is_complete'), 'true', 'it is complete');
select is(pg_temp.goal_field((select id from ids where name = 'today'), 'remaining'), '0', 'nothing remains');
select is(pg_temp.goal_field((select id from ids where name = 'today'), 'monthly_needed'), null, 'and nothing is needed');
select lives_ok($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'today'), 'contribution', 1000, (select today from d))$$, 'saving more than the target is allowed');
select is(pg_temp.goal_field((select id from ids where name = 'today'), 'saved'), '6000', 'the saved amount can exceed the target');
select is(pg_temp.goal_field((select id from ids where name = 'today'), 'remaining'), '0', 'and remaining is never negative');

-- ======================================================================================================
-- Basing a contribution on a real transfer (no double counting)
-- ======================================================================================================
insert into ids select 'goal2', public.create_savings_goal('Land', 2000000, null, 'a2000000-0000-0000-0000-000000000002');
insert into ids select 'xfer', public.create_account_transfer('20000000-0000-0000-0000-000000000001', 'a1000000-0000-0000-0000-000000000001', 'a2000000-0000-0000-0000-000000000002', 100000, 'to savings', now());
create temp table legs as
select id, account_id, transaction_type, amount from public.transactions where transaction_type in ('transfer_in', 'transfer_out');
grant all on legs to anon, authenticated;

select is(jsonb_array_length(public.get_linkable_transfers((select id from ids where name = 'goal2'))), 1, 'the transfer into the goal''s account can be linked');
select is((public.get_linkable_transfers((select id from ids where name = 'goal2')) -> 0 ->> 'available')::bigint, 100000::bigint, 'with all of it available');
select is(public.get_linkable_transfers((select id from ids where name = 'goal2')) -> 0 ->> 'account_name', 'Savings', 'and says which account');
select is(jsonb_array_length(public.get_linkable_transfers((select id from ids where name = 'phone'))), 1, 'a goal with no account sees transfers into any account');

select lives_ok($$select public.add_goal_contribution('30000000-0000-0000-0000-000000000001', (select id from ids where name = 'goal2'), 'contribution', 60000, (select today from d), null, (select id from legs where transaction_type = 'transfer_in'))$$, 'earmark part of the transfer');
select is((public.get_linkable_transfers((select id from ids where name = 'goal2')) -> 0 ->> 'available')::bigint, 40000::bigint, 'that much less is available');
select throws_like($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'goal2'), 'contribution', 40001, (select today from d), null, (select id from legs where transaction_type = 'transfer_in'))$$, '%GOAL_TRANSFER_OVER_ALLOCATED%', 'more than the transfer cannot be earmarked from it');
select throws_like($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'phone'), 'contribution', 40001, (select today from d), null, (select id from legs where transaction_type = 'transfer_in'))$$, '%GOAL_TRANSFER_OVER_ALLOCATED%', 'not even for a different goal');
select lives_ok($$select public.add_goal_contribution('30000000-0000-0000-0000-000000000002', (select id from ids where name = 'phone'), 'contribution', 40000, (select today from d), null, (select id from legs where transaction_type = 'transfer_in'))$$, 'the rest can go to another goal');
select is(public.get_linkable_transfers((select id from ids where name = 'goal2')), '[]'::jsonb, 'then nothing is left to link');
select throws_like($$select public.add_goal_contribution('10000000-0000-0000-0000-000000000001', (select id from ids where name = 'phone'), 'contribution', 100000, (select today - 2 from d), 'first part', (select id from legs where transaction_type = 'transfer_in'))$$, '%IDEMPOTENCY_KEY_REUSED%', 'replaying an operation but pointing it at a transfer is refused, not silently linked');

select throws_like($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'goal2'), 'contribution', 1, (select today from d), null, (select id from legs where transaction_type = 'transfer_out'))$$, '%GOAL_TRANSFER_REQUIRED%', 'only a transfer into an account can be linked, not one out');
select throws_like($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'goal2'), 'withdrawal', 1, (select today from d), null, (select id from legs where transaction_type = 'transfer_in'))$$, '%WITHDRAWAL_CANNOT_LINK_TRANSFER%', 'a withdrawal cannot link one');
select throws_like($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'goal2'), 'contribution', 1, (select today from d), null, gen_random_uuid())$$, '%TRANSACTION_NOT_FOUND%', 'an unknown transaction is refused');

-- a transfer into a different account than the goal's
select public.create_account_transfer('20000000-0000-0000-0000-000000000002', 'a2000000-0000-0000-0000-000000000002', 'a1000000-0000-0000-0000-000000000001', 5000, 'back', now());
select throws_like($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'goal2'), 'contribution', 1, (select today from d), null, (select id from public.transactions where transaction_type = 'transfer_in' and account_id = 'a1000000-0000-0000-0000-000000000001'))$$, '%GOAL_TRANSFER_WRONG_ACCOUNT%', 'a transfer into another account does not fit a goal tied to one');
select is(pg_temp.goal_field((select id from ids where name = 'goal2'), 'saved'), '60000', 'the linked contribution is saved');

-- Reversing the transfer: contributions based on it stop counting
select public.reverse_transfer('40000000-0000-0000-0000-000000000001', (select id from ids where name = 'xfer'), 'wrong account');
select is(pg_temp.goal_field((select id from ids where name = 'goal2'), 'saved'), '0', 'after the transfer is reversed its contribution no longer counts');
select is((select count(*) from public.goal_contributions where goal_id = (select id from ids where name = 'goal2')), 1::bigint, 'but the record stays');
select is((public.get_goal_contributions((select id from ids where name = 'goal2')) -> 0 ->> 'counts')::boolean, false, 'and is flagged as not counting');
select throws_like($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'goal2'), 'contribution', 1, (select today from d), null, (select id from legs where transaction_type = 'transfer_in'))$$, '%GOAL_TRANSFER_REVERSED%', 'a reversed transfer cannot be linked again');
select is(public.get_linkable_transfers((select id from ids where name = 'goal2')), '[]'::jsonb, 'nor is it offered');
select is(pg_temp.goal_field((select id from ids where name = 'phone'), 'saved'), '0', 'the other goal, whose contribution was also based on it, lost it too');

-- ======================================================================================================
-- History
-- ======================================================================================================
select is(jsonb_array_length(public.get_goal_contributions((select id from ids where name = 'phone'))), 5, 'the history lists every record');
select is(public.get_goal_contributions((select id from ids where name = 'phone')) -> 0 ->> 'kind', 'contribution', 'newest first');
select is(jsonb_array_length(public.get_goal_contributions((select id from ids where name = 'phone'), 2)), 2, 'a limit can be given');
select is(jsonb_array_length(public.get_goal_contributions((select id from ids where name = 'phone'), 0)), 1, 'and is kept at one or more');
select throws_like($$select public.get_goal_contributions(gen_random_uuid())$$, '%GOAL_NOT_FOUND%', 'an unknown goal is refused');

-- ======================================================================================================
-- Changing, archiving
-- ======================================================================================================
select lives_ok($$select public.update_savings_goal((select id from ids where name = 'phone'), 'Phone', 250000, (select today + 60 from d))$$, 'a goal can be changed');
select is(pg_temp.goal_field((select id from ids where name = 'phone'), 'remaining'), '250000', 'remaining follows the new target');
select is((select count(*) from public.goal_contributions where goal_id = (select id from ids where name = 'phone')), 5::bigint, 'the history is untouched');
select lives_ok($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'phone'), 'contribution', 30000, (select today from d))$$, 'save 30,000');
select lives_ok($$select public.update_savings_goal((select id from ids where name = 'phone'), 'Phone', 30000, (select today + 60 from d))$$, 'the target can go below what is saved');
select is(pg_temp.goal_field((select id from ids where name = 'phone'), 'is_complete'), 'true', 'which completes it');
select throws_like($$select public.update_savings_goal((select id from ids where name = 'phone'), '', 1)$$, '%INVALID_NAME%', 'a blank name is refused on update');
select throws_like($$select public.update_savings_goal((select id from ids where name = 'phone'), 'Phone', 1, (select today - 3 from d))$$, '%INVALID_TARGET_DATE%', 'a new past date is refused');
select throws_like($$select public.update_savings_goal(gen_random_uuid(), 'X', 1)$$, '%GOAL_NOT_FOUND%', 'an unknown goal is refused on update');

-- an unchanged past date is kept: make one overdue as time passing would
reset role;
update public.savings_goals set target_date = (select today - 5 from d) where id = (select id from ids where name = 'open');
set local role authenticated;
select is(pg_temp.goal_field((select id from ids where name = 'open'), 'is_overdue'), 'true', 'an unmet goal past its date is overdue');
select is(pg_temp.goal_field((select id from ids where name = 'open'), 'monthly_needed'), null, 'with no monthly amount');
select lives_ok($$select public.update_savings_goal((select id from ids where name = 'open'), 'Emergency fund', 1200000, (select today - 5 from d))$$, 'it can be edited without choosing a new date');

select lives_ok($$select public.set_goal_archived((select id from ids where name = 'open'), true)$$, 'archive a goal');
select is(pg_temp.goal_field((select id from ids where name = 'open'), 'is_archived'), 'true', 'it is flagged archived');
select throws_like($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'open'), 'contribution', 1, (select today from d))$$, '%GOAL_ARCHIVED%', 'nothing can be added to an archived goal');
select throws_like($$select public.update_savings_goal((select id from ids where name = 'open'), 'Emergency fund', 1)$$, '%GOAL_ARCHIVED%', 'or changed');
select lives_ok($$select public.set_goal_archived((select id from ids where name = 'open'), true)$$, 'archiving twice does nothing');
select is((select count(*) from public.audit_logs where action = 'goal.archived' and entity_id = (select id from ids where name = 'open')), 1::bigint, 'and is audited once');
select lives_ok($$select public.set_goal_archived((select id from ids where name = 'open'), false)$$, 'it can be brought back');
select lives_ok($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'open'), 'contribution', 100, (select today from d))$$, 'and used again');
select throws_like($$select public.set_goal_archived(gen_random_uuid(), true)$$, '%GOAL_NOT_FOUND%', 'an unknown goal is refused when archiving');

-- the response is ordered: open goals first, archived last
select lives_ok($$select public.set_goal_archived((select id from ids where name = 'today'), true)$$, 'archive a completed goal');
select is(public.get_savings_goals() -> 'goals' -> -1 ->> 'is_archived', 'true', 'archived goals come last');

-- ======================================================================================================
-- Isolation between users
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
insert into public.financial_accounts (id, user_id, name, account_type) values ('b1000000-0000-0000-0000-000000000001','bbbbbbbb-0000-0000-0000-000000000002','B bank','bank');

select is((select count(*) from public.savings_goals), 0::bigint, 'B sees none of A''s goals');
select is((select count(*) from public.goal_contributions), 0::bigint, 'or contributions');
select is(public.get_savings_goals() -> 'goals', '[]'::jsonb, 'B''s list is empty');
select throws_like($$select public.get_goal_contributions((select id from ids where name = 'phone'))$$, '%GOAL_NOT_FOUND%', 'B cannot read A''s history');
select throws_like($$select public.get_linkable_transfers((select id from ids where name = 'phone'))$$, '%GOAL_NOT_FOUND%', 'or A''s linkable transfers');
select throws_like($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'phone'), 'contribution', 1, current_date)$$, '%GOAL_NOT_FOUND%', 'B cannot add to A''s goal');
select throws_like($$select public.update_savings_goal((select id from ids where name = 'phone'), 'Mine', 1)$$, '%GOAL_NOT_FOUND%', 'or change it');
select throws_like($$select public.set_goal_archived((select id from ids where name = 'phone'), true)$$, '%GOAL_NOT_FOUND%', 'or archive it');
select throws_like($$select public.create_savings_goal('X', 1, null, 'a1000000-0000-0000-0000-000000000001')$$, '%ACCOUNT_NOT_FOUND_OR_NOT_OWNED%', 'B cannot attach A''s account');
select throws_like($$insert into public.savings_goals (user_id, name, target_amount) values ('bbbbbbbb-0000-0000-0000-000000000002','Direct',1)$$, '%permission denied%', 'tables cannot be written directly');
select throws_like($$update public.savings_goals set target_amount = 1$$, '%permission denied%', 'nor updated');
select throws_like($$delete from public.goal_contributions$$, '%permission denied%', 'nor deleted from');
-- a transfer of B's own cannot be linked to A's goal id, and A's transfer cannot be linked to B's goal
insert into ids select 'bgoal', public.create_savings_goal('B goal', 1000);
select throws_like($$select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'bgoal'), 'contribution', 1, current_date, null, (select id from legs where transaction_type = 'transfer_in'))$$, '%TRANSACTION_NOT_FOUND%', 'B cannot base a contribution on A''s transfer');

-- ======================================================================================================
-- Permissions and append-only history
-- ======================================================================================================
select throws_like($$select public.goal_saved_amount(gen_random_uuid(), gen_random_uuid())$$, '%permission denied for function%', 'internal helpers are not callable by clients');
select throws_like($$select public.transfer_earmarked_amount(gen_random_uuid(), gen_random_uuid())$$, '%permission denied for function%', 'not even the earmark helper');
select throws_like($$select public.goal_contribution_counts(null, gen_random_uuid())$$, '%permission denied for function%', 'or the counting helper');

reset role;
set local role anon;
select throws_like($$select public.get_savings_goals()$$, '%permission denied for function%', 'anon cannot read goals');
select throws_like($$select public.create_savings_goal('X',1)$$, '%permission denied for function%', 'anon cannot create one');
select throws_like($$select public.add_goal_contribution(gen_random_uuid(), gen_random_uuid(), 'contribution', 1, current_date)$$, '%permission denied for function%', 'anon cannot contribute');
select throws_like($$select public.get_linkable_transfers(gen_random_uuid())$$, '%permission denied for function%', 'anon cannot list transfers');
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub', '', true);
select set_config('request.jwt.claims', '', true);
select throws_like($$select public.get_savings_goals()$$, '%AUTHENTICATION_REQUIRED%', 'a missing identity is rejected');
select throws_like($$select public.create_savings_goal('X',1)$$, '%AUTHENTICATION_REQUIRED%', 'on every call');

reset role;
select throws_like($$update public.goal_contributions set amount = 1$$, '%LEDGER_IMMUTABLE%', 'contributions cannot be rewritten');
select throws_like($$delete from public.goal_contributions$$, '%LEDGER_IMMUTABLE%', 'or deleted');

-- ======================================================================================================
-- Read-only while account deletion is pending (user A)
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;
select public.request_account_deletion();
select is(jsonb_array_length(public.get_savings_goals() -> 'goals') > 0, true, 'reading still works');
select is(jsonb_array_length(public.get_goal_contributions((select id from ids where name = 'phone'))) > 0, true, 'so does the history');
select throws_like($$select public.create_savings_goal('X',1)$$, '%ACCOUNT_DELETION_PENDING%', 'creating is blocked');
select throws_like($$select public.update_savings_goal((select id from ids where name = 'phone'),'Phone',1)$$, '%ACCOUNT_DELETION_PENDING%', 'changing is blocked');
select throws_like($$select public.set_goal_archived((select id from ids where name = 'phone'),true)$$, '%ACCOUNT_DELETION_PENDING%', 'archiving is blocked');
select throws_like($$select public.add_goal_contribution(gen_random_uuid(),(select id from ids where name = 'phone'),'contribution',1,(select today from d))$$, '%ACCOUNT_DELETION_PENDING%', 'contributing is blocked');
select public.cancel_account_deletion();
select lives_ok($$select public.add_goal_contribution(gen_random_uuid(),(select id from ids where name = 'phone'),'contribution',1,(select today from d))$$, 'and it works again after cancelling');

-- ======================================================================================================
-- Limits, and removal with the account (user C)
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', true);
select set_config('request.jwt.claims', '{"sub":"cccccccc-0000-0000-0000-000000000003"}', true);
set local role authenticated;
insert into ids select 'cgoal', public.create_savings_goal('C goal', 1000);
select public.add_goal_contribution(gen_random_uuid(), (select id from ids where name = 'cgoal'), 'contribution', 400, (select today from d));

reset role;
insert into public.savings_goals (user_id, name, target_amount)
select 'cccccccc-0000-0000-0000-000000000003', 'Filler ' || n, 1 from generate_series(1, 49) n;
set local role authenticated;
select throws_like($$select public.create_savings_goal('One too many',1)$$, '%TOO_MANY_GOALS%', 'there is a limit of 50 goals');
select lives_ok($$select public.set_goal_archived((select id from public.savings_goals where name = 'Filler 1'),true)$$, 'archiving frees a place');
select lives_ok($$select public.create_savings_goal('Fits now',1)$$, 'so another fits');
select throws_like($$select public.set_goal_archived((select id from public.savings_goals where name = 'Filler 1'),false)$$, '%TOO_MANY_GOALS%', 'and bringing one back is limited too');

select public.request_account_deletion();
reset role;
update public.profiles set deletion_requested_at = now() - interval '31 days', deletion_scheduled_for = now() - interval '1 day' where id = 'cccccccc-0000-0000-0000-000000000003';
select is(public.purge_deleted_accounts(), 1::integer, 'the purge removes the user');
select is((select count(*) from public.savings_goals where user_id = 'cccccccc-0000-0000-0000-000000000003'), 0::bigint, 'and their goals');
select is((select count(*) from public.goal_contributions where user_id = 'cccccccc-0000-0000-0000-000000000003'), 0::bigint, 'and contributions');
select is((select count(*) from public.savings_goals where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 4::bigint, 'while other users are untouched');

select * from finish();
rollback;
