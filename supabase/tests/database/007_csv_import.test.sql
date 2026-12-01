-- pgTAP: CSV import (import_csv_batch): validation, duplicate protection, atomicity, isolation, read-only.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Results of calls that must run exactly once are kept here, then asserted on.
create temp table res (k text primary key, r jsonb);
grant all on res to anon, authenticated;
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
  ('a1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Bank', 'bank', 100000),
  ('a2000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-000000000001', 'Cash', 'cash', 0);

-- File 1: salary in, rent out, one 'coffee' twice (two real purchases), with a bank id on one row ------------------
-- hash of the file is just a 64-hex string to the database
-- Dry run first: reports, writes nothing --------------------------------------------------------------------------------
insert into res select 'dry', public.import_csv_batch('10000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','nov.csv',repeat('a',64),
  '[{"row":2,"date":"2026-11-01","amount":50000,"type":"income","description":"Salary"},
    {"row":3,"date":"2026-11-02","amount":20000,"type":"expense","description":"Rent"},
    {"row":4,"date":"2026-11-03","amount":1500,"type":"expense","description":"Coffee"},
    {"row":5,"date":"2026-11-03","amount":1500,"type":"expense","description":"Coffee"},
    {"row":6,"date":"2026-11-04","amount":700,"type":"fee","description":"Bank fee","external_id":"TXN-9001"}]'::jsonb,
  true, true);
select is((select (r ->> 'imported')::int from res where k = 'dry'), 5::int, 'dry run: five rows would import');
select is((select (r ->> 'dry_run')::boolean from res where k = 'dry'), true, 'and says it is a dry run');
select is((select r -> 'batch_id' from res where k = 'dry'), 'null'::jsonb, 'with no batch id');
select is((select count(*) from public.transactions), 0::bigint, 'dry run wrote no transactions');
select is((select count(*) from public.import_batches), 0::bigint, 'dry run wrote no batch');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 100000::bigint, 'dry run left the balance alone');

-- Commit ---------------------------------------------------------------------------------------------------------------------------------
insert into res select 'first', public.import_csv_batch('10000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001','nov.csv',repeat('a',64),
  '[{"row":2,"date":"2026-11-01","amount":50000,"type":"income","description":"Salary"},
    {"row":3,"date":"2026-11-02","amount":20000,"type":"expense","description":"Rent"},
    {"row":4,"date":"2026-11-03","amount":1500,"type":"expense","description":"Coffee"},
    {"row":5,"date":"2026-11-03","amount":1500,"type":"expense","description":"Coffee"},
    {"row":6,"date":"2026-11-04","amount":700,"type":"fee","description":"Bank fee","external_id":"TXN-9001"}]'::jsonb);
select is((select (r ->> 'imported')::int from res where k = 'first'), 5::int, 'five rows imported, including both identical coffees');
select is((select jsonb_array_length(r -> 'duplicates') from res where k = 'first'), 0, 'no duplicates the first time');
select is((select jsonb_array_length(r -> 'rejected') from res where k = 'first'), 0, 'nothing rejected');
select is((select count(*) from public.transactions where source = 'csv'), 5::bigint, 'five csv transactions exist');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 126300::bigint, 'balance = 100000 + 50000 - 20000 - 1500 - 1500 - 700');
select is((select count(*) from public.transactions where import_batch_id = (select (r ->> 'batch_id')::uuid from res where k = 'first')), 5::bigint, 'all five are linked to the batch');
select is((select imported_count from public.import_batches), 5, 'the batch records the imported count');
select is((select total_rows from public.import_batches), 5, 'and the total rows');
select is((select file_name from public.import_batches), 'nov.csv', 'and the file name');
select is((select count(*) from public.transactions where source = 'csv' and source_reference is not null), 5::bigint, 'every row has a stable reference');
select is((select count(distinct source_reference) from public.transactions where source = 'csv'), 5::bigint, 'and the references are all different');
select ok((select source_reference from public.transactions where description = 'Bank fee') like 'csvid:%', 'a bank-supplied id is used as the reference when given');
select is((select count(*) from public.transactions where description = 'Coffee'), 2::bigint, 'identical rows in one file are both kept');
select is((select count(*) from public.audit_logs where action = 'import.committed'), 1::bigint, 'the import is audited');
select is((select (transaction_date at time zone 'Africa/Kigali')::time from public.transactions where description = 'Salary'), time '12:00', 'rows are dated at midday in the profile time zone');
select is((select (transaction_date at time zone 'Africa/Kigali')::date from public.transactions where description = 'Salary'), date '2026-11-01', 'on the date in the file');
select is((select signed_amount from public.ledger_entries where description = 'Bank fee'), -700::bigint, 'a fee is negative in the ledger view');

