-- pgTAP: the AI Manager's weekly review. Deterministic, read-only, every claim backed by records.
-- All dates are relative to "now" in the default time zone (Africa/Kigali), so the test does not depend on when it runs.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

create temp table d as
select (now() at time zone 'Africa/Kigali')::date as today,
       (date_trunc('week', now() at time zone 'Africa/Kigali') - interval '7 days')::date as lw,
       (date_trunc('week', now() at time zone 'Africa/Kigali') - interval '14 days')::date as pw,
       (date_trunc('week', now() at time zone 'Africa/Kigali'))::date as cw;
grant all on d to anon, authenticated;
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

-- ======================================================================================================
-- A person with nothing recorded
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
set local role authenticated;

select is(jsonb_array_length(public.get_weekly_review() -> 'findings'), 1, 'an empty account gets one finding');
select is(public.get_weekly_review() -> 'findings' -> 0 ->> 'kind', 'no_data', 'saying nothing has been recorded');
select is(public.get_weekly_review() -> 'findings' -> 0 ->> 'label', 'uncertain', 'labelled as a limit of the data');
select is(public.get_weekly_review() -> 'data_through', 'null'::jsonb, 'with no latest entry date');

-- ======================================================================================================
-- A person whose latest entry is old
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-000000000003', true);
select set_config('request.jwt.claims', '{"sub":"cccccccc-0000-0000-0000-000000000003"}', true);
insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a3000000-0000-0000-0000-000000000003', 'cccccccc-0000-0000-0000-000000000003', 'Old', 'bank', 0);
select public.post_transaction('13000000-0000-0000-0000-000000000001','a3000000-0000-0000-0000-000000000003',1000,'expense','Ancient',now() - interval '40 days');
select is((select count(*) from jsonb_array_elements(public.get_weekly_review() -> 'findings') f where f ->> 'kind' = 'stale_data'), 1::bigint, 'an old latest entry is called out');
select matches(public.get_weekly_review() -> 'findings' -> 0 ->> 'text', 'the last two weeks may be missing', 'in plain words');
select is(public.get_weekly_review() -> 'findings' -> 0 ->> 'label', 'uncertain', 'as uncertainty');
select is((select count(*) from jsonb_array_elements(public.get_weekly_review() -> 'findings') f where f ->> 'kind' = 'thin_week'), 1::bigint, 'and a quiet week is called out too');
select is((select count(*) from jsonb_array_elements(public.get_weekly_review() -> 'findings') f where f ->> 'kind' in ('spending', 'income')), 0::bigint, 'with no spending claimed');

-- ======================================================================================================
-- A busy person
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);

insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Bank', 'bank', 1000000);

create temp table cat as
select (select id from public.categories where is_system and name = 'Food') as food,
       (select id from public.categories where is_system and name = 'Transport') as transport,
       (select id from public.categories where is_system and name = 'Salary') as salary;
grant all on cat to anon, authenticated;

create or replace function pg_temp.entry(p_n integer, p_desc text, p_amount bigint, p_type text, p_day date, p_hour integer, p_cat uuid default null)
returns void language plpgsql as $$
declare v_id uuid;
begin
  perform public.post_transaction(('10000000-0000-0000-0000-' || lpad(p_n::text, 12, '0'))::uuid,
          'a1000000-0000-0000-0000-000000000001', p_amount, p_type, p_desc,
          (p_day::timestamp + (p_hour || ' hours')::interval) at time zone 'Africa/Kigali');
  if p_cat is not null then
    select id into v_id from public.transactions where idempotency_key = ('10000000-0000-0000-0000-' || lpad(p_n::text, 12, '0'));
    perform public.set_transaction_category(v_id, p_cat);
  end if;
end $$;
grant execute on function pg_temp.entry(integer, text, bigint, text, date, integer, uuid) to authenticated;

-- Latest finished week
select pg_temp.entry(1, 'Pay', 200000, 'income', (select lw from d), 9, (select salary from cat));
select pg_temp.entry(2, 'Market', 30000, 'expense', (select lw + 1 from d), 10, (select food from cat));
select pg_temp.entry(3, 'Market', 30000, 'expense', (select lw + 2 from d), 10, (select food from cat));
select pg_temp.entry(4, 'Bus pass', 15000, 'expense', (select lw + 3 from d), 10, (select transport from cat));
select pg_temp.entry(5, 'Mystery', 5000, 'expense', (select lw + 4 from d), 10);
select pg_temp.entry(6, 'Returned item', 4000, 'refund', (select lw + 5 from d), 10, (select food from cat));
select pg_temp.entry(7, 'Sunday lunch', 9000, 'expense', (select lw + 6 from d), 12, (select food from cat));
-- The week before
select pg_temp.entry(8, 'Old shop', 50000, 'expense', (select pw + 1 from d), 10, (select food from cat));

