-- pgTAP: reports and drill-down to the transactions behind each total.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

create temp table m as
select (date_trunc('month', now() at time zone 'Africa/Kigali'))::date as cur,
       (date_trunc('month', now() at time zone 'Africa/Kigali') - interval '1 month')::date as prev,
       (date_trunc('month', now() at time zone 'Africa/Kigali') - interval '2 month')::date as prev2;
grant all on m to anon, authenticated;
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
  ('a1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Bank', 'bank', 0),
  ('a2000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-000000000001', 'Cash', 'cash', 0);

-- ======================================================================================================
-- An empty month
-- ======================================================================================================
select is((public.get_month_report((select cur from m)) ->> 'income')::bigint, 0::bigint, 'no income yet');
select is((public.get_month_report((select cur from m)) ->> 'spent')::bigint, 0::bigint, 'nothing spent yet');
select is(public.get_month_report((select cur from m)) -> 'spending', '[]'::jsonb, 'no spending lines');
select is(public.get_month_report((select cur from m)) -> 'income_sources', '[]'::jsonb, 'no income lines');
select is(public.get_month_report((select cur from m) + 12) ->> 'month', (select cur::text from m), 'any date in the month selects that month');

-- ======================================================================================================
-- This month
-- ======================================================================================================
select public.post_transaction('10000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',200000,'income','Salary',now());
select public.post_transaction('10000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',30000,'expense','Market',now());
select public.post_transaction('10000000-0000-0000-0000-000000000003','a1000000-0000-0000-0000-000000000001',20000,'expense','Supermarket',now());
select public.post_transaction('10000000-0000-0000-0000-000000000004','a1000000-0000-0000-0000-000000000001',15000,'expense','Bus pass',now());
select public.post_transaction('10000000-0000-0000-0000-000000000005','a1000000-0000-0000-0000-000000000001',5000,'expense','Something unlabelled',now());
select public.post_transaction('10000000-0000-0000-0000-000000000006','a1000000-0000-0000-0000-000000000001',4000,'refund','Returned item',now());
select public.create_account_transfer('30000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002',25000,'move',now());

select public.set_transaction_category((select id from public.transactions where description = 'Salary'),(select id from public.categories where is_system and name = 'Salary'));
select public.set_transaction_category((select id from public.transactions where description = 'Market'),(select id from public.categories where is_system and name = 'Food'));
select public.set_transaction_category((select id from public.transactions where description = 'Supermarket'),(select id from public.categories where is_system and name = 'Food'));
select public.set_transaction_category((select id from public.transactions where description = 'Returned item'),(select id from public.categories where is_system and name = 'Food'));
select public.set_transaction_category((select id from public.transactions where description = 'Bus pass'),(select id from public.categories where is_system and name = 'Transport'));

select public.reverse_transaction('20000000-0000-0000-0000-000000000001',(select id from public.transactions where description = 'Supermarket'),'entered twice');

-- Food: 30000 + 20000 - 4000 refund - 20000 reversed = 26000. Transport 15000. Uncategorised 5000. Total 46000.
select is((public.get_month_report((select cur from m)) ->> 'income')::bigint, 200000::bigint, 'income is what was received');
select is((public.get_month_report((select cur from m)) ->> 'spent')::bigint, 46000::bigint, 'spending nets refunds and reversals');
select is((public.get_month_report((select cur from m)) ->> 'net')::bigint, 154000::bigint, 'net is income less spending');
select is(jsonb_array_length(public.get_month_report((select cur from m)) -> 'spending'), 3, 'three spending lines (the transfer is not one)');
select is((select jsonb_agg(c ->> 'name') from jsonb_array_elements(public.get_month_report((select cur from m)) -> 'spending') c),
          '["Food","Transport",null]'::jsonb, 'largest first, uncategorised shown with no name');