-- Idempotency -------------------------------------------------------------------------------------------------------------------------------
select is(
  public.import_csv_batch('10000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001','nov.csv',repeat('a',64),
    '[{"row":2,"date":"2026-11-01","amount":50000,"type":"income","description":"Salary"},
      {"row":3,"date":"2026-11-02","amount":20000,"type":"expense","description":"Rent"},
      {"row":4,"date":"2026-11-03","amount":1500,"type":"expense","description":"Coffee"},
      {"row":5,"date":"2026-11-03","amount":1500,"type":"expense","description":"Coffee"},
      {"row":6,"date":"2026-11-04","amount":700,"type":"fee","description":"Bank fee","external_id":"TXN-9001"}]'::jsonb),
  (select r from res where k = 'first'), 'replaying the same operation returns the original report');
select is((select count(*) from public.transactions), 5::bigint, 'and writes nothing more');
select is((select count(*) from public.import_batches), 1::bigint, 'nor a second batch');
select throws_like($$select public.import_csv_batch('10000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001','nov.csv',repeat('a',64),'[{"row":2,"date":"2026-11-01","amount":1,"type":"income"}]'::jsonb)$$, '%IDEMPOTENCY_KEY_REUSED%', 'the same operation id with different rows is refused');
select throws_like($$select public.post_transaction('10000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',1,'income','x',now())$$, '%IDEMPOTENCY_KEY_REUSED%', 'an import operation id cannot drive a posting');

-- Re-importing the same file: everything is a duplicate, listed, nothing posted -------------------------------------------
insert into res select 'again', public.import_csv_batch('10000000-0000-0000-0000-000000000003','a1000000-0000-0000-0000-000000000001','nov.csv',repeat('a',64),
  '[{"row":2,"date":"2026-11-01","amount":50000,"type":"income","description":"Salary"},
    {"row":3,"date":"2026-11-02","amount":20000,"type":"expense","description":"Rent"},
    {"row":4,"date":"2026-11-03","amount":1500,"type":"expense","description":"Coffee"},
    {"row":5,"date":"2026-11-03","amount":1500,"type":"expense","description":"Coffee"},
    {"row":6,"date":"2026-11-04","amount":700,"type":"fee","description":"Bank fee","external_id":"TXN-9001"}]'::jsonb);
select is((select (r ->> 'imported')::int from res where k = 'again'), 0::int, 're-importing the same file imports nothing');
select is((select r -> 'duplicates' from res where k = 'again'), '[2,3,4,5,6]'::jsonb, 'and lists every row as a duplicate (none silently dropped)');
select is((select count(*) from public.transactions), 5::bigint, 'no extra transactions');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 126300::bigint, 'the balance is unchanged');
select is((select count(*) from public.import_batches where imported_count = 0 and duplicate_count = 5), 1::bigint, 'the repeat is recorded as a batch with five duplicates and nothing imported');
select is((select count(*) from public.import_batches where file_hash = repeat('a',64)), 2::bigint, 'so the history shows both attempts');

-- Overlapping statement: one old row, one new row, a third identical coffee --------------------------------------------------
insert into res select 'overlap', public.import_csv_batch('10000000-0000-0000-0000-000000000004','a1000000-0000-0000-0000-000000000001','nov-part2.csv',repeat('b',64),
  '[{"row":2,"date":"2026-11-03","amount":1500,"type":"expense","description":"coffee"},
    {"row":3,"date":"2026-11-03","amount":1500,"type":"expense","description":"  Coffee  "},
    {"row":4,"date":"2026-11-03","amount":1500,"type":"expense","description":"Coffee"},
    {"row":5,"date":"2026-11-10","amount":2500,"type":"expense","description":"Market"}]'::jsonb);
select is((select r -> 'duplicates' from res where k = 'overlap'), '[2,3]'::jsonb, 'the two coffees already imported are recognised, ignoring case and spacing');
select is((select (r ->> 'imported')::int from res where k = 'overlap'), 2::int, 'a third identical coffee and a new row are imported');
select is((select count(*) from public.transactions where description ilike '%coffee%'), 3::bigint, 'three coffees in total');

-- Bank ids: duplicate within a file, and the same id in another account ------------------------------------------------------
insert into res select 'ext', public.import_csv_batch('10000000-0000-0000-0000-000000000005','a1000000-0000-0000-0000-000000000001','ids.csv',repeat('c',64),
  '[{"row":2,"date":"2026-11-12","amount":100,"type":"expense","description":"A","external_id":"ID-1"},
    {"row":3,"date":"2026-11-13","amount":200,"type":"expense","description":"B","external_id":"ID-1"},
    {"row":4,"date":"2026-11-14","amount":300,"type":"expense","description":"C","external_id":"TXN-9001"}]'::jsonb);