-- A plan for the month the week ends in, with Food far below what was spent
select public.set_budget_mode(date_trunc('month', (select lw + 6 from d))::date, 'planning', 1000000);
select public.set_budget_allocation(date_trunc('month', (select lw + 6 from d))::date, (select food from cat), 1000);

-- Schedules and a debt
select public.create_recurring_item('bill', 'Rent', 80000, 'monthly', (select today + 3 from d));
select public.create_recurring_item('income', 'Side job', 20000, 'weekly', (select today + 2 from d));
select public.create_recurring_item('bill', 'Water', 5000, 'monthly', (select today + 1 from d));
-- Make Water's first occurrence overdue (history), as time passing would.
reset role;
update public.recurring_occurrences set due_date = (select today - 3 from d)
 where id = (select o.id from public.recurring_occurrences o join public.recurring_items i on i.id = o.item_id where i.name = 'Water' order by o.due_date limit 1);
set local role authenticated;
-- A bill that was overdue but has been paid in full, which must not be reported
select public.create_recurring_item('bill', 'Phone', 4000, 'monthly', (select today + 1 from d), 'a1000000-0000-0000-0000-000000000001');
reset role;
update public.recurring_occurrences set due_date = (select today - 4 from d)
 where id = (select o.id from public.recurring_occurrences o join public.recurring_items i on i.id = o.item_id where i.name = 'Phone' order by o.due_date limit 1);
set local role authenticated;
select public.record_recurring_payment('50000000-0000-0000-0000-000000000001',
  (select o.id from public.recurring_occurrences o join public.recurring_items i on i.id = o.item_id where i.name = 'Phone' and o.due_date = (select today - 4 from d)),
  'a1000000-0000-0000-0000-000000000001', 4000, now(), 'Phone bill');
-- The same expense twice, but five days apart: not a possible duplicate
select pg_temp.entry(51, 'Gym', 7000, 'expense', (select pw - 14 from d), 10, (select food from cat));
select pg_temp.entry(52, 'Gym', 7000, 'expense', (select pw - 9 from d), 10, (select food from cat));
select public.create_debt('Bank loan', null, 300000, 30000, extract(day from (select today + 2 from d))::int);

create temp table before as
select (select count(*) from public.transactions) as tx_count,
       (select count(*) from public.audit_logs) as audit_count,
       (select count(*) from public.notifications) as notif_count,
       (select count(*) from public.ai_suggestions) as sug_count,
       public.get_account_balance('a1000000-0000-0000-0000-000000000001') as balance;
grant all on before to anon, authenticated;

create or replace function pg_temp.finding(p_kind text) returns jsonb language sql stable as $$
  select f from jsonb_array_elements(public.get_weekly_review() -> 'findings') f where f ->> 'kind' = p_kind
$$;
grant execute on function pg_temp.finding(text) to authenticated;

-- ======================================================================================================
-- Which week
-- ======================================================================================================
select is(public.get_weekly_review() ->> 'week_start', (select lw::text from d), 'by default, the latest finished week');
select is(public.get_weekly_review() ->> 'week_end', (select (lw + 6)::text from d), 'ending on Sunday');
select is((public.get_weekly_review() ->> 'is_latest')::boolean, true, 'and it says it is the latest');
select is(public.get_weekly_review() -> 'next_week_start', 'null'::jsonb, 'with no later week to go to');
select is(public.get_weekly_review() ->> 'previous_week_start', (select pw::text from d), 'but an earlier one');
select is(public.get_weekly_review((select lw + 3 from d)) ->> 'week_start', (select lw::text from d), 'any day in the week selects it');
select is(public.get_weekly_review((select pw from d)) ->> 'next_week_start', (select lw::text from d), 'an earlier week points forward');
select is((public.get_weekly_review((select pw from d)) ->> 'is_latest')::boolean, false, 'and is not the latest');
select throws_like($$select public.get_weekly_review((select cw from d))$$, '%INVALID_WEEK%', 'the unfinished week is refused');
select throws_like($$select public.get_weekly_review((select cw + 30 from d))$$, '%INVALID_WEEK%', 'so is the future');
select throws_like($$select public.get_weekly_review(date '1999-01-04')$$, '%INVALID_WEEK%', 'and the distant past');
select is(public.get_weekly_review() ->> 'title', to_char((select lw from d), 'FMDD Mon') || ' to ' || to_char((select lw + 6 from d), 'FMDD Mon YYYY'), 'the week has a plain title');

