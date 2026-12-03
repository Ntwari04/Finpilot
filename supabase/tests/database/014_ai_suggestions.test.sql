-- pgTAP: AI Manager step 1: category suggestions and the approval centre.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users (id) values
  ('aaaaaaaa-0000-0000-0000-000000000001'),
  ('bbbbbbbb-0000-0000-0000-000000000002');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;

insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Bank', 'bank', 1000000),
  ('a2000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-000000000001', 'Cash', 'cash', 0);

create temp table cat as
select (select id from public.categories where is_system and name = 'Food') as food,
       (select id from public.categories where is_system and name = 'Transport') as transport,
       (select id from public.categories where is_system and name = 'Salary') as salary;
grant all on cat to anon, authenticated;
do $$
begin
  if pg_my_temp_schema() <> 0 then
    execute 'grant all on all tables in schema pg_temp to anon, authenticated';
    execute 'grant all on all sequences in schema pg_temp to anon, authenticated';
  end if;
end $$;

-- A tiny helper: post an entry and optionally categorise it.
create or replace function pg_temp.entry(p_n integer, p_desc text, p_amount bigint, p_type text, p_cat uuid default null)
returns void language plpgsql as $$
declare v_id uuid;
begin
  perform public.post_transaction(('10000000-0000-0000-0000-' || lpad(p_n::text, 12, '0'))::uuid,
          'a1000000-0000-0000-0000-000000000001', p_amount, p_type, p_desc, now() - (p_n || ' minutes')::interval);
  if p_cat is not null then
    select id into v_id from public.transactions where idempotency_key = ('10000000-0000-0000-0000-' || lpad(p_n::text, 12, '0'));
    perform public.set_transaction_category(v_id, p_cat);
  end if;
end $$;
grant execute on function pg_temp.entry(integer, text, bigint, text, uuid) to authenticated;

-- History: Market -> Food x3; Bus -> Transport x2; Pharmacy -> Food x1; Mixed -> Food x3, Transport x1;
-- Tied -> Food x2, Transport x2; a salary-like income called Market -> Salary x1.
select pg_temp.entry(1, 'Market', 3000, 'expense', (select food from cat));
select pg_temp.entry(2, 'Market', 4000, 'expense', (select food from cat));
select pg_temp.entry(3, 'Market', 5000, 'expense', (select food from cat));
select pg_temp.entry(4, 'Bus', 500, 'expense', (select transport from cat));
select pg_temp.entry(5, 'Bus', 600, 'expense', (select transport from cat));
select pg_temp.entry(6, 'Pharmacy', 2000, 'expense', (select food from cat));
select pg_temp.entry(7, 'Mixed', 100, 'expense', (select food from cat));
select pg_temp.entry(8, 'Mixed', 100, 'expense', (select food from cat));
select pg_temp.entry(9, 'Mixed', 100, 'expense', (select food from cat));
select pg_temp.entry(10, 'Mixed', 100, 'expense', (select transport from cat));
select pg_temp.entry(11, 'Tied', 100, 'expense', (select food from cat));
select pg_temp.entry(12, 'Tied', 100, 'expense', (select food from cat));
select pg_temp.entry(13, 'Tied', 100, 'expense', (select transport from cat));
select pg_temp.entry(14, 'Tied', 100, 'expense', (select transport from cat));

-- New, uncategorised entries
select pg_temp.entry(21, 'Market', 6000, 'expense');
select pg_temp.entry(22, '  MARKET  ', 7000, 'expense');
select pg_temp.entry(23, 'Bus', 700, 'expense');
select pg_temp.entry(24, 'Pharmacy', 2500, 'expense');
select pg_temp.entry(25, 'Mixed', 100, 'expense');
select pg_temp.entry(26, 'Tied', 100, 'expense');
select pg_temp.entry(27, 'Never seen before', 900, 'expense');
select pg_temp.entry(28, 'Market', 100000, 'income');
select pg_temp.entry(29, 'Market', 8000, 'expense');
select public.reverse_transaction('20000000-0000-0000-0000-000000000001',(select id from public.transactions where idempotency_key = '10000000-0000-0000-0000-000000000029'),'oops');
select public.create_account_transfer('30000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002',1000,'move',now());