select is((select jsonb_agg((c ->> 'amount')::bigint) from jsonb_array_elements(public.get_month_report((select cur from m)) -> 'spending') c),
          '[26000,15000,5000]'::jsonb, 'with their amounts');
select is((select jsonb_agg((c ->> 'share_percent')::int) from jsonb_array_elements(public.get_month_report((select cur from m)) -> 'spending') c),
          '[57,33,11]'::jsonb, 'and their share of the total');
select is((select (c ->> 'entry_count')::int from jsonb_array_elements(public.get_month_report((select cur from m)) -> 'spending') c where c ->> 'name' = 'Food'),
          4, 'Food is made of four entries');
select is((select jsonb_agg(c ->> 'name') from jsonb_array_elements(public.get_month_report((select cur from m)) -> 'income_sources') c),
          '["Salary"]'::jsonb, 'income by category');
select is((select sum((c ->> 'amount')::bigint)::bigint from jsonb_array_elements(public.get_month_report((select cur from m)) -> 'spending') c),
          (public.get_month_report((select cur from m)) ->> 'spent')::bigint, 'the lines add up to the total');

-- The report and the budget never disagree
select is((public.get_month_report((select cur from m)) ->> 'spent')::bigint,
          (public.get_budget_status((select cur from m)) ->> 'total_spent')::bigint, 'spending matches the budget screen');
select is((public.get_month_report((select cur from m)) ->> 'income')::bigint,
          (public.get_budget_status((select cur from m)) ->> 'received_income')::bigint, 'income matches the budget screen');

-- ======================================================================================================
-- Previous month, for comparison
-- ======================================================================================================
select public.post_transaction('10000000-0000-0000-0000-000000000011','a1000000-0000-0000-0000-000000000001',50000,'income','Last month pay',((select prev from m) + 9)::timestamp at time zone 'Africa/Kigali');
select public.post_transaction('10000000-0000-0000-0000-000000000012','a1000000-0000-0000-0000-000000000001',12000,'expense','Last month food',((select prev from m) + 10)::timestamp at time zone 'Africa/Kigali');
select is((public.get_month_report((select cur from m)) ->> 'previous_income')::bigint, 50000::bigint, 'the previous month is reported for comparison');
select is((public.get_month_report((select cur from m)) ->> 'previous_spent')::bigint, 12000::bigint, 'both figures');
select is((public.get_month_report((select cur from m)) ->> 'spent')::bigint, 46000::bigint, 'and this month is unchanged');
select is((public.get_month_report((select prev from m)) ->> 'spent')::bigint, 12000::bigint, 'last month on its own');

-- ======================================================================================================
-- Drill-down: the entries behind a line
-- ======================================================================================================
create temp table food as select (id) from public.categories where is_system and name = 'Food';
grant all on food to anon, authenticated;

select is((public.get_report_transactions((select cur from m),'spending',(select id from food)) ->> 'total')::bigint, 26000::bigint, 'the drill-down total equals the line');
select is((public.get_report_transactions((select cur from m),'spending',(select id from food)) ->> 'entry_count')::int, 4, 'four entries');
select is((select sum((i ->> 'amount')::bigint)::bigint from jsonb_array_elements(public.get_report_transactions((select cur from m),'spending',(select id from food)) -> 'items') i),
          26000::bigint, 'and the entries add up to it');
select is((select (i ->> 'amount')::bigint from jsonb_array_elements(public.get_report_transactions((select cur from m),'spending',(select id from food)) -> 'items') i where i ->> 'transaction_type' = 'reversal'),
          -20000::bigint, 'a reversal shows as money taken back');
select is((select (i ->> 'amount')::bigint from jsonb_array_elements(public.get_report_transactions((select cur from m),'spending',(select id from food)) -> 'items') i where i ->> 'transaction_type' = 'refund'),
          -4000::bigint, 'a refund too');
select is((select i ->> 'account_name' from jsonb_array_elements(public.get_report_transactions((select cur from m),'spending',(select id from food)) -> 'items') i limit 1),
          'Bank', 'each entry says which account');
