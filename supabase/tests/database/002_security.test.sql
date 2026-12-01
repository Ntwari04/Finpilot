-- pgTAP: security boundaries (RLS, grants, immutability, trusted source, isolation).
-- Run with `supabase test db`.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
-- pgTAP keeps its results in temp tables; let the roles we switch to write them.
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

-- Structural checks (as postgres) -------------------------------------------
select is(
  (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity),
  0::bigint, 'every public table has RLS enabled');

select is(
  (select count(*) from information_schema.role_table_grants
    where table_schema = 'public' and grantee = 'anon'),
  0::bigint, 'anon has no grants on any public table or view');

select is(
  (select count(*) from information_schema.role_table_grants
    where table_schema = 'public' and grantee = 'authenticated'
      and privilege_type in ('TRUNCATE','TRIGGER','REFERENCES')),
  0::bigint, 'authenticated has no TRUNCATE, TRIGGER or REFERENCES on public tables');

select is(
  (select count(*) from information_schema.role_table_grants
    where table_schema = 'public' and grantee = 'authenticated'
      and privilege_type in ('INSERT','UPDATE','DELETE')
      and table_name in ('transactions','transaction_transfers','reconciliation_runs','audit_logs','operation_log')),
  0::bigint, 'authenticated cannot write ledger, audit or operation tables');

select is(
  (select count(*) from information_schema.role_table_grants
    where table_schema = 'public' and grantee = 'authenticated' and table_name = 'operation_log'),
  0::bigint, 'authenticated has no access to operation_log');

select is(
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.prokind = 'f'
      and has_function_privilege('anon', p.oid, 'EXECUTE')),
  0::bigint, 'anon cannot execute any public function');