create temp table before as
select (select count(*) from public.transactions) as tx_count,
       public.get_account_balance('a1000000-0000-0000-0000-000000000001') as balance,
       (public.get_budget_status(date_trunc('month', now())::date) ->> 'uncategorised_spent')::bigint as uncategorised;
grant all on before to anon, authenticated;

-- ======================================================================================================
-- Finding suggestions
-- ======================================================================================================
select is(public.suggest_categories(), 4, 'four entries get a suggestion');

select is((select count(*) from public.ai_suggestions), 4::bigint, 'four stored');
select is(public.suggest_categories(), 0, 'asking again creates nothing');

create or replace function pg_temp.sug(p_n integer) returns jsonb language sql stable as $$
  select s from jsonb_array_elements(public.get_ai_suggestions('pending')) s
   where s -> 'transaction' ->> 'id' = (select id::text from public.transactions where idempotency_key = ('10000000-0000-0000-0000-' || lpad(p_n::text, 12, '0')))
$$;
grant execute on function pg_temp.sug(integer) to authenticated;

select is(pg_temp.sug(21) ->> 'suggested_category_name', 'Food', 'Market goes to Food');
select is((pg_temp.sug(21) ->> 'confidence')::int, 75, 'three of three earlier entries is 75, not 100');
select is(pg_temp.sug(21) ->> 'reason', 'You put all 3 earlier entries described as "Market" in Food.', 'with a plain reason');
select is(jsonb_array_length(pg_temp.sug(21) -> 'evidence_ids'), 3, 'and the entries it is based on');
select is(pg_temp.sug(21) ->> 'label', 'suggestion', 'it is labelled as a suggestion');
select is(pg_temp.sug(21) ->> 'source', 'rules', 'from rules, not a model');
select is(pg_temp.sug(21) ->> 'status', 'pending', 'pending until decided');
select is((pg_temp.sug(21) -> 'transaction' ->> 'amount')::bigint, 6000::bigint, 'the entry is shown');
select is(pg_temp.sug(21) -> 'transaction' ->> 'account_name', 'Bank', 'with its account');
select is(pg_temp.sug(22) ->> 'suggested_category_name', 'Food', 'case and extra spaces do not matter');
select is(pg_temp.sug(23) ->> 'suggested_category_name', 'Transport', 'Bus goes to Transport');
select is((pg_temp.sug(23) ->> 'confidence')::int, 67, 'two of two earlier entries is 67');
select is(pg_temp.sug(24), null::jsonb, 'one earlier entry is not enough');
select is(pg_temp.sug(25) ->> 'reason', 'You put 3 of 4 earlier entries described as "Mixed" in Food.', 'a mixed history says so');
select is((pg_temp.sug(25) ->> 'confidence')::int, 60, 'and is only just confident enough');
select is(pg_temp.sug(26), null::jsonb, 'a tie gives no suggestion');
select is(pg_temp.sug(27), null::jsonb, 'nothing known, nothing suggested');
select is(pg_temp.sug(28), null::jsonb, 'an income entry is not matched against expense history');
select is(pg_temp.sug(29), null::jsonb, 'a reversed entry is left alone');
select is((select count(*) from public.ai_suggestions where transaction_id in (select id from public.transactions where transaction_type in ('transfer_in','transfer_out','reversal'))), 0::bigint, 'transfers and reversals never get suggestions');

-- ======================================================================================================
-- Suggestions change nothing by themselves
-- ======================================================================================================
select is((select count(*) from public.transactions), (select tx_count from before), 'no entries were added');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), (select balance from before), 'no balance moved');
select is((public.get_budget_status(date_trunc('month', now())::date) ->> 'uncategorised_spent')::bigint, (select uncategorised from before), 'no category was set');
select is((select count(*) from public.ledger_entries l join public.ai_suggestions s on s.transaction_id = l.id where l.category_id is not null), 0::bigint, 'every suggested entry is still uncategorised');

