-- pgTAP: ledger_entries view. Its signed amounts must always agree with get_account_balance.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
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
  ('a2000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-000000000001', 'Cash', 'cash', 500);

-- One of every entry type
select public.post_transaction('10000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',50000,'income','pay',now());
select public.post_transaction('10000000-0000-0000-0000-000000000002','a1000000-0000-0000-0000-000000000001',20000,'expense','food',now());
select public.post_transaction('10000000-0000-0000-0000-000000000003','a1000000-0000-0000-0000-000000000001',300,'fee','fee',now());
select public.post_transaction('10000000-0000-0000-0000-000000000004','a1000000-0000-0000-0000-000000000001',100,'refund','refund',now());
select public.post_transaction('10000000-0000-0000-0000-000000000005','a1000000-0000-0000-0000-000000000001',50,'interest','interest',now());
select public.create_account_transfer('20000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001','a2000000-0000-0000-0000-000000000002',1000,'move',now());
select public.reverse_transaction('30000000-0000-0000-0000-000000000001',(select id from public.transactions where idempotency_key='10000000-0000-0000-0000-000000000002'),'mistake');
select public.reverse_transaction('30000000-0000-0000-0000-000000000002',(select id from public.transactions where idempotency_key='10000000-0000-0000-0000-000000000001'),'duplicate pay');
select public.reconcile_account('40000000-0000-0000-0000-000000000001','a1000000-0000-0000-0000-000000000001',98000,'user_verified',null,98850);

-- Consistency with the balance function (the property that matters) ------------------
select is(
  (select a.opening_balance + coalesce(sum(e.signed_amount), 0) from public.financial_accounts a left join public.ledger_entries e on e.account_id = a.id where a.id = 'a1000000-0000-0000-0000-000000000001' group by a.opening_balance)::bigint,
  public.get_account_balance('a1000000-0000-0000-0000-000000000001'),
  'bank: opening + sum(signed_amount) equals get_account_balance');
select is(
  (select a.opening_balance + coalesce(sum(e.signed_amount), 0) from public.financial_accounts a left join public.ledger_entries e on e.account_id = a.id where a.id = 'a2000000-0000-0000-0000-000000000002' group by a.opening_balance)::bigint,
  public.get_account_balance('a2000000-0000-0000-0000-000000000002'),
  'cash: opening + sum(signed_amount) equals get_account_balance');
select is(public.get_account_balance('a1000000-0000-0000-0000-000000000001'), 98000::bigint, 'bank ends at the reconciled balance');
select is(public.get_account_balance('a2000000-0000-0000-0000-000000000002'), 1500::bigint, 'cash ends at opening plus the transfer');

-- Signs per type ----------------------------------------------------------------------
select is((select signed_amount from public.ledger_entries where transaction_type = 'income'), 50000::bigint, 'income is positive');
select is((select signed_amount from public.ledger_entries where transaction_type = 'expense'), -20000::bigint, 'expense is negative');
select is((select signed_amount from public.ledger_entries where transaction_type = 'fee'), -300::bigint, 'fee is negative');
select is((select signed_amount from public.ledger_entries where transaction_type = 'refund'), 100::bigint, 'refund is positive');
select is((select signed_amount from public.ledger_entries where transaction_type = 'interest'), 50::bigint, 'interest is positive');
select is((select signed_amount from public.ledger_entries where transaction_type = 'transfer_out'), -1000::bigint, 'transfer out is negative');
select is((select signed_amount from public.ledger_entries where transaction_type = 'transfer_in'), 1000::bigint, 'transfer in is positive');
select is((select signed_amount from public.ledger_entries where reversal_of_id = (select id from public.transactions where idempotency_key='10000000-0000-0000-0000-000000000002')), 20000::bigint, 'reversal of an expense is positive');
select is((select signed_amount from public.ledger_entries where reversal_of_id = (select id from public.transactions where idempotency_key='10000000-0000-0000-0000-000000000001')), -50000::bigint, 'reversal of income is negative');
select is((select signed_amount from public.ledger_entries where transaction_type = 'reconciliation_adjustment'), -850::bigint, 'downward reconciliation adjustment is negative');
select is((select amount from public.ledger_entries where transaction_type = 'reconciliation_adjustment'), 850::bigint, 'amount stays a positive magnitude');

-- Reversal flags ------------------------------------------------------------------------
select is((select is_reversed from public.ledger_entries where transaction_type = 'expense'), true, 'reversed expense is flagged');
select is((select is_reversed from public.ledger_entries where transaction_type = 'income'), true, 'reversed income is flagged');
select is((select is_reversed from public.ledger_entries where transaction_type = 'fee'), false, 'untouched entry is not flagged');
select is((select count(*) from public.ledger_entries where transaction_type = 'reversal' and is_reversed), 0::bigint, 'reversal entries are never flagged as reversed');

-- Transfers ----------------------------------------------------------------------------------
select is((select counterpart_account_id from public.ledger_entries where transaction_type = 'transfer_out'), 'a2000000-0000-0000-0000-000000000002'::uuid, 'transfer out points at the destination account');
select is((select counterpart_account_id from public.ledger_entries where transaction_type = 'transfer_in'), 'a1000000-0000-0000-0000-000000000001'::uuid, 'transfer in points at the source account');
select is((select count(distinct transfer_id) from public.ledger_entries where transaction_type in ('transfer_in', 'transfer_out')), 1::bigint, 'both legs share one transfer id');
select is((select count(*) from public.ledger_entries where transaction_type not in ('transfer_in', 'transfer_out') and (transfer_id is not null or counterpart_account_id is not null)), 0::bigint, 'non-transfers have no counterpart');
select is((select count(*) from public.ledger_entries), (select count(*) from public.transactions), 'one row per posted transaction (joins do not duplicate)');

-- Isolation and privileges ---------------------------------------------------------------------
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
select is((select count(*) from public.ledger_entries), 0::bigint, 'B sees none of A entries');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
select throws_like($$insert into public.ledger_entries (id) values (gen_random_uuid())$$, '%ledger_entries%', 'clients cannot insert through the view (it is read-only)');
select throws_like($$update public.ledger_entries set description = 'x'$$, '%ledger_entries%', 'clients cannot update through the view (it is read-only)');

reset role;
set local role anon;
select throws_like($$select * from public.ledger_entries$$, '%permission denied%', 'anon cannot read the view');

select * from finish();
rollback;