select is((select r -> 'duplicates' from res where k = 'ext'), '[3,4]'::jsonb, 'a repeated bank id (in the file or from before) is a duplicate');
select is((select (r ->> 'imported')::int from res where k = 'ext'), 1::int, 'only the first use of a new id imports');
insert into res select 'ext2', public.import_csv_batch('10000000-0000-0000-0000-000000000006','a2000000-0000-0000-0000-000000000002','ids-cash.csv',repeat('d',64),
  '[{"row":2,"date":"2026-11-12","amount":100,"type":"income","description":"A","external_id":"ID-1"}]'::jsonb);
select is((select (r ->> 'imported')::int from res where k = 'ext2'), 1::int, 'the same bank id in a different account is a different transaction');

-- Row validation ------------------------------------------------------------------------------------------------------------------------------
create temp table bad_rows (row_no int, row_json jsonb, reason text);
grant all on bad_rows to anon, authenticated;
insert into bad_rows values
  (2, '{"row":2,"date":"2026-11-01","amount":0,"type":"income"}', 'invalid_amount'),
  (3, '{"row":3,"date":"2026-11-01","amount":-5,"type":"income"}', 'invalid_amount'),
  (4, '{"row":4,"date":"2026-11-01","amount":1000000000000000,"type":"income"}', 'invalid_amount'),
  (5, '{"row":5,"date":"2026-11-01","amount":"abc","type":"income"}', 'invalid_row'),
  (6, '{"row":6,"date":"2026-11-01","amount":5,"type":"transfer_in"}', 'invalid_type'),
  (7, '{"row":7,"date":"2026-11-01","amount":5,"type":"reconciliation_adjustment"}', 'invalid_type'),
  (8, '{"row":8,"date":"2026-11-01","amount":5}', 'invalid_type'),
  (9, '{"row":9,"date":"1999-12-31","amount":5,"type":"income"}', 'invalid_date'),
  (10, '{"row":10,"date":"2099-01-01","amount":5,"type":"income"}', 'invalid_date'),
  (11, '{"row":11,"date":"not a date","amount":5,"type":"income"}', 'invalid_row'),
  (12, '{"row":12,"date":"2026-02-31","amount":5,"type":"income"}', 'invalid_row'),
  (13, '{"row":13,"amount":5,"type":"income"}', 'invalid_date'),
  (14, '{"row":14,"date":"2026-11-01","amount":5,"type":"income","description":"%s"}', 'description_too_long'),
  (15, '{"row":15,"date":"2026-11-01","amount":5,"type":"income","external_id":"%s"}', 'external_id_too_long');
update bad_rows set row_json = replace(row_json::text, '%s', repeat('x', 501))::jsonb where row_no = 14;
update bad_rows set row_json = replace(row_json::text, '%s', repeat('x', 101))::jsonb where row_no = 15;

select is(
  (select jsonb_agg(x.o order by (x.o ->> 'row')::int)
     from jsonb_array_elements((select r -> 'rejected' from (select public.import_csv_batch('20000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','bad.csv',repeat('e',64),(select jsonb_agg(row_json order by row_no) from bad_rows), true, true) as r) q)) as x(o)),
  (select jsonb_agg(jsonb_build_object('row', row_no, 'reason', reason) order by row_no) from bad_rows),
  'each kind of bad row is rejected with the right reason (dry run, partial allowed)');

-- Atomicity: invalid rows without explicit consent write nothing -------------------------------------------------------------------
select is((select count(*) from public.transactions), 9::bigint, 'baseline transaction count before the invalid imports');
select throws_like($$select public.import_csv_batch('20000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001','mixed.csv',repeat('f',64),'[{"row":2,"date":"2026-11-20","amount":9000,"type":"income","description":"good"},{"row":3,"date":"2026-11-20","amount":0,"type":"income","description":"bad"}]'::jsonb)$$, '%IMPORT_HAS_INVALID_ROWS%', 'a file with an invalid row is refused unless partial import is confirmed');
select is((select count(*) from public.transactions), 9::bigint, 'and nothing was written, not even the good row');
select is((select count(*) from public.import_batches where file_hash = repeat('f',64)), 0::bigint, 'nor a batch');