-- ======================================================================================================
-- Approving
-- ======================================================================================================
select is(public.decide_ai_suggestion((pg_temp.sug(21) ->> 'id')::uuid, 'approve'), 'approved', 'approving works');
select is((select category_id from public.ledger_entries where description = 'Market' and amount = 6000), (select food from cat), 'the category is now set');
select is((public.get_budget_status(date_trunc('month', now())::date) ->> 'uncategorised_spent')::bigint, (select uncategorised from before) - 6000, 'and the budget sees it');
select is((select count(*) from public.transactions), (select tx_count from before), 'still no new entries');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), (select balance from before), 'and no balance moved');
select is((select status from public.ai_suggestions where transaction_id = (select id from public.transactions where idempotency_key = '10000000-0000-0000-0000-000000000021')), 'approved', 'the suggestion is marked approved');
select is((select applied_category_id from public.ai_suggestions where transaction_id = (select id from public.transactions where idempotency_key = '10000000-0000-0000-0000-000000000021')), (select food from cat), 'with what was applied');
select ok((select decided_at is not null from public.ai_suggestions where transaction_id = (select id from public.transactions where idempotency_key = '10000000-0000-0000-0000-000000000021')), 'and when');
select is((select count(*) from public.audit_logs where action = 'ai.suggestion_approved'), 1::bigint, 'it is audited');
select is((select count(*) from public.audit_logs where action = 'transaction.categorized' and entity_id = (select id from public.transactions where idempotency_key = '10000000-0000-0000-0000-000000000021')), 1::bigint, 'with the normal categorisation history');
select throws_like($$select public.decide_ai_suggestion((select id from public.ai_suggestions where transaction_id = (select id from public.transactions where idempotency_key = '10000000-0000-0000-0000-000000000021')), 'approve')$$, '%SUGGESTION_ALREADY_DECIDED%', 'a decision cannot be made twice');
select is(jsonb_array_length(public.get_ai_suggestions('approved')), 1, 'it moves to the approved list');
select is(public.get_ai_suggestions('approved') -> 0 ->> 'applied_category_name', 'Food', 'which names what was applied');

-- Overriding the suggestion
select throws_like($$select public.decide_ai_suggestion((select s ->> 'id' from jsonb_array_elements(public.get_ai_suggestions('pending')) s where s -> 'transaction' ->> 'amount' = '7000')::uuid, 'approve', (select salary from cat))$$, '%CATEGORY_TYPE_MISMATCH%', 'an income category cannot be chosen for spending');
select is((select status from public.ai_suggestions where transaction_id = (select id from public.transactions where idempotency_key = '10000000-0000-0000-0000-000000000022')), 'pending', 'and the refused approval leaves it pending');
select is(public.decide_ai_suggestion((select s ->> 'id' from jsonb_array_elements(public.get_ai_suggestions('pending')) s where s -> 'transaction' ->> 'amount' = '7000')::uuid, 'approve', (select transport from cat)), 'approved', 'a different category can be chosen instead');
select is((select category_id from public.ledger_entries where description = '  MARKET  '), (select transport from cat), 'and is what gets applied');
select is((select details ->> 'changed_from_suggestion' from public.audit_logs where action = 'ai.suggestion_approved' and details ->> 'category_id' = (select transport::text from cat)), 'true', 'the audit trail says it was changed');

-- ======================================================================================================
-- Dismissing
-- ======================================================================================================
select is(public.decide_ai_suggestion((pg_temp.sug(23) ->> 'id')::uuid, 'dismiss'), 'dismissed', 'dismissing works');
select is((select count(*) from public.ledger_entries where description = 'Bus' and amount = 700 and category_id is not null), 0::bigint, 'dismissing sets no category');
select is(public.suggest_categories(), 0, 'a dismissed suggestion is not made again');
select is(jsonb_array_length(public.get_ai_suggestions('dismissed')), 1, 'it is in the dismissed list');

-- ======================================================================================================
-- A suggestion that no longer applies
-- ======================================================================================================
select pg_temp.entry(31, 'Market', 1111, 'expense');
select is(public.suggest_categories(), 1, 'a new Market entry gets one');
select public.set_transaction_category((select id from public.transactions where idempotency_key = '10000000-0000-0000-0000-000000000031'), (select transport from cat));
select is((select s ->> 'is_stale' from jsonb_array_elements(public.get_ai_suggestions('pending')) s where s -> 'transaction' ->> 'amount' = '1111'), 'true', 'categorising by hand makes it stale');
select is(public.decide_ai_suggestion((select s ->> 'id' from jsonb_array_elements(public.get_ai_suggestions('pending')) s where s -> 'transaction' ->> 'amount' = '1111')::uuid, 'approve'), 'expired', 'approving a stale one only expires it');
select is((select category_id from public.ledger_entries where description = 'Market' and amount = 1111), (select transport from cat), 'and never overwrites the person''s own choice');
select is(jsonb_array_length(public.get_ai_suggestions('expired')), 1, 'it is in the expired list');

