-- pgTAP: release-blocking security checks that read the catalog, so a new table or function cannot slip through.
--  * every table has row level security; signed-out callers can touch nothing
--  * every SECURITY DEFINER function pins its search_path
--  * exactly the intended functions are callable by signed-in users (a new one must be added here on purpose)
--  * signed-in users can write only the tables and columns intended
--  * a second user can read none of the first user's rows in any table (tested across every readable table)
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- ======================================================================================================
-- Catalog checks
-- ======================================================================================================
select is((select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity), 0::bigint, 'every public table has row level security');
select is((select count(*) from information_schema.role_table_grants where table_schema = 'public' and grantee = 'anon'), 0::bigint, 'signed-out callers have no table privileges');
select is((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.prokind = 'f' and has_function_privilege('anon', p.oid, 'execute')), 0::bigint, 'signed-out callers can run no function');
select is((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.prokind = 'f'
              and exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0 and a.privilege_type = 'EXECUTE')), 0::bigint, 'no function is open to PUBLIC');
select is((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.prosecdef
              and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%')), 0::bigint, 'every SECURITY DEFINER function pins its search_path');
select is((select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'public' and c.relkind = 'v'
              and not coalesce(c.reloptions, '{}') @> array['security_invoker=true']), 0::bigint, 'every view runs with the caller''s rights');
select is((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and pg_get_function_result(p.oid) = 'trigger'
              and has_function_privilege('authenticated', p.oid, 'execute')), 0::bigint, 'no trigger function is callable by signed-in users');
select is((select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'storage' and c.relkind = 'r' and not c.relrowsecurity), 0::bigint, 'storage tables have row level security');
select is((select count(*) from pg_policies where schemaname = 'storage'), 0::bigint, 'and no storage policy opens them (the app uses no file storage)');

-- The functions signed-in users can run. Adding a function means adding it here, on purpose.
select is(
  (select array_agg(p.proname::text order by p.proname) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.prokind = 'f' and has_function_privilege('authenticated', p.oid, 'execute')),
  array[
    'add_goal_contribution','cancel_account_deletion','confirm_detected_transaction','create_account_transfer','create_debt','create_message_key','create_recurring_item',
    'create_savings_goal','decide_ai_suggestion','dismiss_detected_transaction','generate_my_notifications','get_account_balance','get_ai_suggestions',
    'get_budget_status','get_debt_payments','get_debts','get_detected_transactions','get_goal_contributions','get_linkable_transfers','get_message_balance_check','get_message_key_status',
    'get_month_report','get_month_schedule','get_monthly_trend','get_notification_preferences','get_notifications',
    'get_recurring_overview','get_report_transactions','get_savings_goals','get_weekly_review','import_csv_batch',
    'mark_all_notifications_read','mark_notification_read','post_transaction','preview_reconciliation','reconcile_account',
    'record_debt_payment','record_recurring_payment','register_device_token','request_account_deletion','reverse_transaction','reverse_transfer',
    'revoke_message_key',
    'set_budget_allocation','set_budget_mode','set_debt_archived','set_goal_archived','set_message_auto_add','set_notification_preferences',
    'set_occurrence_skipped','set_recurring_status','set_transaction_category','submit_detected_transaction','suggest_categories','unregister_device_token','update_account','update_debt',
    'update_recurring_item','update_savings_goal'
  ]::text[],
  'exactly the intended functions are callable by signed-in users');

-- Direct writes: only these tables and columns.
select is(
  (select jsonb_object_agg(table_name, privs) from (
      select table_name, string_agg(privilege_type, ',' order by privilege_type) as privs
        from information_schema.role_table_grants
       where table_schema = 'public' and grantee = 'authenticated' and privilege_type <> 'SELECT'
       group by table_name) x),
  '{"categories": "DELETE,INSERT", "financial_accounts": "INSERT"}'::jsonb,
  'signed-in users can directly write only categories and new accounts at table level');
select is(
  (select jsonb_object_agg(table_name, cols) from (
      select table_name, string_agg(column_name, ',' order by column_name) as cols
        from information_schema.column_privileges
       where table_schema = 'public' and grantee = 'authenticated' and privilege_type = 'UPDATE'
       group by table_name) x),
  '{"categories": "name", "financial_accounts": "is_active,name,provider", "profiles": "full_name,onboarding_completed,timezone"}'::jsonb,
  'and can edit only these columns (never balances, deletion dates or ownership)');

-- Policies: reads are always limited to the owner; the only writes are on categories and accounts.
select is((select count(*) from pg_policies where schemaname = 'public' and cmd = 'SELECT' and tablename <> 'categories'
            and qual not like '%auth.uid()%'), 0::bigint, 'every read policy is tied to the signed-in user');
select is((select array_agg(tablename || '.' || cmd order by tablename, cmd) from pg_policies
            where schemaname = 'public' and cmd <> 'SELECT'),
          array['categories.DELETE','categories.INSERT','categories.UPDATE','financial_accounts.INSERT','financial_accounts.UPDATE','profiles.UPDATE']::text[],
          'write policies exist only where writes are allowed');

-- ======================================================================================================
-- A second person can read nothing of the first person's, in any table
-- ======================================================================================================
insert into auth.users (id) values
  ('aaaaaaaa-0000-0000-0000-000000000001'),
  ('bbbbbbbb-0000-0000-0000-000000000002');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;

insert into public.financial_accounts (id, user_id, name, account_type, opening_balance) values
  ('a1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'Bank', 'bank', 1000000),
  ('a2000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-000000000001', 'Cash', 'cash', 0);
insert into public.categories (user_id, name, category_type) values ('aaaaaaaa-0000-0000-0000-000000000001', 'Mine only', 'expense');

-- Person A uses every feature once.
select public.post_transaction('10000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',200000,'income','Salary',now());
select public.post_transaction('10000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',3000,'expense','Market',now(),(select id from public.categories where is_system and name = 'Food'));
select public.post_transaction('10000000-0000-0000-0000-000000000003','a1000000-0000-0000-0000-000000000001',3000,'expense','Market',now(),(select id from public.categories where is_system and name = 'Food'));
select public.post_transaction('10000000-0000-0000-0000-000000000004','a1000000-0000-0000-0000-000000000001',3000,'expense','Market',now());
select public.create_account_transfer('20000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002',5000,'to cash',now());
select public.suggest_categories();
reset role;
update public.feature_flags set enabled = true where name = 'sms_detection';
set local role authenticated;
select public.submit_detected_transaction(4000,'out','Market',now(),'audit-fingerprint-1');
select public.set_transaction_category((select id from public.transactions where description = 'Market' and category_id is null limit 1), (select id from public.categories where is_system and name = 'Transport'));
select public.reconcile_account('50000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',
  public.get_account_balance('a1000000-0000-0000-0000-000000000001') + 1000, 'user_verified', null,
  public.get_account_balance('a1000000-0000-0000-0000-000000000001'));
select public.import_csv_batch('60000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002','nov.csv',repeat('a',64),
  '[{"row":2,"date":"2026-11-01","amount":5000,"type":"income","description":"Gift"}]'::jsonb);
select public.set_budget_allocation(date_trunc('month', now())::date, (select id from public.categories where is_system and name = 'Food'), 1000);
select public.create_recurring_item('bill','Rent',80000,'monthly',current_date + 2,'a1000000-0000-0000-0000-000000000001');
select public.generate_my_notifications();
select public.record_recurring_payment('90000000-0000-0000-0000-000000000001',(select id from public.recurring_occurrences limit 1),'a1000000-0000-0000-0000-000000000001',80000,now());
select public.set_notification_preferences(true,true,true,3,false,time '21:00',time '07:00');
select public.create_savings_goal('Phone', 300000);
select public.add_goal_contribution('70000000-0000-0000-0000-000000000001',(select id from public.savings_goals limit 1),'contribution',1000,current_date);
select public.create_debt('Loan','Bank',500000,50000,5);
select public.record_debt_payment('80000000-0000-0000-0000-000000000001',(select id from public.debts limit 1),'a1000000-0000-0000-0000-000000000001',10000,0,0,current_date);
select public.register_device_token('token-isolation-aaaaaaaaaaaa', 'android');
select public.request_account_deletion();

-- Count each table as person A, then as person B (via the catalog, so a new table is covered automatically).
reset role;
create temp table seen (tbl text, as_a bigint, as_b bigint);
do $$
declare t text; n bigint; k text;
begin
  for t in select c.relname from pg_class c join pg_namespace ns on ns.oid = c.relnamespace
            where ns.nspname = 'public' and c.relkind = 'r' order by 1 loop
    k := case t when 'profiles' then 'id' else 'user_id' end;
    insert into seen values (t, null, null);
    if not has_table_privilege('authenticated', 'public.' || quote_ident(t), 'select') then
      update seen set as_a = -1, as_b = -1 where tbl = t;
      continue;
    end if;
    perform set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
    set local role authenticated;
    execute format('select count(*) from public.%I %s', t, case when t = 'categories' then 'where user_id is not null' else '' end) into n;
    reset role;
    update seen set as_a = n where tbl = t;
    perform set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
    set local role authenticated;
    execute format('select count(*) from public.%I %s', t, case when t = 'categories' then 'where user_id is not null' else '' end) into n;
    reset role;
    update seen set as_b = n where tbl = t;
  end loop;
end $$;

select is((select count(*) from seen), 29::bigint, 'every table was examined');
select is((select array_agg(tbl order by tbl) from seen where coalesce(as_a, 0) = 0), null::text[], 'person A has rows in every table (so the test proves something)');
select is((select array_agg(tbl order by tbl) from seen where as_b > 0 and tbl <> 'profiles'), null::text[], 'person B sees none of A''s rows in any table');
select is((select array_agg(tbl order by tbl) from seen where as_a = -1), array['account_deletion_log','device_tokens','feature_flags','message_auto_add','message_keys','operation_log','push_deliveries']::text[], 'only these are closed to clients entirely (service only; tokens are reached through functions)');
select is((select as_b from seen where tbl = 'profiles'), 1::bigint, 'person B sees only their own profile');

select * from finish();
rollback;