select is((public.get_report_transactions((select cur from m),'spending',null) ->> 'total')::bigint, 5000::bigint, 'a null category is the uncategorised line');
select is((select i ->> 'description' from jsonb_array_elements(public.get_report_transactions((select cur from m),'spending',null) -> 'items') i), 'Something unlabelled', 'with its entry');
select is((public.get_report_transactions((select cur from m),'income',(select id from public.categories where is_system and name = 'Salary')) ->> 'total')::bigint, 200000::bigint, 'income drills down too');
select is((public.get_report_transactions((select cur from m),'income',(select id from food)) ->> 'total')::bigint, 0::bigint, 'a category with no income has none');
select is((public.get_report_transactions((select cur from m),'spending',(select id from public.categories where is_system and name = 'Transport')) ->> 'total')::bigint, 15000::bigint, 'Transport');

-- Every line in the report drills down to exactly its amount
select is((select count(*) from jsonb_array_elements(public.get_month_report((select cur from m)) -> 'spending') c
            where (public.get_report_transactions((select cur from m),'spending',(c ->> 'category_id')::uuid) ->> 'total')::bigint
                  <> (c ->> 'amount')::bigint), 0::bigint, 'no line differs from its drill-down');

-- Changing a category moves the money, and the drill-down follows
select public.set_transaction_category((select id from public.transactions where description = 'Something unlabelled'),(select id from public.categories where is_system and name = 'Transport'));
select is((public.get_report_transactions((select cur from m),'spending',null) ->> 'total')::bigint, 0::bigint, 'recategorising empties the uncategorised line');
select is((public.get_report_transactions((select cur from m),'spending',(select id from public.categories where is_system and name = 'Transport')) ->> 'total')::bigint, 20000::bigint, 'and fills the new one');
select is((public.get_month_report((select cur from m)) ->> 'spent')::bigint, 46000::bigint, 'the month total does not move');

-- Paging
select is(jsonb_array_length(public.get_report_transactions((select cur from m),'spending',(select id from food),2,0) -> 'items'), 2, 'a page has the requested size');
select is((public.get_report_transactions((select cur from m),'spending',(select id from food),2,0) ->> 'total')::bigint, 26000::bigint, 'but the total covers every entry');
select is(jsonb_array_length(public.get_report_transactions((select cur from m),'spending',(select id from food),2,2) -> 'items'), 2, 'the next page has the rest');
select is((select count(distinct i ->> 'id') from (
              select jsonb_array_elements(public.get_report_transactions((select cur from m),'spending',(select id from food),2,0) -> 'items') i
              union all
              select jsonb_array_elements(public.get_report_transactions((select cur from m),'spending',(select id from food),2,2) -> 'items')) p),
          4::bigint, 'pages do not repeat entries');
select is(jsonb_array_length(public.get_report_transactions((select cur from m),'spending',(select id from food),2,4) -> 'items'), 0, 'past the end is empty');

-- A reversal counts in the month of the entry it reverses, even when it is made later
select public.reverse_transaction('20000000-0000-0000-0000-000000000002',(select id from public.transactions where description = 'Last month food'),'wrong');
select is((public.get_month_report((select prev from m)) ->> 'spent')::bigint, 0::bigint, 'reversing last month''s expense now corrects last month');
select is((public.get_month_report((select cur from m)) ->> 'spent')::bigint, 46000::bigint, 'and leaves this month alone');
select is((public.get_report_transactions((select prev from m),'spending',null) ->> 'total')::bigint, 0::bigint, 'the drill-down nets to zero too');
select is((public.get_report_transactions((select prev from m),'spending',null) ->> 'entry_count')::int, 2, 'showing the entry and its reversal');