-- ======================================================================================================
-- Refusals
-- ======================================================================================================
select throws_like($$select public.decide_ai_suggestion(gen_random_uuid(), 'approve')$$, '%SUGGESTION_NOT_FOUND%', 'an unknown suggestion');
select throws_like($$select public.decide_ai_suggestion(null, 'approve')$$, '%SUGGESTION_NOT_FOUND%', 'a missing one');
select throws_like($$select public.decide_ai_suggestion((select id from public.ai_suggestions limit 1), 'delete')$$, '%INVALID_DECISION%', 'only approve or dismiss');
select throws_like($$select public.decide_ai_suggestion((select id from public.ai_suggestions limit 1), null)$$, '%INVALID_DECISION%', 'a decision is required');
select throws_like($$select public.get_ai_suggestions('everything')$$, '%INVALID_STATUS%', 'an unknown list');
select throws_like($$select public.get_ai_suggestions('pending', 0)$$, '%INVALID_LIMIT%', 'a page cannot be empty');
select throws_like($$select public.suggest_categories(0)$$, '%INVALID_LIMIT%', 'asking for none is refused');
select throws_like($$select public.suggest_categories(201)$$, '%INVALID_LIMIT%', 'or too many');

-- No direct writes
select throws_ok($$insert into public.ai_suggestions (user_id, kind, transaction_id, suggested_category_id, confidence, reason) values ('aaaaaaaa-0000-0000-0000-000000000001','category',(select id from public.transactions limit 1),(select food from cat),99,'x')$$, '42501', null, 'a client cannot write a suggestion directly');
select throws_ok($$update public.ai_suggestions set status = 'approved'$$, '42501', null, 'or approve one directly');
select throws_ok($$select public.ai_normalise_text('x')$$, '42501', null, 'internal helpers are not callable');

-- ======================================================================================================
-- Privacy
-- ======================================================================================================
create temp table mine as select id from public.ai_suggestions where status = 'pending' limit 1;
grant all on mine to anon, authenticated;
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
select is(public.get_ai_suggestions('pending'), '[]'::jsonb, 'another user sees none');
select is(public.suggest_categories(), 0, 'and gets none from someone else''s history');
select throws_like($$select public.decide_ai_suggestion((select id from mine), 'approve')$$, '%SUGGESTION_NOT_FOUND%', 'and cannot decide another person''s suggestion');
select is((select count(*) from public.ai_suggestions), 0::bigint, 'nor read the table');

reset role;
set local role anon;
select throws_ok($$select public.suggest_categories()$$, '42501', null, 'signed-out callers cannot suggest');
select throws_ok($$select public.get_ai_suggestions()$$, '42501', null, 'nor list');
select throws_ok($$select public.decide_ai_suggestion(gen_random_uuid(), 'approve')$$, '42501', null, 'nor decide');
reset role;
set local role authenticated;

-- ======================================================================================================
-- Read-only while account deletion is pending
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
select pg_temp.entry(41, 'Bus', 800, 'expense');
select public.request_account_deletion();
select is(jsonb_array_length(public.get_ai_suggestions('approved')), 2, 'reading still works');
select throws_like($$select public.suggest_categories()$$, '%ACCOUNT_DELETION_PENDING%', 'finding suggestions is blocked');
select public.cancel_account_deletion();
select is(public.suggest_categories(), 1, 'and works again after cancelling');
select public.request_account_deletion();
select throws_like($$select public.decide_ai_suggestion((select id from public.ai_suggestions where status = 'pending' limit 1), 'approve')$$, '%ACCOUNT_DELETION_PENDING%', 'deciding is blocked too');
select is((select count(*) from public.ai_suggestions where status = 'pending'), 2::bigint, 'and nothing was decided');

select * from finish();
rollback;