-- ======================================================================================================
-- What it says: actual
-- ======================================================================================================
select is(pg_temp.finding('spending') ->> 'text', 'You spent RWF 85,000 this week. That is RWF 35,000 more than the week before (RWF 50,000).', 'spending against the week before');
select is((pg_temp.finding('spending') ->> 'amount')::bigint, 85000::bigint, 'with its figure');
select is(pg_temp.finding('spending') ->> 'label', 'actual', 'labelled actual');
select is((pg_temp.finding('spending') -> 'evidence' ->> 'count')::int, 6, 'resting on the six entries behind it (five expenses and the refund)');
select is(pg_temp.finding('income') ->> 'text', 'You received RWF 200,000 this week. Nothing was received the week before.', 'income');
select is(pg_temp.finding('top_categories') ->> 'text', 'Most of your spending went to Food (RWF 65,000), Transport (RWF 15,000), Uncategorised (RWF 5,000).', 'where it went, largest first');
select matches(pg_temp.finding('biggest_expense') ->> 'text', '^Your biggest single expense was RWF 30,000 \(Market\) on ', 'the biggest single expense');
select is(pg_temp.finding('uncategorised') ->> 'text', '1 entry (RWF 5,000) this week has no category. The AI Manager can suggest categories.', 'entries with no category');
select matches(pg_temp.finding('over_budget') ->> 'text', '^In [A-Za-z]+, Food is RWF [0-9,]+ over its plan\.$', 'a category over its plan');
select is(pg_temp.finding('over_budget') -> 'evidence' ->> 'kind', 'categories', 'pointing at categories');

-- ======================================================================================================
-- Something to check, and what is coming
-- ======================================================================================================
select is(pg_temp.finding('possible_duplicates') ->> 'label', 'check', 'the same expense twice is a thing to check');
select is(pg_temp.finding('possible_duplicates') ->> 'text', '1 expense might have been entered twice: "Market" RWF 30,000. The same amount and description appear twice within two days. Check whether both are real.', 'in careful words');
select is((pg_temp.finding('possible_duplicates') -> 'evidence' ->> 'count')::int, 2, 'pointing at both entries');
select is(pg_temp.finding('upcoming_bills') ->> 'label', 'forecast', 'upcoming bills are a forecast');
select matches(pg_temp.finding('upcoming_bills') ->> 'text', '^Bills due in the next 7 days: Rent RWF 80,000 \(', 'naming the bill');
select is((pg_temp.finding('upcoming_bills') ->> 'amount')::bigint, 80000::bigint, 'with what is still to pay');
select is(pg_temp.finding('upcoming_income') ->> 'label', 'forecast', 'expected income is a forecast');
select matches(pg_temp.finding('upcoming_income') ->> 'text', 'This is a forecast, not money you have received\.$', 'and says it is not received');
select is(pg_temp.finding('overdue_bills') ->> 'label', 'actual', 'an overdue bill is a fact');
select matches(pg_temp.finding('overdue_bills') ->> 'text', '^1 bill is overdue: Water RWF 5,000 \(due ', 'naming it');
select is(pg_temp.finding('upcoming_debts') ->> 'label', 'forecast', 'a debt payment due is a forecast');
select matches(pg_temp.finding('upcoming_debts') ->> 'text', '^Debt payments due in the next 7 days: Bank loan, minimum RWF 30,000 \(', 'naming the debt');
select is(pg_temp.finding('thin_week'), null::jsonb, 'a full week has no quiet-week warning');
select is(pg_temp.finding('stale_data'), null::jsonb, 'and recent data has no staleness warning');

-- ======================================================================================================
-- Nothing is claimed without a record behind it
-- ======================================================================================================
select is((select count(*) from jsonb_array_elements(public.get_weekly_review() -> 'findings') f
            where f ->> 'label' not in ('actual', 'forecast', 'check', 'uncertain')), 0::bigint, 'every finding has a known label');
select is((select count(*) from jsonb_array_elements(public.get_weekly_review() -> 'findings') f
            where f ->> 'label' <> 'uncertain'
              and ((f -> 'evidence' ->> 'count')::int = 0 or jsonb_array_length(f -> 'evidence' -> 'ids') = 0)), 0::bigint, 'every claim has evidence');
select is((select count(*) from jsonb_array_elements(public.get_weekly_review() -> 'findings') f
            where jsonb_array_length(f -> 'evidence' -> 'ids') > 20), 0::bigint, 'with at most 20 ids shown');
select is((select count(*) from jsonb_array_elements(public.get_weekly_review() -> 'findings') f
            where f -> 'evidence' ->> 'kind' = 'entries'
              and exists (select 1 from jsonb_array_elements_text(f -> 'evidence' -> 'ids') i
                           where not exists (select 1 from public.transactions t where t.id = i::uuid and t.user_id = 'aaaaaaaa-0000-0000-0000-000000000001'))), 0::bigint, 'every entry id points at one of the person''s own entries');
