-- pgTAP: zero-based budgets and category changes.
-- Dates are relative to "now", so the test does not depend on when it runs.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- The current and previous calendar month in the default time zone (Africa/Kigali).
create temp table m as
select (date_trunc('month', now() at time zone 'Africa/Kigali'))::date as cur,
       (date_trunc('month', now() at time zone 'Africa/Kigali') - interval '1 month')::date as prev;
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
  ('bbbbbbbb-0000-0000-0000-000000000002'),
  ('cccccccc-0000-0000-0000-000000000003');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;

insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Bank', 'bank', 0),
  ('a2000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-000000000001', 'Cash', 'cash', 0);

-- ======================================================================================================
-- An empty month
-- ======================================================================================================
select is((public.get_budget_status((select cur from m)) ->> 'exists')::boolean, false, 'no budget exists yet');
select is(public.get_budget_status((select cur from m)) ->> 'mode', 'received', 'the default mode is received income');
select is((public.get_budget_status((select cur from m)) ->> 'received_income')::bigint, 0::bigint, 'nothing received');
select is((public.get_budget_status((select cur from m)) ->> 'available')::bigint, 0::bigint, 'nothing available');
select is(public.get_budget_status((select cur from m)) -> 'categories', '[]'::jsonb, 'no categories allocated');
select is(public.get_budget_status((select cur from m)) -> 'planned_income', 'null'::jsonb, 'no planned income');
select is(public.get_budget_status((select cur from m)) ->> 'over_allocated', 'false', 'not over-allocated');
select is(public.get_budget_status((select cur from m) + 17) ->> 'month', (select cur::text from m), 'any date in the month selects that month');
select throws_like($$select public.get_budget_status(null)$$, '%INVALID_MONTH%', 'a month is required');

-- ======================================================================================================
-- Received income: only income and interest count, less their reversals
-- ======================================================================================================
select public.post_transaction('10000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',200000,'income','Salary',now());
select public.post_transaction('10000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',1000,'interest','Interest',now());
select is((public.get_budget_status((select cur from m)) ->> 'received_income')::bigint, 201000::bigint, 'income and interest are received income');

select public.reverse_transaction('20000000-0000-0000-0000-000000000001',(select id from public.transactions where idempotency_key = '10000000-0000-0000-0000-000000000002'),'wrong interest');
select is((public.get_budget_status((select cur from m)) ->> 'received_income')::bigint, 200000::bigint, 'a reversed income entry stops counting');

select public.create_account_transfer('30000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002',30000,'move',now());
select is((public.get_budget_status((select cur from m)) ->> 'received_income')::bigint, 200000::bigint, 'a transfer between own accounts is not income');
select is((public.get_budget_status((select cur from m)) ->> 'total_spent')::bigint, 0::bigint, 'and not spending');

select public.reconcile_account('40000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',(public.get_account_balance('a1000000-0000-0000-0000-000000000001') + 500),'csv_statement');
select is((public.get_budget_status((select cur from m)) ->> 'received_income')::bigint, 200000::bigint, 'a reconciliation adjustment is not income');

select public.post_transaction('10000000-0000-0000-0000-000000000003','a1000000-0000-0000-0000-000000000001',50000,'income','Last month pay',((select prev from m) + 9)::timestamp at time zone 'Africa/Kigali');
select is((public.get_budget_status((select cur from m)) ->> 'received_income')::bigint, 200000::bigint, 'income from last month is not this month');
select is((public.get_budget_status((select prev from m)) ->> 'received_income')::bigint, 50000::bigint, 'it belongs to last month');