insert into res select 'partial', public.import_csv_batch('20000000-0000-0000-0000-000000000003','a1000000-0000-0000-0000-000000000001','mixed.csv',repeat('f',64),
  '[{"row":2,"date":"2026-11-20","amount":9000,"type":"income","description":"good"},{"row":3,"date":"2026-11-20","amount":0,"type":"income","description":"bad"}]'::jsonb, true);
select is((select (r ->> 'imported')::int from res where k = 'partial'), 1::int, 'with partial import confirmed, the valid row is imported');
select is((select r -> 'rejected' from res where k = 'partial'), '[{"row":3,"reason":"invalid_amount"}]'::jsonb, 'and the rejected row is reported with its reason');
select is((select rejected_count from public.import_batches where file_hash = repeat('f',64)), 1, 'the batch records the rejected count');

-- Limits --------------------------------------------------------------------------------------------------------------------------------------------
select throws_like($$select public.import_csv_batch('30000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','x.csv',repeat('a',64),'[]'::jsonb)$$, '%IMPORT_EMPTY%', 'an empty file is refused');
select throws_like($$select public.import_csv_batch('30000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','x.csv',repeat('a',64),'{"a":1}'::jsonb)$$, '%IMPORT_EMPTY%', 'rows that are not an array are refused');
select throws_like($$select public.import_csv_batch('30000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','x.csv',repeat('a',64),null)$$, '%IMPORT_EMPTY%', 'missing rows are refused');
select throws_like($$select public.import_csv_batch('30000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','x.csv',repeat('a',64),(select jsonb_agg(jsonb_build_object('row', g, 'date', '2026-11-01', 'amount', 1, 'type', 'income')) from generate_series(1, 2001) g))$$, '%IMPORT_TOO_MANY_ROWS%', 'more than 2,000 rows is refused');
select throws_like($$select public.import_csv_batch('30000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','x.csv','nothex','[{"row":1,"date":"2026-11-01","amount":1,"type":"income"}]'::jsonb)$$, '%INVALID_FILE_HASH%', 'a malformed file hash is refused');
select throws_like($$select public.import_csv_batch('30000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','','' || repeat('a',64),'[{"row":1,"date":"2026-11-01","amount":1,"type":"income"}]'::jsonb)$$, '%INPUT_TOO_LONG%', 'an empty file name is refused');
select throws_like($$select public.import_csv_batch(null,'a1000000-0000-0000-0000-000000000001','x.csv',repeat('a',64),'[{"row":1,"date":"2026-11-01","amount":1,"type":"income"}]'::jsonb)$$, '%OPERATION_ID_REQUIRED%', 'an operation id is required');
select is(
  (select (r ->> 'imported')::int from (select public.import_csv_batch('30000000-0000-0000-0000-000000000009','a1000000-0000-0000-0000-000000000001','max.csv',repeat('9',64),(select jsonb_agg(jsonb_build_object('row', g, 'date', '2026-10-01', 'amount', g, 'type', 'income', 'description', 'bulk')) from generate_series(1, 2000) g), false, true) as r) q),
  2000::int, 'exactly 2,000 rows is accepted (dry run)');

-- Overdrafts are allowed (policy) ------------------------------------------------------------------------------------------------------------
insert into res select 'overdraft', public.import_csv_batch('40000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002','spend.csv',repeat('1',64),
  '[{"row":2,"date":"2026-11-21","amount":999999,"type":"expense","description":"huge"}]'::jsonb);
select is((select (r ->> 'imported')::int from res where k = 'overdraft'), 1::int, 'an expense larger than the balance imports');
select is((select is_overdrawn from public.account_balances where account_id = 'a2000000-0000-0000-0000-000000000002'), true, 'and the account is flagged overdrawn');

-- Consistency with the balance function --------------------------------------------------------------------------------------------------
select is(
  (select a.opening_balance + coalesce(sum(e.signed_amount), 0) from public.financial_accounts a left join public.ledger_entries e on e.account_id = a.id where a.id = 'a1000000-0000-0000-0000-000000000001' group by a.opening_balance)::bigint,
  public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 'bank: opening + sum(signed_amount) equals get_account_balance');