select is((select count(*) from jsonb_array_elements(public.get_weekly_review() -> 'findings') f
            where f -> 'evidence' ->> 'kind' = 'occurrences'
              and exists (select 1 from jsonb_array_elements_text(f -> 'evidence' -> 'ids') i
                           where not exists (select 1 from public.recurring_occurrences o where o.id = i::uuid and o.user_id = 'aaaaaaaa-0000-0000-0000-000000000001'))), 0::bigint, 'and every schedule id too');
select is((pg_temp.finding('spending') ->> 'amount')::bigint,
          (select sum(case when t.transaction_type in ('expense', 'fee') then t.amount when t.transaction_type = 'refund' then -t.amount else 0 end)::bigint
             from jsonb_array_elements_text(pg_temp.finding('spending') -> 'evidence' -> 'ids') i
             join public.transactions t on t.id = i::uuid), 'the spending figure is the sum of the entries it lists');

-- ======================================================================================================
-- Read-only and repeatable
-- ======================================================================================================
select is(public.get_weekly_review(), public.get_weekly_review(), 'asking twice gives the same review');
select is((select count(*) from public.transactions), (select tx_count from before), 'no entries were added');
select is((select count(*) from public.audit_logs), (select audit_count from before), 'nothing was audited, nothing changed');
select is((select count(*) from public.notifications), (select notif_count from before), 'no reminders were made');
select is((select count(*) from public.ai_suggestions), (select sug_count from before), 'no suggestions were made');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), (select balance from before), 'no balance moved');

-- ======================================================================================================
-- The week before: a quiet week says so
-- ======================================================================================================
select is(public.get_weekly_review((select pw from d)) -> 'findings' -> 0 ->> 'kind', 'thin_week', 'a week with one entry is called thin');
select is(public.get_weekly_review((select pw from d)) -> 'findings' -> 0 ->> 'text', 'Only 1 entry was recorded this week, so this review may not show everything you spent or received.', 'in plain words');
select is(public.get_weekly_review((select pw from d)) -> 'findings' -> 0 ->> 'label', 'uncertain', 'labelled as uncertain');
select is((select f ->> 'text' from jsonb_array_elements(public.get_weekly_review((select pw from d)) -> 'findings') f where f ->> 'kind' = 'spending'),
          'You spent RWF 50,000 this week. Nothing was spent the week before.', 'its spending still reads correctly');
select is((select count(*) from jsonb_array_elements(public.get_weekly_review((select pw from d)) -> 'findings') f where f ->> 'kind' = 'possible_duplicates'), 0::bigint, 'and the duplicate from the later week is not in it');

select is((select count(*) from jsonb_array_elements(public.get_weekly_review((select pw - 14 from d)) -> 'findings') f where f ->> 'kind' = 'possible_duplicates'), 0::bigint, 'the same expense five days apart is not a possible duplicate');
select is((select count(*) from jsonb_array_elements(public.get_weekly_review((select pw - 14 from d)) -> 'findings') f where f ->> 'kind' = 'spending'), 1::bigint, 'though that week is reviewed');
select is((pg_temp.finding('overdue_bills') -> 'evidence' ->> 'count')::int, 1, 'a bill paid in full is not reported overdue');

-- ======================================================================================================
-- Reversals and duplicates
-- ======================================================================================================
select public.reverse_transaction('20000000-0000-0000-0000-000000000001',(select id from public.transactions where idempotency_key = '10000000-0000-0000-0000-000000000003'),'entered twice');
select is(pg_temp.finding('possible_duplicates'), null::jsonb, 'a reversed entry is no longer a possible duplicate');
select is((pg_temp.finding('spending') ->> 'amount')::bigint, 55000::bigint, 'and its money no longer counts');
select is(pg_temp.finding('spending') ->> 'text', 'You spent RWF 55,000 this week. That is RWF 5,000 more than the week before (RWF 50,000).', 'with the comparison redone');

-- ======================================================================================================
-- Privacy and access
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
select is(jsonb_array_length(public.get_weekly_review() -> 'findings'), 1, 'another person sees only their own (empty) review');
select is(public.get_weekly_review() -> 'findings' -> 0 ->> 'kind', 'no_data', 'with none of the other person''s figures');

reset role;
set local role anon;
select throws_ok($$select public.get_weekly_review()$$, '42501', null, 'signed-out callers cannot get a review');
reset role;
set local role authenticated;
select throws_ok($$select public.weekly_finding('x','actual','x',1,'entries','[]'::jsonb,1)$$, '42501', null, 'the finding builder is internal');

-- ======================================================================================================
-- Works while account deletion is pending
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
select public.request_account_deletion();
select is((public.get_weekly_review() -> 'findings' -> 0 ->> 'kind') is not null, true, 'the review still reads');
select is((pg_temp.finding('spending') ->> 'amount')::bigint, 55000::bigint, 'with the same figures');
select public.cancel_account_deletion();

select * from finish();
rollback;
