-- pgTAP: SMS detection, database side (migration 024). Pending items are proposals and change nothing.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

create temp table d as select (date_trunc('month', now() at time zone 'Africa/Kigali'))::date as cur;
create temp table snap (label text primary key, v jsonb);
grant all on d, snap to anon, authenticated;
do $$
begin
  if pg_my_temp_schema() <> 0 then
    execute 'grant all on all tables in schema pg_temp to anon, authenticated';
  end if;
end $$;

-- Everything a figure could come from, in one value.
create function pg_temp.figures() returns jsonb language sql as $$
  select jsonb_build_object(
    'balance', public.get_account_balance('a1000000-0000-0000-0000-000000000001'),
    'budget', public.get_budget_status((select cur from d)),
    'report', public.get_month_report((select cur from d)),
    'recon', (select to_jsonb(p) from public.preview_reconciliation('a1000000-0000-0000-0000-000000000001', 500000, 'user_verified') p),
    'week', public.get_weekly_review(),
    'entries', (select count(*) from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'),
    'reminders', (select count(*) from public.notifications where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'))
$$;

insert into auth.users (id) values
  ('aaaaaaaa-0000-0000-0000-000000000001'),
  ('bbbbbbbb-0000-0000-0000-000000000002');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;

insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Wallet', 'cash', 100000);

-- ======================================================================================================
-- Off by default
-- ======================================================================================================
reset role;
select is((select enabled from public.feature_flags where name = 'sms_detection'), false, 'the SMS flag ships off');
set local role authenticated;
select throws_ok($$select public.submit_detected_transaction(5000,'out','Market',now(),'fp-aaaaaaaa-1')$$, '55000', 'FEATURE_DISABLED', 'nothing can be submitted while the flag is off');
select throws_ok($$select count(*) from public.feature_flags$$, '42501', null, 'signed-in users cannot read the flags');
select throws_ok($$update public.feature_flags set enabled = true$$, '42501', null, 'or change them');
select throws_ok($$insert into public.detected_transactions (user_id, amount, direction, detected_at, fingerprint) values ('aaaaaaaa-0000-0000-0000-000000000001', 1, 'in', now(), 'direct-write-1')$$, '42501', null, 'the table cannot be written directly');
select throws_ok($$select public.feature_enabled('sms_detection')$$, '42501', null, 'the flag check is not callable by clients');
select is((select count(*) from public.get_detected_transactions()), 0::bigint, 'reading is allowed and empty');

reset role;
update public.feature_flags set enabled = true where name = 'sms_detection';
set local role authenticated;

-- ======================================================================================================
-- Submitting: validation and idempotency
-- ======================================================================================================
select throws_ok($$select public.submit_detected_transaction(0,'out','x',now(),'fp-aaaaaaaa-2')$$, '22023', 'INVALID_AMOUNT', 'zero amount refused');
select throws_ok($$select public.submit_detected_transaction(-5,'out','x',now(),'fp-aaaaaaaa-2')$$, '22023', 'INVALID_AMOUNT', 'negative amount refused');
select throws_ok($$select public.submit_detected_transaction(5,'sideways','x',now(),'fp-aaaaaaaa-2')$$, '22023', 'INVALID_DIRECTION', 'bad direction refused');
select throws_ok($$select public.submit_detected_transaction(5,'out','x',now() + interval '3 days','fp-aaaaaaaa-2')$$, '22023', 'INVALID_DATE', 'future date refused');
select throws_ok($$select public.submit_detected_transaction(5,'out','x',now(),'short')$$, '22023', 'INVALID_FINGERPRINT', 'short fingerprint refused');

insert into snap select 'before', pg_temp.figures();

create temp table ids as select 'out1'::text as k, public.submit_detected_transaction(12000,'out','  Market  ',now() - interval '1 hour','fp-aaaaaaaa-1') as id;
grant all on ids to authenticated;
insert into ids select 'in1', public.submit_detected_transaction(50000,'in','Salary part',now() - interval '2 hours','fp-aaaaaaaa-3');
insert into ids select 'out2', public.submit_detected_transaction(1500,'out',null,now(),'fp-aaaaaaaa-4');
select is(public.submit_detected_transaction(12000,'out','Market',now(),'fp-aaaaaaaa-1'), (select id from ids where k = 'out1'), 'the same message again is the same item');
select is((select count(*) from public.get_detected_transactions()), 3::bigint, 'three pending items');
select is((select counterparty from public.get_detected_transactions() where id = (select id from ids where k = 'out1')), 'Market', 'the label is trimmed');

-- ======================================================================================================
-- Pending items change nothing anywhere
-- ======================================================================================================
select is(pg_temp.figures(), (select v from snap where label = 'before'),
  'balance, budget, report, reconciliation preview, weekly review, entries and reminders are all unchanged by pending items');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 100000::bigint, 'the balance is still the opening balance');
select is(public.generate_my_notifications(), 0, 'and no reminder is created from them');

-- The ledger still refuses SMS as a source.
select throws_ok($$select public.post_transaction(gen_random_uuid(),'a1000000-0000-0000-0000-000000000001',100,'expense','x',now(),null,'sms','r')$$, '42501', 'SOURCE_NOT_ALLOWED', 'the ledger rejects sms as a source');
select throws_ok($$select public.post_transaction(gen_random_uuid(),'a1000000-0000-0000-0000-000000000001',100,'expense','x',now(),null,'detected','r')$$, '42501', 'SOURCE_NOT_ALLOWED', 'and any other non-manual source');

-- ======================================================================================================
-- Confirm and dismiss
-- ======================================================================================================
create temp table op as select gen_random_uuid() as id;
grant all on op to authenticated;
select lives_ok($$select public.confirm_detected_transaction((select id from ids where k = 'out1'), (select id from op), 'a1000000-0000-0000-0000-000000000001')$$, 'confirming posts an entry');
select is((select count(*) from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 1::bigint, 'exactly one entry');
select is((select amount from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 12000::bigint, 'with the detected amount');
select is((select transaction_type from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 'expense', 'an outgoing item is an expense');
select is((select source from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 'manual', 'a confirmed entry is a manual entry');
select is((select description from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 'Market', 'described by the label');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 88000::bigint, 'the balance moves only now, by exactly that amount');
select is((select status from public.get_detected_transactions('confirmed')), 'confirmed', 'the item shows as confirmed');
select is(public.confirm_detected_transaction((select id from ids where k = 'out1'), gen_random_uuid(), 'a1000000-0000-0000-0000-000000000001'),
  (select transaction_id from public.get_detected_transactions('confirmed')), 'confirming again returns the same entry');
select is((select count(*) from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 1::bigint, 'and never posts twice');
select throws_ok($$select public.dismiss_detected_transaction((select id from ids where k = 'out1'))$$, '55000', 'ALREADY_DECIDED', 'a confirmed item cannot be dismissed');

select lives_ok($$select public.confirm_detected_transaction((select id from ids where k = 'in1'), gen_random_uuid(), 'a1000000-0000-0000-0000-000000000001')$$, 'an incoming item can be confirmed');
select is((select transaction_type from public.transactions where description = 'Salary part'), 'income', 'as income');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 138000::bigint, 'and raises the balance');
select is((select description from public.transactions where amount = 50000 and user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 'Salary part', 'with its label');

select lives_ok($$select public.dismiss_detected_transaction((select id from ids where k = 'out2'))$$, 'dismissing works');
select lives_ok($$select public.dismiss_detected_transaction((select id from ids where k = 'out2'))$$, 'and is harmless twice');
select throws_ok($$select public.confirm_detected_transaction((select id from ids where k = 'out2'), gen_random_uuid(), 'a1000000-0000-0000-0000-000000000001')$$, '55000', 'ALREADY_DECIDED', 'a dismissed item cannot be confirmed');
select is((select count(*) from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 2::bigint, 'dismissing posted nothing');
select is((select count(*) from public.get_detected_transactions()), 0::bigint, 'nothing is left pending');
select throws_ok($$select public.get_detected_transactions('nope')$$, '22023', 'INVALID_STATUS', 'a bad status filter is refused');
select throws_ok($$select public.confirm_detected_transaction(gen_random_uuid(), gen_random_uuid(), 'a1000000-0000-0000-0000-000000000001')$$, 'P0002', 'NOT_FOUND', 'an unknown item is not found');

-- ======================================================================================================
-- Another person sees and decides nothing
-- ======================================================================================================
select public.submit_detected_transaction(7000,'out','Airtime',now(),'fp-aaaaaaaa-5');
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
select is((select count(*) from public.get_detected_transactions(null)), 0::bigint, 'person B sees none of the items');
select is((select count(*) from public.detected_transactions), 0::bigint, 'nor the rows');
select throws_ok($$select public.dismiss_detected_transaction((select id from public.detected_transactions where false union all select 'dddddddd-0000-0000-0000-000000000000'::uuid))$$, 'P0002', 'NOT_FOUND', 'B cannot dismiss A''s item');
reset role;
select is((select count(*) from public.detected_transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001' and status = 'pending'), 1::bigint, 'it is still pending');
create temp table a_item as select id from public.detected_transactions where fingerprint = 'fp-aaaaaaaa-5';
grant all on a_item to authenticated;
set local role authenticated;
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
select throws_ok($$select public.dismiss_detected_transaction((select id from a_item))$$, 'P0002', 'NOT_FOUND', 'B cannot dismiss it');
select throws_ok($$select public.confirm_detected_transaction((select id from a_item), gen_random_uuid(), 'a1000000-0000-0000-0000-000000000001')$$, 'P0002', 'NOT_FOUND', 'or confirm it');

-- ======================================================================================================
-- Deletion pending: read-only
-- ======================================================================================================
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
select public.request_account_deletion();
select throws_ok($$select public.submit_detected_transaction(5,'out','x',now(),'fp-aaaaaaaa-9')$$, '55000', 'ACCOUNT_DELETION_PENDING', 'nothing new while deletion is pending');
select throws_ok($$select public.confirm_detected_transaction((select id from a_item), gen_random_uuid(), 'a1000000-0000-0000-0000-000000000001')$$, '55000', 'ACCOUNT_DELETION_PENDING', 'nothing is confirmed');
select throws_ok($$select public.dismiss_detected_transaction((select id from a_item))$$, '55000', 'ACCOUNT_DELETION_PENDING', 'nothing is dismissed');
select is((select count(*) from public.get_detected_transactions()), 1::bigint, 'but the list is still readable');

-- ======================================================================================================
-- Privileges
-- ======================================================================================================
reset role;
select is(has_function_privilege('anon', 'public.submit_detected_transaction(bigint,text,text,timestamptz,text)', 'execute'), false, 'signed-out callers cannot submit');
select is(has_function_privilege('anon', 'public.confirm_detected_transaction(uuid,uuid,uuid,uuid)', 'execute'), false, 'confirm');
select is(has_function_privilege('authenticated', 'public.feature_enabled(text)', 'execute'), false, 'clients cannot call the flag check');
select is(has_table_privilege('authenticated', 'public.detected_transactions', 'insert,update,delete'), false, 'no direct writes for clients');

select * from finish();
rollback;