select is(
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.prosecdef and not exists (
      select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%')),
  0::bigint, 'every SECURITY DEFINER function pins search_path');

select ok((select count(*) from public.categories where is_system) > 0, 'system categories are seeded');

-- User A ---------------------------------------------------------------------
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;

insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Bank', 'bank', 100000),
  ('a2000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-000000000001', 'Cash', 'cash', 0);
select public.post_transaction('10000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',5000,'income','pay',now());
select public.create_account_transfer('20000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002',1000,'move',now());
insert into public.categories (id, user_id, name, category_type) values ('c0000000-0000-0000-0000-000000000001','aaaaaaaa-0000-0000-0000-000000000001','Mine','expense');
select public.post_transaction('70000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'expense','cat',now(),'c0000000-0000-0000-0000-000000000001');

-- Account core fields are immutable for clients
select throws_like($$update public.financial_accounts set opening_balance = 999999 where id = 'a1000000-0000-0000-0000-000000000001'$$, '%permission denied%', 'client cannot rewrite opening_balance');
select throws_like($$update public.financial_accounts set account_type = 'cash' where id = 'a1000000-0000-0000-0000-000000000001'$$, '%permission denied%', 'client cannot change account_type');
select throws_like($$update public.financial_accounts set currency = 'RWF' where id = 'a1000000-0000-0000-0000-000000000001'$$, '%permission denied%', 'client cannot update currency');
select throws_like($$update public.financial_accounts set user_id = 'bbbbbbbb-0000-0000-0000-000000000002' where id = 'a1000000-0000-0000-0000-000000000001'$$, '%permission denied%', 'client cannot hand an account to another user');
select lives_ok($$update public.financial_accounts set name = 'Main bank', is_active = true where id = 'a1000000-0000-0000-0000-000000000001'$$, 'client may rename an account');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 103999::bigint, 'balance unaffected by attempted rewrites');
select throws_like($$insert into public.financial_accounts (user_id, name, account_type, currency) values ('bbbbbbbb-0000-0000-0000-000000000002','Steal','cash','RWF')$$, '%row-level security%', 'client cannot create an account for another user');
select throws_like($$insert into public.financial_accounts (user_id, name, account_type, currency) values ('aaaaaaaa-0000-0000-0000-000000000001','USD','cash','USD')$$, '%check constraint%', 'only RWF accounts are allowed');

-- Trusted source: client RPC is manual-only
select throws_like($$select public.post_transaction('60000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'income','x',now(),null,'provider','abc')$$, '%SOURCE_NOT_ALLOWED%', 'client cannot claim provider source');
select throws_like($$select public.post_transaction('60000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',1,'income','x',now(),null,'csv','abc')$$, '%SOURCE_NOT_ALLOWED%', 'client cannot claim csv source');
select throws_like($$select public.post_transaction('60000000-0000-0000-0000-000000000003','a1000000-0000-0000-0000-000000000001',1,'income','x',now(),null,'system','abc')$$, '%SOURCE_NOT_ALLOWED%', 'client cannot claim system source');

-- Category integrity
select throws_like($$delete from public.categories where id = 'c0000000-0000-0000-0000-000000000001'$$, '%violates foreign key%', 'a used category cannot be deleted');
select throws_like($$select public.post_transaction('70000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',1,'expense','cat',now(),gen_random_uuid())$$, '%CATEGORY_NOT_FOUND%', 'unknown category rejected');
select throws_like($$select public.post_transaction('70000000-0000-0000-0000-000000000003','a1000000-0000-0000-0000-000000000001',1,'income','cat',now(),'c0000000-0000-0000-0000-000000000001')$$, '%CATEGORY_TYPE_MISMATCH%', 'expense category cannot tag income');
select throws_like($$insert into public.categories (user_id, name, category_type, is_system) values (null,'Hack','expense',true)$$, '%row-level security%', 'client cannot create system categories');
select ok((select count(*) from public.categories where is_system) > 0, 'users can read system categories');
select lives_ok($$delete from public.categories where is_system$$, 'deleting system categories is a silent no-op under RLS');

-- Duplicate external references
select lives_ok($$select public.post_transaction('80000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',5,'income','ref',now(),null,'manual','REF-1')$$, 'first posting with a reference succeeds');
select throws_like($$select public.post_transaction('80000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',5,'income','ref',now(),null,'manual','REF-1')$$, '%DUPLICATE_SOURCE_REFERENCE%', 'same source_reference cannot post twice');

-- Direct ledger writes and protected tables
select throws_like($$insert into public.transactions (user_id,account_id,amount,transaction_type,transaction_date,source,idempotency_key) values ('aaaaaaaa-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',1,'income',now(),'manual','x')$$, '%permission denied%', 'client cannot insert transactions');
select throws_like($$update public.transactions set amount = 1$$, '%permission denied%', 'client cannot update transactions');
select throws_like($$delete from public.transactions$$, '%permission denied%', 'client cannot delete transactions');
select throws_like($$delete from public.audit_logs$$, '%permission denied%', 'client cannot delete audit logs');
select throws_like($$truncate public.transactions$$, '%permission denied%', 'client cannot truncate the ledger');
select throws_like($$truncate public.audit_logs$$, '%permission denied%', 'client cannot truncate audit logs');
select throws_like($$truncate public.financial_accounts cascade$$, '%permission denied%', 'client cannot truncate accounts');
select throws_like($$insert into public.audit_logs (user_id, actor_type, action, entity_type) values ('aaaaaaaa-0000-0000-0000-000000000001','user','forged','x')$$, '%permission denied%', 'client cannot forge audit logs');
select throws_like($$insert into public.reconciliation_runs (user_id, account_id, operation_id, source, calculated_balance, observed_balance, difference, status) values ('aaaaaaaa-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',gen_random_uuid(),'user_verified',0,0,0,'reconciled')$$, '%permission denied%', 'client cannot write reconciliation runs');
select throws_like($$select * from public.operation_log$$, '%permission denied%', 'client cannot read operation_log');
select throws_like($$update public.profiles set currency = 'USD'$$, '%permission denied%', 'client cannot change profile currency');
select lives_ok($$update public.profiles set full_name = 'A', timezone = 'Africa/Kigali'$$, 'client can edit own profile fields');
select throws_like($$update public.categories set category_type = 'income' where id = 'c0000000-0000-0000-0000-000000000001'$$, '%permission denied%', 'client cannot change a category type after use');

-- Account balances view respects RLS
select is((select count(*) from public.account_balances), 2::bigint, 'user A sees own balances in the view');
select is((select current_balance::bigint from public.account_balances where account_id = 'a1000000-0000-0000-0000-000000000001'), public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 'view matches get_account_balance');

-- Give A a reconciliation run so isolation and immutability checks below have real rows to protect.
select lives_ok($$select public.reconcile_account('40000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',104000,'user_verified',null,(select public.get_account_balance('a1000000-0000-0000-0000-000000000001')))$$, 'A reconciles an account');

-- User B: isolation -----------------------------------------------------------
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);

select is((select count(*) from public.transactions), 0::bigint, 'B cannot read A transactions');
select is((select count(*) from public.financial_accounts), 0::bigint, 'B cannot read A accounts');
select is((select count(*) from public.transaction_transfers), 0::bigint, 'B cannot read A transfers');
select is((select count(*) from public.audit_logs), 0::bigint, 'B cannot read A audit logs');
select is((select count(*) from public.reconciliation_runs), 0::bigint, 'B cannot read A reconciliation runs');
select is((select count(*) from public.account_balances), 0::bigint, 'B cannot read A balances via the view');
select is((select count(*) from public.categories where user_id is not null), 0::bigint, 'B cannot read A custom categories');
select is((select count(*) from public.profiles), 1::bigint, 'B sees only own profile');
select lives_ok($$update public.financial_accounts set name = 'pwned' where id = 'a1000000-0000-0000-0000-000000000001'$$, 'B update of A account is a silent no-op under RLS');
select throws_like($$select public.get_account_balance('a1000000-0000-0000-0000-000000000001')$$, '%ACCOUNT_NOT_FOUND_OR_NOT_OWNED%', 'B cannot read A balance');
select throws_like($$select public.post_transaction('a0000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',5,'income','x',now())$$, '%ACCOUNT_NOT_FOUND_OR_NOT_OWNED%', 'B cannot post to A account');
select throws_like($$select public.create_account_transfer('a0000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002',5,'x',now())$$, '%ACCOUNT_NOT_FOUND_OR_NOT_OWNED%', 'B cannot transfer between A accounts');
select throws_like($$select public.reconcile_account('a0000000-0000-0000-0000-000000000004','a1000000-0000-0000-0000-000000000001',1,'user_verified',null,0)$$, '%ACCOUNT_NOT_FOUND_OR_NOT_OWNED%', 'B cannot reconcile A account');
select throws_like($$select public.reverse_transaction('a0000000-0000-0000-0000-000000000003',(select '00000000-0000-0000-0000-000000000000'::uuid),'reason here')$$, '%TRANSACTION_NOT_FOUND%', 'B cannot reverse unknown or foreign transactions');

-- B's own accounts cannot receive A's transfer legs
insert into public.financial_accounts (id, user_id, name, account_type) values ('b1000000-0000-0000-0000-000000000009','bbbbbbbb-0000-0000-0000-000000000002','B cash','cash');
select throws_like($$select public.create_account_transfer('a0000000-0000-0000-0000-000000000005','b1000000-0000-0000-0000-000000000009','a1000000-0000-0000-0000-000000000001',5,'x',now())$$, '%ACCOUNT_NOT_FOUND_OR_NOT_OWNED%', 'transfer cannot cross users');
-- Operation ids are namespaced per user
select lives_ok($$select public.post_transaction('10000000-0000-0000-0000-000000000001','b1000000-0000-0000-0000-000000000009',7,'income','same op id as A',now())$$, 'B may reuse an operation id A used');
select is((select count(*) from public.transactions), 1::bigint, 'B sees only own transaction');

-- Anonymous -------------------------------------------------------------------
select set_config('request.jwt.claim.sub', '', true);
select set_config('request.jwt.claims', '', true);
reset role;
set local role anon;
select throws_like($$select * from public.transactions$$, '%permission denied%', 'anon cannot read transactions');
select throws_like($$select * from public.financial_accounts$$, '%permission denied%', 'anon cannot read accounts');
select throws_like($$select public.get_account_balance('a1000000-0000-0000-0000-000000000001')$$, '%permission denied for function%', 'anon cannot execute get_account_balance');
select throws_like($$select public.post_transaction(gen_random_uuid(),gen_random_uuid(),1,'income','x',now())$$, '%permission denied for function%', 'anon cannot execute post_transaction');
select throws_like($$select public.reconcile_account(gen_random_uuid(),gen_random_uuid(),1,'user_verified',null,0)$$, '%permission denied for function%', 'anon cannot execute reconcile_account');

-- Authenticated without a sub claim ------------------------------------------
reset role;
set local role authenticated;
select throws_like($$select public.get_account_balance('a1000000-0000-0000-0000-000000000001')$$, '%AUTHENTICATION_REQUIRED%', 'missing identity is rejected by RPCs');

-- Append-only, even for the table owner ----------------------------------------
reset role;
select throws_like($$update public.transactions set description = 'tamper'$$, '%LEDGER_IMMUTABLE%', 'owner cannot update transactions');
select throws_like($$delete from public.transactions$$, '%LEDGER_IMMUTABLE%', 'owner cannot delete transactions');
select throws_like($$update public.audit_logs set action = 'x'$$, '%LEDGER_IMMUTABLE%', 'owner cannot update audit logs');
select throws_like($$delete from public.audit_logs$$, '%LEDGER_IMMUTABLE%', 'owner cannot delete audit logs');
select throws_like($$delete from public.transaction_transfers$$, '%LEDGER_IMMUTABLE%', 'owner cannot delete transfers');
select throws_like($$update public.reconciliation_runs set status = 'failed'$$, '%LEDGER_IMMUTABLE%', 'owner cannot update reconciliation runs');
select throws_like($$update public.financial_accounts set opening_balance = 1$$, '%ACCOUNT_CORE_FIELDS_IMMUTABLE%', 'owner cannot change opening_balance');

-- Attempts by B and by A on system data had no effect -------------------------
select is((select name from public.financial_accounts where id = 'a1000000-0000-0000-0000-000000000001'), 'Main bank', 'A account name untouched by B');
select ok((select count(*) from public.categories where is_system) > 0, 'system categories survive client delete attempts');

-- User deletion cascades -------------------------------------------------------
select is((select count(*) from public.profiles where id in ('aaaaaaaa-0000-0000-0000-000000000001'::uuid, 'bbbbbbbb-0000-0000-0000-000000000002'::uuid)), 2::bigint, 'profiles were created by the auth trigger');
delete from auth.users where id = 'aaaaaaaa-0000-0000-0000-000000000001';
select is((select count(*) from public.transactions where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 0::bigint, 'deleting a user cascades through append-only tables');
select is((select count(*) from public.operation_log where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 0::bigint, 'deleting a user clears operation_log');

select * from finish();
rollback;