-- ======================================================================================================
-- Allocating (default mode: only received income can be allocated)
-- ======================================================================================================
select lives_ok($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Food'),60000)$$, 'allocate to Food');
select lives_ok($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Transport'),40000)$$, 'allocate to Transport');
select lives_ok($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Housing'),100000)$$, 'allocate the rest to Housing');
select is((public.get_budget_status((select cur from m)) ->> 'allocated')::bigint, 200000::bigint, 'allocated is the sum');
select is((public.get_budget_status((select cur from m)) ->> 'unallocated')::bigint, 0::bigint, 'all received income is assigned');
select is((public.get_budget_status((select cur from m)) ->> 'exists')::boolean, true, 'the budget now exists');
select is(jsonb_array_length(public.get_budget_status((select cur from m)) -> 'categories'), 3, 'three categories');
select is((select jsonb_agg(c ->> 'name') from jsonb_array_elements(public.get_budget_status((select cur from m)) -> 'categories') c), '["Food","Housing","Transport"]'::jsonb, 'listed by name');

select throws_like($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Utilities'),1)$$, '%BUDGET_OVER_ALLOCATED%', 'one franc more than received is refused');
select throws_like($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Food'),60001)$$, '%BUDGET_OVER_ALLOCATED%', 'raising an allocation past the available amount is refused');
select is((select (c ->> 'allocated')::bigint from jsonb_array_elements(public.get_budget_status((select cur from m)) -> 'categories') c where c ->> 'name' = 'Food'), 60000::bigint, 'and the refused change left it unchanged');
select lives_ok($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Food'),50000)$$, 'lowering is always allowed');
select is((public.get_budget_status((select cur from m)) ->> 'unallocated')::bigint, 10000::bigint, 'which frees money');
select lives_ok($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Utilities'),10000)$$, 'the freed money can be allocated elsewhere');
select is((public.get_budget_status((select cur from m)) ->> 'unallocated')::bigint, 0::bigint, 'exactly all of it');
select lives_ok($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Utilities'),10000)$$, 'setting the same amount again is fine (idempotent)');
select is((select count(*) from public.budget_allocations), 4::bigint, 'one row per category');

-- Allocating is a plan: no balance moves
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 220500::bigint, 'allocations do not change any balance');

-- Validation
select throws_like($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Food'),-1)$$, '%INVALID_AMOUNT%', 'a negative amount is refused');
select throws_like($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Food'),null)$$, '%INVALID_AMOUNT%', 'a missing amount is refused');
select throws_like($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Food'),1000000000000000)$$, '%INVALID_AMOUNT%', 'an absurd amount is refused');
select throws_like($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Salary'),1)$$, '%CATEGORY_TYPE_MISMATCH%', 'an income category cannot be budgeted as spending');
select throws_like($$select public.set_budget_allocation((select cur from m),gen_random_uuid(),1)$$, '%CATEGORY_NOT_FOUND%', 'an unknown category is refused');
select throws_like($$select public.set_budget_allocation(null,(select id from public.categories where is_system and name = 'Food'),1)$$, '%INVALID_MONTH%', 'a month is required');

-- ======================================================================================================
-- Changing a transaction's category (append-only history)
-- ======================================================================================================
select public.post_transaction('50000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',4000,'expense','Bus fare',now());
select is((select spend from (select (public.get_budget_status((select cur from m)) ->> 'uncategorised_spent')::bigint as spend) q), 4000::bigint, 'an expense with no category is shown as uncategorised');
select is((select category_id from public.ledger_entries where description = 'Bus fare'), null::uuid, 'and has no category in the activity list');

select lives_ok($$select public.set_transaction_category((select id from public.transactions where description = 'Bus fare'),(select id from public.categories where is_system and name = 'Transport'))$$, 'categorise it');
select is((select category_id from public.ledger_entries where description = 'Bus fare'), (select id from public.categories where is_system and name = 'Transport'), 'the activity list shows the new category');
select is((public.get_budget_status((select cur from m)) ->> 'uncategorised_spent')::bigint, 0::bigint, 'it is no longer uncategorised');
select is((select (c ->> 'spent')::bigint from jsonb_array_elements(public.get_budget_status((select cur from m)) -> 'categories') c where c ->> 'name' = 'Transport'), 4000::bigint, 'it counts against the Transport budget');
select is((select count(*) from public.transaction_category_changes), 1::bigint, 'one history row');
select is((select count(*) from public.audit_logs where action = 'transaction.categorized'), 1::bigint, 'and one audit entry');
select is((select details ->> 'to_category_id' from public.audit_logs where action = 'transaction.categorized'), (select id::text from public.categories where is_system and name = 'Transport'), 'the audit entry records the change');

select lives_ok($$select public.set_transaction_category((select id from public.transactions where description = 'Bus fare'),(select id from public.categories where is_system and name = 'Transport'))$$, 'choosing the same category again is accepted');
select is((select count(*) from public.transaction_category_changes), 1::bigint, 'but adds no history');

select lives_ok($$select public.set_transaction_category((select id from public.transactions where description = 'Bus fare'),(select id from public.categories where is_system and name = 'Food'))$$, 'change it to another category');
select lives_ok($$select public.set_transaction_category((select id from public.transactions where description = 'Bus fare'),null)$$, 'or clear it');
select is((select category_id from public.ledger_entries where description = 'Bus fare'), null::uuid, 'clearing makes it uncategorised again');
select is((public.get_budget_status((select cur from m)) ->> 'uncategorised_spent')::bigint, 4000::bigint, 'and the budget agrees');
select is((select count(*) from public.transaction_category_changes), 3::bigint, 'every change is kept, none rewritten');
select lives_ok($$select public.set_transaction_category((select id from public.transactions where description = 'Bus fare'),(select id from public.categories where is_system and name = 'Transport'))$$, 'put it back');

-- What may be categorised
select throws_like($$select public.set_transaction_category((select id from public.transactions where description = 'Bus fare'),(select id from public.categories where is_system and name = 'Salary'))$$, '%CATEGORY_TYPE_MISMATCH%', 'an income category cannot go on an expense');
select throws_like($$select public.set_transaction_category((select id from public.transactions where description = 'Salary'),(select id from public.categories where is_system and name = 'Food'))$$, '%CATEGORY_TYPE_MISMATCH%', 'an expense category cannot go on income');
select lives_ok($$select public.set_transaction_category((select id from public.transactions where description = 'Salary'),(select id from public.categories where is_system and name = 'Salary'))$$, 'income takes an income category');
select throws_like($$select public.set_transaction_category((select id from public.transactions where description = 'Bus fare'),gen_random_uuid())$$, '%CATEGORY_NOT_FOUND%', 'an unknown category is refused');
select throws_like($$select public.set_transaction_category((select id from public.transactions where transaction_type = 'transfer_out' limit 1),(select id from public.categories where is_system and name = 'Food'))$$, '%CATEGORY_NOT_ALLOWED_FOR_TYPE%', 'transfers have no category');
select throws_like($$select public.set_transaction_category((select id from public.transactions where transaction_type = 'reconciliation_adjustment' limit 1),(select id from public.categories where is_system and name = 'Food'))$$, '%CATEGORY_NOT_ALLOWED_FOR_TYPE%', 'neither do adjustments');
select throws_like($$select public.set_transaction_category((select id from public.transactions where transaction_type = 'reversal' limit 1),(select id from public.categories where is_system and name = 'Food'))$$, '%CATEGORY_NOT_ALLOWED_FOR_TYPE%', 'a reversal follows the entry it reverses');
select throws_like($$select public.set_transaction_category(gen_random_uuid(),(select id from public.categories where is_system and name = 'Food'))$$, '%TRANSACTION_NOT_FOUND%', 'an unknown transaction is refused');
select lives_ok($$insert into public.categories (id, user_id, name, category_type) values ('c0000000-0000-0000-0000-00000000000a','aaaaaaaa-0000-0000-0000-000000000001','Pets','expense')$$, 'the user makes their own category');
select lives_ok($$select public.set_transaction_category((select id from public.transactions where description = 'Bus fare'),'c0000000-0000-0000-0000-00000000000a')$$, 'and can use it');
select lives_ok($$select public.set_transaction_category((select id from public.transactions where description = 'Bus fare'),(select id from public.categories where is_system and name = 'Transport'))$$, 'then back to Transport');

-- ======================================================================================================
-- Spending: expenses and fees count, refunds and reversals offset
-- ======================================================================================================
select public.post_transaction('60000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',5000,'expense','Lunch',now(),(select id from public.categories where is_system and name = 'Food'));
select public.post_transaction('60000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',3000,'expense','Dinner',now(),(select id from public.categories where is_system and name = 'Food'));
select public.post_transaction('60000000-0000-0000-0000-000000000003','a1000000-0000-0000-0000-000000000001',1000,'refund','Lunch refund',now(),(select id from public.categories where is_system and name = 'Food'));
select public.post_transaction('60000000-0000-0000-0000-000000000004','a1000000-0000-0000-0000-000000000001',700,'fee','Bank fee',now(),(select id from public.categories where is_system and name = 'Fees'));
select public.post_transaction('60000000-0000-0000-0000-000000000005','a1000000-0000-0000-0000-000000000001',2000,'expense','Mystery',now());

select is((select (c ->> 'spent')::bigint from jsonb_array_elements(public.get_budget_status((select cur from m)) -> 'categories') c where c ->> 'name' = 'Food'), 7000::bigint, 'Food: 5,000 + 3,000 - 1,000 refund');
select is((select (c ->> 'remaining')::bigint from jsonb_array_elements(public.get_budget_status((select cur from m)) -> 'categories') c where c ->> 'name' = 'Food'), 43000::bigint, 'remaining = allocated - spent');
select is((select (c ->> 'spent')::bigint from jsonb_array_elements(public.get_budget_status((select cur from m)) -> 'categories') c where c ->> 'name' = 'Housing'), 0::bigint, 'a category with no spending shows zero');
select is((public.get_budget_status((select cur from m)) ->> 'uncategorised_spent')::bigint, 2000::bigint, 'uncategorised spending is reported separately');
select is((public.get_budget_status((select cur from m)) -> 'unbudgeted' -> 0 ->> 'name'), 'Fees', 'spending in a category with no allocation is listed as unbudgeted');
select is((public.get_budget_status((select cur from m)) -> 'unbudgeted' -> 0 ->> 'spent')::bigint, 700::bigint, 'with its amount');
select is(jsonb_array_length(public.get_budget_status((select cur from m)) -> 'unbudgeted'), 1, 'and only that one');
select is((public.get_budget_status((select cur from m)) ->> 'total_spent')::bigint, 4000 + 5000 + 3000 - 1000 + 700 + 2000::bigint, 'total spending includes everything');

select public.reverse_transaction('70000000-0000-0000-0000-000000000001',(select id from public.transactions where description = 'Dinner'),'cancelled');
select is((select (c ->> 'spent')::bigint from jsonb_array_elements(public.get_budget_status((select cur from m)) -> 'categories') c where c ->> 'name' = 'Food'), 4000::bigint, 'reversing an expense gives it back to its category');

select lives_ok($$select public.set_transaction_category((select id from public.transactions where description = 'Mystery'),(select id from public.categories where is_system and name = 'Utilities'))$$, 'categorise the mystery spending');
select is((public.get_budget_status((select cur from m)) ->> 'uncategorised_spent')::bigint, 0::bigint, 'uncategorised drops to zero');
select is((select (c ->> 'spent')::bigint from jsonb_array_elements(public.get_budget_status((select cur from m)) -> 'categories') c where c ->> 'name' = 'Utilities'), 2000::bigint, 'and it counts against Utilities');

select lives_ok($$select public.set_transaction_category((select id from public.transactions where description = 'Dinner'),(select id from public.categories where is_system and name = 'Transport'))$$, 'moving a reversed expense to another category');
select is((select (c ->> 'spent')::bigint from jsonb_array_elements(public.get_budget_status((select cur from m)) -> 'categories') c where c ->> 'name' = 'Transport'), 4000::bigint, 'moves its reversal with it, so the net effect there stays zero');
select is((select (c ->> 'spent')::bigint from jsonb_array_elements(public.get_budget_status((select cur from m)) -> 'categories') c where c ->> 'name' = 'Food'), 4000::bigint, 'and Food is unchanged (the pair cancelled)');
select is((select category_id from public.ledger_entries where transaction_type = 'reversal' and reversal_of_id = (select id from public.transactions where description = 'Dinner')), (select id from public.categories where is_system and name = 'Transport'), 'the reversal shows the original''s current category');

-- ======================================================================================================
-- Over-allocation after the fact, and lowering when over-allocated
-- ======================================================================================================
select public.reverse_transaction('80000000-0000-0000-0000-000000000001',(select id from public.transactions where description = 'Salary'),'salary reversed');
select is((public.get_budget_status((select cur from m)) ->> 'received_income')::bigint, 0::bigint, 'reversing the salary removes the income');
select is((public.get_budget_status((select cur from m)) ->> 'over_allocated')::boolean, true, 'the budget is now over-allocated');
select is((public.get_budget_status((select cur from m)) ->> 'unallocated')::bigint, -200000::bigint, 'by the whole amount');
select throws_like($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Food'),50001)$$, '%BUDGET_OVER_ALLOCATED%', 'raising anything is refused');
select lives_ok($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Housing'),90000)$$, 'lowering is still allowed');
select lives_ok($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Utilities'),0)$$, 'removing is allowed');
select is((select count(*) from public.budget_allocations), 3::bigint, 'the allocation row was removed');
select is((public.get_budget_status((select cur from m)) ->> 'allocated')::bigint, 50000 + 40000 + 90000::bigint, 'and the totals follow');

-- ======================================================================================================
-- Planning mode: a labelled forecast, never counted as money received
-- ======================================================================================================
select lives_ok($$select public.set_budget_mode((select cur from m),'planning',500000)$$, 'switch to planning mode with a planned income');
select is(public.get_budget_status((select cur from m)) ->> 'mode', 'planning', 'the mode is planning');
select is((public.get_budget_status((select cur from m)) ->> 'planned_income')::bigint, 500000::bigint, 'with the planned income');
select is((public.get_budget_status((select cur from m)) ->> 'available')::bigint, 500000::bigint, 'which is what is available to allocate');
select is((public.get_budget_status((select cur from m)) ->> 'received_income')::bigint, 0::bigint, 'but received income is still what was really received');
select is((public.get_budget_status((select cur from m)) ->> 'over_allocated')::boolean, false, 'no longer over-allocated');
select lives_ok($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Food'),300000)$$, 'allocating up to the plan is allowed');
select throws_like($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Transport'),250001)$$, '%BUDGET_OVER_ALLOCATED%', 'allocating beyond the plan is refused');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 9800::bigint, 'planning never creates money (the balance is still just what happened)');
select throws_like($$select public.set_budget_mode((select cur from m),'planning',null)$$, '%PLANNED_INCOME_REQUIRED%', 'planning needs a planned income');
select throws_like($$select public.set_budget_mode((select cur from m),'planning',-1)$$, '%PLANNED_INCOME_REQUIRED%', 'which cannot be negative');
select throws_like($$select public.set_budget_mode((select cur from m),'dreaming',1)$$, '%INVALID_BUDGET_MODE%', 'unknown modes are refused');
select lives_ok($$select public.set_budget_mode((select cur from m),'planning',250000)$$, 'the plan can be changed');
select is((public.get_budget_status((select cur from m)) ->> 'over_allocated')::boolean, true, 'lowering the plan below what is allocated shows as over-allocated');
select lives_ok($$select public.set_budget_mode((select cur from m),'received')$$, 'back to received income');
select is(public.get_budget_status((select cur from m)) -> 'planned_income', 'null'::jsonb, 'the planned income is forgotten');
select is((public.get_budget_status((select cur from m)) ->> 'available')::bigint, 0::bigint, 'available is back to what was received');

-- ======================================================================================================
-- Isolation and access
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
select is((select count(*) from public.budgets), 0::bigint, 'B cannot see A budgets');
select is((select count(*) from public.budget_allocations), 0::bigint, 'or allocations');
select is((select count(*) from public.transaction_category_changes), 0::bigint, 'or category changes');
select is((public.get_budget_status((select cur from m)) ->> 'exists')::boolean, false, 'B has an empty budget of their own');
select is((public.get_budget_status((select cur from m)) ->> 'total_spent')::bigint, 0::bigint, 'with none of A spending');
select throws_like($$select public.set_transaction_category((select id from public.transactions limit 1),(select id from public.categories where is_system and name = 'Food'))$$, '%TRANSACTION_NOT_FOUND%', 'B cannot categorise anything (they have no transactions)');
select throws_like($$select public.set_budget_allocation((select cur from m),'c0000000-0000-0000-0000-00000000000a',1)$$, '%CATEGORY_NOT_FOUND%', 'B cannot use A''s custom category');
select lives_ok($$select public.set_budget_mode((select cur from m),'planning',1000)$$, 'B plans independently');
select lives_ok($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Food'),1000)$$, 'and allocates independently');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
select is(public.get_budget_status((select cur from m)) ->> 'mode', 'received', 'A budget is untouched by B');

select throws_like($$insert into public.budgets (user_id, month) values ('aaaaaaaa-0000-0000-0000-000000000001', (select cur from m))$$, '%permission denied%', 'clients cannot write budgets directly');
select throws_like($$update public.budget_allocations set amount = 999999999$$, '%permission denied%', 'or allocations');
select throws_like($$delete from public.budgets$$, '%permission denied%', 'or delete them');
select throws_like($$insert into public.transaction_category_changes (user_id, transaction_id, category_id) values ('aaaaaaaa-0000-0000-0000-000000000001', (select id from public.transactions limit 1), null)$$, '%permission denied%', 'or category changes');
select throws_like($$select public.effective_category_id(gen_random_uuid(), gen_random_uuid())$$, '%permission denied for function%', 'internal helpers are not callable by clients');
select throws_like($$select * from public.budget_month_rows(gen_random_uuid(), now(), now())$$, '%permission denied for function%', 'nor the month rows');

reset role;
set local role anon;
select throws_like($$select public.get_budget_status(current_date)$$, '%permission denied for function%', 'anon cannot read a budget');
select throws_like($$select public.set_budget_mode(current_date,'received')$$, '%permission denied for function%', 'anon cannot set a mode');
select throws_like($$select public.set_budget_allocation(current_date,gen_random_uuid(),1)$$, '%permission denied for function%', 'anon cannot allocate');
select throws_like($$select public.set_transaction_category(gen_random_uuid(),null)$$, '%permission denied for function%', 'anon cannot categorise');
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub', '', true);
select set_config('request.jwt.claims', '', true);
select throws_like($$select public.get_budget_status(current_date)$$, '%AUTHENTICATION_REQUIRED%', 'a missing identity is rejected');

-- Append-only history, even for the owner role
reset role;
select throws_like($$update public.transaction_category_changes set category_id = null$$, '%LEDGER_IMMUTABLE%', 'category history cannot be rewritten');
select throws_like($$delete from public.transaction_category_changes$$, '%LEDGER_IMMUTABLE%', 'or deleted');

-- ======================================================================================================
-- Months and time zones (user C, so the numbers above are not disturbed)
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', true);
select set_config('request.jwt.claims', '{"sub":"cccccccc-0000-0000-0000-000000000003"}', true);
set local role authenticated;
insert into public.financial_accounts (id, user_id, name, account_type) values ('c1000000-0000-0000-0000-000000000001','cccccccc-0000-0000-0000-000000000003','C bank','bank');

-- Right at the start of this month in Kigali: 30 minutes before is last month, 30 minutes after is this month.
select public.post_transaction('c0000000-0000-0000-0000-000000000001','c1000000-0000-0000-0000-000000000001',111,'expense','Just before',((select cur from m)::timestamp at time zone 'Africa/Kigali') - interval '30 minutes');
select public.post_transaction('c0000000-0000-0000-0000-000000000002','c1000000-0000-0000-0000-000000000001',222,'expense','Just after',((select cur from m)::timestamp at time zone 'Africa/Kigali') + interval '30 minutes');
select is((public.get_budget_status((select prev from m)) ->> 'total_spent')::bigint, 111::bigint, 'an entry 30 minutes before midnight Kigali time belongs to last month');
select is((public.get_budget_status((select cur from m)) ->> 'total_spent')::bigint, 222::bigint, 'one 30 minutes after belongs to this month');

-- Reversals count in the month of the entry they reverse
select public.reverse_transaction('c0000000-0000-0000-0000-000000000003',(select id from public.transactions where description = 'Just before'),'undo');
select is((public.get_budget_status((select prev from m)) ->> 'total_spent')::bigint, 0::bigint, 'reversing last month''s expense now corrects last month');
select is((public.get_budget_status((select cur from m)) ->> 'total_spent')::bigint, 222::bigint, 'and does not touch this month');

-- A different time zone moves the boundary
reset role;
update public.profiles set timezone = 'Pacific/Kiritimati' where id = 'cccccccc-0000-0000-0000-000000000003';
set local role authenticated;
select is(public.get_budget_status((select cur from m)) ->> 'month', (select cur::text from m), 'the month label is unchanged');
reset role;
update public.profiles set timezone = 'Africa/Kigali' where id = 'cccccccc-0000-0000-0000-000000000003';
set local role authenticated;

select is((select count(*) from public.budgets where user_id = 'cccccccc-0000-0000-0000-000000000003'), 0::bigint, 'reading a budget never creates one');
select lives_ok($$select public.set_budget_mode((select prev from m) + 20,'planning',1)$$, 'a budget for last month can be made');
select lives_ok($$select public.set_budget_mode((select cur from m) + 20,'planning',2)$$, 'and one for this month');
select is((select count(*) from public.budgets where user_id = 'cccccccc-0000-0000-0000-000000000003'), 2::bigint, 'they are separate budgets');
select is((select count(distinct month) from public.budgets where user_id = 'cccccccc-0000-0000-0000-000000000003'), 2::bigint, 'one per month');
select is((select bool_and(month = date_trunc('month', month)::date) from public.budgets), true, 'always stored as the first of the month');

-- ======================================================================================================
-- Read-only while account deletion is pending
-- ======================================================================================================
select public.request_account_deletion();
select is((public.get_budget_status((select cur from m)) ->> 'total_spent')::bigint, 222::bigint, 'reading still works');
select throws_like($$select public.set_budget_mode((select cur from m),'received')$$, '%ACCOUNT_DELETION_PENDING%', 'changing the mode is blocked');
select throws_like($$select public.set_budget_allocation((select cur from m),(select id from public.categories where is_system and name = 'Food'),1)$$, '%ACCOUNT_DELETION_PENDING%', 'allocating is blocked');
select throws_like($$select public.set_transaction_category((select id from public.transactions where description = 'Just after'),(select id from public.categories where is_system and name = 'Food'))$$, '%ACCOUNT_DELETION_PENDING%', 'categorising is blocked');
select public.cancel_account_deletion();
select lives_ok($$select public.set_transaction_category((select id from public.transactions where description = 'Just after'),(select id from public.categories where is_system and name = 'Food'))$$, 'and works again after cancelling');

-- Deleting the user removes their plan data too (the cascade is not blocked by the read-only rule)
select public.request_account_deletion();
reset role;
update public.profiles set deletion_requested_at = now() - interval '31 days', deletion_scheduled_for = now() - interval '1 day' where id = 'cccccccc-0000-0000-0000-000000000003';
select is(public.purge_deleted_accounts(), 1::integer, 'the purge removes the user');
select is((select count(*) from public.budgets where user_id = 'cccccccc-0000-0000-0000-000000000003'), 0::bigint, 'and their budgets');
select is((select count(*) from public.transaction_category_changes where user_id = 'cccccccc-0000-0000-0000-000000000003'), 0::bigint, 'and their category history');
select is((select count(*) from public.budgets where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 1::bigint, 'while other users are untouched');

select * from finish();
rollback;