-- Clients cannot post csv rows any other way ---------------------------------------------------------------------------------------------
select throws_like($$select public.post_transaction('50000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'income','x',now(),null,'csv','ref-1')$$, '%SOURCE_NOT_ALLOWED%', 'post_transaction still refuses source csv');
select throws_like($$insert into public.import_batches (user_id, account_id, file_name, file_hash, total_rows, imported_count, duplicate_count, rejected_count) values ('aaaaaaaa-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','forged.csv',repeat('a',64),1,1,0,0)$$, '%permission denied%', 'clients cannot write batches directly');
select throws_like($$delete from public.import_batches$$, '%permission denied%', 'or delete them');

-- Account checks ----------------------------------------------------------------------------------------------------------------------------------
update public.financial_accounts set is_active = false where id = 'a2000000-0000-0000-0000-000000000002';
select throws_like($$select public.import_csv_batch('60000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002','x.csv',repeat('a',64),'[{"row":1,"date":"2026-11-01","amount":1,"type":"income"}]'::jsonb)$$, '%ACCOUNT_ARCHIVED%', 'an archived account cannot be imported into');
select throws_like($$select public.import_csv_batch('60000000-0000-0000-0000-000000000002',gen_random_uuid(),'x.csv',repeat('a',64),'[{"row":1,"date":"2026-11-01","amount":1,"type":"income"}]'::jsonb)$$, '%ACCOUNT_NOT_FOUND_OR_NOT_OWNED%', 'an unknown account is refused');

-- Isolation -----------------------------------------------------------------------------------------------------------------------------------------
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
select is((select count(*) from public.import_batches), 0::bigint, 'user B sees none of A batches');
select throws_like($$select public.import_csv_batch('70000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','x.csv',repeat('a',64),'[{"row":1,"date":"2026-11-01","amount":1,"type":"income"}]'::jsonb)$$, '%ACCOUNT_NOT_FOUND_OR_NOT_OWNED%', 'user B cannot import into A account');
insert into public.financial_accounts (id, user_id, name, account_type) values ('b1000000-0000-0000-0000-000000000009','bbbbbbbb-0000-0000-0000-000000000002','B bank','bank');
insert into res select 'b', public.import_csv_batch('70000000-0000-0000-0000-000000000002','b1000000-0000-0000-0000-000000000009','nov.csv',repeat('a',64),
  '[{"row":2,"date":"2026-11-01","amount":50000,"type":"income","description":"Salary"}]'::jsonb);
select is((select (r ->> 'imported')::int from res where k = 'b'), 1::int, 'user B importing the same row into their own account is not a duplicate');

-- Anonymous and signed-out ---------------------------------------------------------------------------------------------------------------------
select set_config('request.jwt.claim.sub', '', true);
select set_config('request.jwt.claims', '', true);
reset role;
set local role anon;
select throws_like($$select public.import_csv_batch(gen_random_uuid(),gen_random_uuid(),'x.csv',repeat('a',64),'[{"row":1,"date":"2026-11-01","amount":1,"type":"income"}]'::jsonb)$$, '%permission denied for function%', 'anon cannot import');
reset role;
set local role authenticated;
select throws_like($$select public.import_csv_batch(gen_random_uuid(),gen_random_uuid(),'x.csv',repeat('a',64),'[{"row":1,"date":"2026-11-01","amount":1,"type":"income"}]'::jsonb)$$, '%AUTHENTICATION_REQUIRED%', 'a missing identity is rejected');

-- Append-only batches, even for the owner role -----------------------------------------------------------------------------------------------
reset role;
select throws_like($$update public.import_batches set file_name = 'tampered.csv'$$, '%LEDGER_IMMUTABLE%', 'batches cannot be updated');
select throws_like($$delete from public.import_batches$$, '%LEDGER_IMMUTABLE%', 'or deleted');

-- Read-only while account deletion is pending ------------------------------------------------------------------------------------------------
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
set local role authenticated;
select public.request_account_deletion();
select throws_like($$select public.import_csv_batch('80000000-0000-0000-0000-000000000001','b1000000-0000-0000-0000-000000000009','later.csv',repeat('7',64),'[{"row":2,"date":"2026-11-02","amount":10,"type":"income","description":"new"}]'::jsonb)$$, '%ACCOUNT_DELETION_PENDING%', 'importing is blocked while deletion is pending');
select throws_like($$select public.import_csv_batch('80000000-0000-0000-0000-000000000002','b1000000-0000-0000-0000-000000000009','nov.csv',repeat('a',64),'[{"row":2,"date":"2026-11-01","amount":50000,"type":"income","description":"Salary"}]'::jsonb)$$, '%ACCOUNT_DELETION_PENDING%', 'even a file of only duplicates cannot record a batch');
select is((select (public.import_csv_batch('80000000-0000-0000-0000-000000000003','b1000000-0000-0000-0000-000000000009','dry.csv',repeat('6',64),'[{"row":2,"date":"2026-11-02","amount":10,"type":"income","description":"new"}]'::jsonb, false, true) ->> 'imported')::int), 1::int, 'a dry run (read-only) still works');
select is((select count(*) from public.import_batches), 1::bigint, 'and no batch was added for B while pending');

select * from finish();
rollback;