-- ======================================================================================================
-- Trend
-- ======================================================================================================
select is(jsonb_array_length(public.get_monthly_trend(3)), 3, 'three months asked, three returned');
select is((public.get_monthly_trend(3) -> 2 ->> 'month'), (select cur::text from m), 'the current month is last');
select is((public.get_monthly_trend(3) -> 0 ->> 'month'), (select prev2::text from m), 'oldest first');
select is((public.get_monthly_trend(3) -> 2 ->> 'spent')::bigint, 46000::bigint, 'this month spending');
select is((public.get_monthly_trend(3) -> 1 ->> 'income')::bigint, 50000::bigint, 'last month income');
select is((public.get_monthly_trend(3) -> 0 ->> 'income')::bigint, 0::bigint, 'a quiet month is zero, not missing');
select is(jsonb_array_length(public.get_monthly_trend()), 6, 'six months by default');
select is((public.get_monthly_trend(1) -> 0 ->> 'income')::bigint, 200000::bigint, 'one month is this month');

-- ======================================================================================================
-- Refusals
-- ======================================================================================================
select throws_like($$select public.get_month_report(null)$$, '%INVALID_MONTH%', 'a month is required');
select throws_like($$select public.get_report_transactions(null,'spending',null)$$, '%INVALID_MONTH%', 'a month is required for the drill-down');
select throws_like($$select public.get_report_transactions((select cur from m),'savings',null)$$, '%INVALID_KIND%', 'only spending or income');
select throws_like($$select public.get_report_transactions((select cur from m),null,null)$$, '%INVALID_KIND%', 'a kind is required');
select throws_like($$select public.get_report_transactions((select cur from m),'spending',null,0,0)$$, '%INVALID_LIMIT%', 'a page cannot be empty-sized');
select throws_like($$select public.get_report_transactions((select cur from m),'spending',null,201,0)$$, '%INVALID_LIMIT%', 'or huge');
select throws_like($$select public.get_report_transactions((select cur from m),'spending',null,10,-1)$$, '%INVALID_LIMIT%', 'or start before the beginning');
select throws_like($$select public.get_monthly_trend(0)$$, '%INVALID_RANGE%', 'at least one month');
select throws_like($$select public.get_monthly_trend(25)$$, '%INVALID_RANGE%', 'at most 24 months');
select throws_like($$select public.get_monthly_trend(null)$$, '%INVALID_RANGE%', 'a count is required');

-- ======================================================================================================
-- Privacy
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
select is((public.get_month_report((select cur from m)) ->> 'spent')::bigint, 0::bigint, 'another user sees none of it');
select is((public.get_report_transactions((select cur from m),'spending',(select id from food)) ->> 'total')::bigint, 0::bigint, 'nor in the drill-down');
select is(jsonb_array_length(public.get_report_transactions((select cur from m),'spending',null) -> 'items'), 0, 'which has no entries for them');
select is((public.get_monthly_trend(2) -> 1 ->> 'income')::bigint, 0::bigint, 'nor the trend');

reset role;
set local role anon;
select throws_ok($$select public.get_month_report(current_date)$$, '42501', null, 'signed-out callers cannot run reports');
select throws_ok($$select public.get_report_transactions(current_date,'spending',null)$$, '42501', null, 'nor the drill-down');
select throws_ok($$select public.get_monthly_trend(3)$$, '42501', null, 'nor the trend');
reset role;
set local role authenticated;
select throws_ok($$select * from public.report_rows('aaaaaaaa-0000-0000-0000-000000000001', now() - interval '1 year', now())$$, '42501', null, 'the internal helper is not callable');

-- ======================================================================================================
-- Reports keep working while account deletion is pending
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
select public.request_account_deletion();
select is((public.get_month_report((select cur from m)) ->> 'spent')::bigint, 46000::bigint, 'reports still read');
select is((public.get_report_transactions((select cur from m),'spending',(select id from food)) ->> 'total')::bigint, 26000::bigint, 'and so does the drill-down');
select public.cancel_account_deletion();

select * from finish();
rollback;
