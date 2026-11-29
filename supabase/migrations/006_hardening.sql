-- FinPilot: hardening of the ledger foundation.
-- Fixes (see docs/SQL_REVIEW_FINDINGS.md):
--  1. opening_balance / currency / owner are immutable after account creation.
--  2. Client RPC can only post source = 'manual' (csv/provider need a server-only path).
--  3. anon has no EXECUTE on any public function.
--  4. transactions.category_id has a foreign key.
--  5. (user_id, source, source_reference) is unique.
--  6. operation_id reuse across operations / with different parameters is rejected,
--     and concurrent replays are serialised (no unique-violation leak).
--  Also: reversal locks the account; ledger rows cannot be updated or deleted;
--  input length and date bounds.

-- ---------------------------------------------------------------------------
-- 1. Account core fields are immutable
-- ---------------------------------------------------------------------------
revoke update on public.financial_accounts from authenticated;
grant update (name, provider, is_active) on public.financial_accounts to authenticated;

create or replace function public.prevent_account_core_changes()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if new.id is distinct from old.id
       or new.user_id is distinct from old.user_id
       or new.opening_balance is distinct from old.opening_balance
       or new.currency is distinct from old.currency
       or new.account_type is distinct from old.account_type then
        raise exception 'ACCOUNT_CORE_FIELDS_IMMUTABLE' using errcode = '42501';
    end if;
    return new;
end;
$$;

drop trigger if exists financial_accounts_immutable_core on public.financial_accounts;
create trigger financial_accounts_immutable_core
before update on public.financial_accounts
for each row execute function public.prevent_account_core_changes();

-- ---------------------------------------------------------------------------
-- 4. Category foreign key (NO ACTION so auth.users cascades still work)
-- ---------------------------------------------------------------------------
alter table public.transactions
    add constraint transactions_category_fk
    foreign key (category_id) references public.categories(id);

-- ---------------------------------------------------------------------------
-- 5. Stable external reference uniqueness; length limits
-- ---------------------------------------------------------------------------
drop index if exists public.transactions_user_source_reference_idx;
create unique index transactions_user_source_reference_uq
on public.transactions (user_id, source, source_reference)
where source_reference is not null;

alter table public.transactions
    add constraint transactions_description_len check (description is null or length(description) <= 500),
    add constraint transactions_source_reference_len check (source_reference is null or length(source_reference) <= 200);

-- ---------------------------------------------------------------------------
-- Ledger rows are append-only for every role (including owner / service_role).
-- Cascading deletes from auth.users run at trigger depth > 1 and are allowed.
-- ---------------------------------------------------------------------------
create or replace function public.prevent_ledger_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if tg_op = 'DELETE' and pg_trigger_depth() > 1 then
        return old;
    end if;
    raise exception 'LEDGER_IMMUTABLE' using errcode = '42501';
end;
$$;

drop trigger if exists transactions_append_only on public.transactions;
create trigger transactions_append_only
before update or delete on public.transactions
for each row execute function public.prevent_ledger_mutation();

drop trigger if exists transfers_append_only on public.transaction_transfers;
create trigger transfers_append_only
before update or delete on public.transaction_transfers
for each row execute function public.prevent_ledger_mutation();

drop trigger if exists reconciliation_runs_append_only on public.reconciliation_runs;
create trigger reconciliation_runs_append_only
before update or delete on public.reconciliation_runs
for each row execute function public.prevent_ledger_mutation();

drop trigger if exists audit_logs_append_only on public.audit_logs;
create trigger audit_logs_append_only
before update or delete on public.audit_logs
for each row execute function public.prevent_ledger_mutation();

-- ---------------------------------------------------------------------------
-- 6. Operation log: one row per (user, operation_id). Written only by the RPCs.
-- ---------------------------------------------------------------------------
create table public.operation_log (
    user_id uuid not null references auth.users(id) on delete cascade,
    operation_id uuid not null,
    operation_type text not null,
    fingerprint text not null,
    result_id uuid,
    created_at timestamptz not null default now(),
    primary key (user_id, operation_id)
);

alter table public.operation_log enable row level security;
revoke all on public.operation_log from anon, authenticated;

-- ---------------------------------------------------------------------------
-- post_transaction (same signature; manual source only for the client)
-- ---------------------------------------------------------------------------
create or replace function public.post_transaction(
    p_operation_id uuid,
    p_account_id uuid,
    p_amount bigint,
    p_transaction_type text,
    p_description text,
    p_transaction_date timestamptz,
    p_category_id uuid default null,
    p_source text default 'manual',
    p_source_reference text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_account public.financial_accounts%rowtype;
    v_logged public.operation_log%rowtype;
    v_fingerprint text;
    v_inserted bigint;
    v_transaction_id uuid;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_operation_id is null then
        raise exception 'OPERATION_ID_REQUIRED' using errcode = '22023';
    end if;
    if p_amount is null or p_amount <= 0 then
        raise exception 'INVALID_AMOUNT' using errcode = '22023';
    end if;
    if p_transaction_type not in ('income', 'expense', 'refund', 'fee', 'interest') then
        raise exception 'INVALID_TRANSACTION_TYPE' using errcode = '22023';
    end if;
    -- csv / provider postings must come from trusted server-side code, not this RPC.
    if p_source is distinct from 'manual' then
        raise exception 'SOURCE_NOT_ALLOWED' using errcode = '42501';
    end if;
    if p_transaction_date is null
       or p_transaction_date < timestamptz '2000-01-01'
       or p_transaction_date > now() + interval '1 day' then
        raise exception 'INVALID_TRANSACTION_DATE' using errcode = '22023';
    end if;
    if length(coalesce(p_description, '')) > 500
       or length(coalesce(p_source_reference, '')) > 200 then
        raise exception 'INPUT_TOO_LONG' using errcode = '22001';
    end if;

    v_fingerprint := md5(jsonb_build_array(
        p_account_id, p_amount, p_transaction_type, p_description,
        p_transaction_date, p_category_id, p_source, p_source_reference)::text);

    -- Lock first so concurrent replays serialise behind the original.
    select * into v_account
      from public.financial_accounts
     where id = p_account_id and user_id = v_user_id
       for update;
    if not found then
        raise exception 'ACCOUNT_NOT_FOUND_OR_NOT_OWNED' using errcode = '42501';
    end if;

    insert into public.operation_log (user_id, operation_id, operation_type, fingerprint)
    values (v_user_id, p_operation_id, 'post_transaction', v_fingerprint)
    on conflict (user_id, operation_id) do nothing;
    get diagnostics v_inserted = row_count;

    if v_inserted = 0 then
        select * into v_logged from public.operation_log
         where user_id = v_user_id and operation_id = p_operation_id;
        if v_logged.operation_type <> 'post_transaction'
           or v_logged.fingerprint <> v_fingerprint then
            raise exception 'IDEMPOTENCY_KEY_REUSED' using errcode = '22023';
        end if;
        return v_logged.result_id;
    end if;

    if not v_account.is_active then
        raise exception 'ACCOUNT_ARCHIVED' using errcode = '23514';
    end if;

    if p_source_reference is not null and exists (
        select 1 from public.transactions
         where user_id = v_user_id and source = p_source
           and source_reference = p_source_reference
    ) then
        raise exception 'DUPLICATE_SOURCE_REFERENCE' using errcode = '23505';
    end if;

    insert into public.transactions (
        user_id, account_id, category_id, amount, currency,
        transaction_type, status, description, transaction_date,
        source, source_reference, idempotency_key
    )
    values (
        v_user_id, p_account_id, p_category_id, p_amount, 'RWF',
        p_transaction_type, 'posted', p_description, p_transaction_date,
        p_source, p_source_reference, p_operation_id::text
    )
    returning id into v_transaction_id;

    update public.operation_log set result_id = v_transaction_id
     where user_id = v_user_id and operation_id = p_operation_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (
        v_user_id, 'user', 'transaction.posted', 'transaction', v_transaction_id,
        jsonb_build_object(
            'account_id', p_account_id, 'amount', p_amount,
            'transaction_type', p_transaction_type, 'source', p_source)
    );

    return v_transaction_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- create_account_transfer
-- ---------------------------------------------------------------------------
create or replace function public.create_account_transfer(
    p_operation_id uuid,
    p_from_account_id uuid,
    p_to_account_id uuid,
    p_amount bigint,
    p_description text,
    p_transaction_date timestamptz
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_from public.financial_accounts%rowtype;
    v_to public.financial_accounts%rowtype;
    v_logged public.operation_log%rowtype;
    v_fingerprint text;
    v_inserted bigint;
    v_out_id uuid;
    v_in_id uuid;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_operation_id is null or p_amount is null or p_amount <= 0 then
        raise exception 'INVALID_TRANSFER_ARGUMENTS' using errcode = '22023';
    end if;
    if p_from_account_id is null or p_to_account_id is null
       or p_from_account_id = p_to_account_id then
        raise exception 'TRANSFER_ACCOUNTS_MUST_DIFFER' using errcode = '22023';
    end if;
    if p_transaction_date is null
       or p_transaction_date < timestamptz '2000-01-01'
       or p_transaction_date > now() + interval '1 day' then
        raise exception 'INVALID_TRANSACTION_DATE' using errcode = '22023';
    end if;
    if length(coalesce(p_description, '')) > 500 then
        raise exception 'INPUT_TOO_LONG' using errcode = '22001';
    end if;

    v_fingerprint := md5(jsonb_build_array(
        p_from_account_id, p_to_account_id, p_amount, p_description, p_transaction_date)::text);

    -- Lock both accounts in stable UUID order.
    perform 1 from public.financial_accounts
     where user_id = v_user_id and id in (p_from_account_id, p_to_account_id)
     order by id
       for update;

    select * into v_from from public.financial_accounts
     where id = p_from_account_id and user_id = v_user_id;
    select * into v_to from public.financial_accounts
     where id = p_to_account_id and user_id = v_user_id;

    if v_from.id is null or v_to.id is null then
        raise exception 'ACCOUNT_NOT_FOUND_OR_NOT_OWNED' using errcode = '42501';
    end if;

    insert into public.operation_log (user_id, operation_id, operation_type, fingerprint)
    values (v_user_id, p_operation_id, 'create_account_transfer', v_fingerprint)
    on conflict (user_id, operation_id) do nothing;
    get diagnostics v_inserted = row_count;

    if v_inserted = 0 then
        select * into v_logged from public.operation_log
         where user_id = v_user_id and operation_id = p_operation_id;
        if v_logged.operation_type <> 'create_account_transfer'
           or v_logged.fingerprint <> v_fingerprint then
            raise exception 'IDEMPOTENCY_KEY_REUSED' using errcode = '22023';
        end if;
        return v_logged.result_id;
    end if;

    if not v_from.is_active or not v_to.is_active then
        raise exception 'ACCOUNT_ARCHIVED' using errcode = '23514';
    end if;
    if v_from.currency <> v_to.currency then
        raise exception 'CURRENCY_MISMATCH' using errcode = '23514';
    end if;

    insert into public.transactions (
        user_id, account_id, amount, currency, transaction_type,
        status, description, transaction_date, source, idempotency_key)
    values (
        v_user_id, p_from_account_id, p_amount, v_from.currency,
        'transfer_out', 'posted', p_description, p_transaction_date,
        'system', p_operation_id::text || ':out')
    returning id into v_out_id;

    insert into public.transactions (
        user_id, account_id, amount, currency, transaction_type,
        status, description, transaction_date, source, idempotency_key)
    values (
        v_user_id, p_to_account_id, p_amount, v_to.currency,
        'transfer_in', 'posted', p_description, p_transaction_date,
        'system', p_operation_id::text || ':in')
    returning id into v_in_id;

    insert into public.transaction_transfers (
        id, user_id, outgoing_transaction_id, incoming_transaction_id)
    values (p_operation_id, v_user_id, v_out_id, v_in_id);

    update public.operation_log set result_id = p_operation_id
     where user_id = v_user_id and operation_id = p_operation_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (
        v_user_id, 'user', 'transfer.created', 'transaction_transfer', p_operation_id,
        jsonb_build_object(
            'from_account_id', p_from_account_id,
            'to_account_id', p_to_account_id,
            'amount', p_amount)
    );

    return p_operation_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- reverse_transaction (now locks the account, like posting and reconciliation)
-- ---------------------------------------------------------------------------
create or replace function public.reverse_transaction(
    p_operation_id uuid,
    p_transaction_id uuid,
    p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_account_id uuid;
    v_original public.transactions%rowtype;
    v_logged public.operation_log%rowtype;
    v_fingerprint text;
    v_inserted bigint;
    v_reversal_id uuid;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_operation_id is null or length(trim(coalesce(p_reason, ''))) < 3 then
        raise exception 'REVERSAL_REASON_REQUIRED' using errcode = '22023';
    end if;
    if length(p_reason) > 200 then
        raise exception 'INPUT_TOO_LONG' using errcode = '22001';
    end if;

    v_fingerprint := md5(jsonb_build_array(p_transaction_id, p_reason)::text);

    select account_id into v_account_id from public.transactions
     where id = p_transaction_id and user_id = v_user_id;
    if not found then
        raise exception 'TRANSACTION_NOT_FOUND' using errcode = '42501';
    end if;

    -- Same serialisation point as posting and reconciliation.
    perform 1 from public.financial_accounts
     where id = v_account_id and user_id = v_user_id
       for update;

    insert into public.operation_log (user_id, operation_id, operation_type, fingerprint)
    values (v_user_id, p_operation_id, 'reverse_transaction', v_fingerprint)
    on conflict (user_id, operation_id) do nothing;
    get diagnostics v_inserted = row_count;

    if v_inserted = 0 then
        select * into v_logged from public.operation_log
         where user_id = v_user_id and operation_id = p_operation_id;
        if v_logged.operation_type <> 'reverse_transaction'
           or v_logged.fingerprint <> v_fingerprint then
            raise exception 'IDEMPOTENCY_KEY_REUSED' using errcode = '22023';
        end if;
        return v_logged.result_id;
    end if;

    select * into v_original from public.transactions
     where id = p_transaction_id and user_id = v_user_id
       for update;

    if v_original.transaction_type in ('transfer_in', 'transfer_out', 'reversal') then
        raise exception 'TRANSACTION_TYPE_CANNOT_BE_REVERSED_HERE' using errcode = '23514';
    end if;
    if exists (select 1 from public.transactions where reversal_of_id = p_transaction_id) then
        raise exception 'TRANSACTION_ALREADY_REVERSED' using errcode = '23514';
    end if;

    insert into public.transactions (
        user_id, account_id, category_id, amount, currency,
        transaction_type, status, description, transaction_date,
        source, idempotency_key, reversal_of_id)
    values (
        v_user_id, v_original.account_id, v_original.category_id,
        v_original.amount, v_original.currency,
        'reversal', 'posted',
        left('Reversal: ' || coalesce(v_original.description, '') || ' — ' || p_reason, 500),
        now(), 'system', p_operation_id::text, p_transaction_id)
    returning id into v_reversal_id;

    update public.operation_log set result_id = v_reversal_id
     where user_id = v_user_id and operation_id = p_operation_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (
        v_user_id, 'user', 'transaction.reversed', 'transaction', v_reversal_id,
        jsonb_build_object('original_transaction_id', p_transaction_id, 'reason', p_reason)
    );

    return v_reversal_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- reconcile_account (operation log + length limit)
-- ---------------------------------------------------------------------------
create or replace function public.reconcile_account(
    p_operation_id uuid,
    p_account_id uuid,
    p_observed_balance bigint,
    p_source text,
    p_source_reference text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_account public.financial_accounts%rowtype;
    v_logged public.operation_log%rowtype;
    v_fingerprint text;
    v_inserted bigint;
    v_calculated_balance bigint;
    v_difference bigint;
    v_run_id uuid;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_operation_id is null or p_observed_balance is null then
        raise exception 'INVALID_RECONCILIATION_ARGUMENTS' using errcode = '22023';
    end if;
    if p_source not in ('user_verified', 'csv_statement', 'provider_api') then
        raise exception 'UNTRUSTED_RECONCILIATION_SOURCE' using errcode = '22023';
    end if;
    if length(coalesce(p_source_reference, '')) > 200 then
        raise exception 'INPUT_TOO_LONG' using errcode = '22001';
    end if;

    v_fingerprint := md5(jsonb_build_array(
        p_account_id, p_observed_balance, p_source, p_source_reference)::text);

    select * into v_account from public.financial_accounts
     where id = p_account_id and user_id = v_user_id
       for update;
    if not found then
        raise exception 'ACCOUNT_NOT_FOUND_OR_NOT_OWNED' using errcode = '42501';
    end if;

    insert into public.operation_log (user_id, operation_id, operation_type, fingerprint)
    values (v_user_id, p_operation_id, 'reconcile_account', v_fingerprint)
    on conflict (user_id, operation_id) do nothing;
    get diagnostics v_inserted = row_count;

    if v_inserted = 0 then
        select * into v_logged from public.operation_log
         where user_id = v_user_id and operation_id = p_operation_id;
        if v_logged.operation_type <> 'reconcile_account'
           or v_logged.fingerprint <> v_fingerprint then
            raise exception 'IDEMPOTENCY_KEY_REUSED' using errcode = '22023';
        end if;
        return v_logged.result_id;
    end if;

    v_calculated_balance := public.get_account_balance(p_account_id);
    v_difference := p_observed_balance - v_calculated_balance;

    insert into public.reconciliation_runs (
        user_id, account_id, operation_id, source, source_reference,
        calculated_balance, observed_balance, difference, status, completed_at)
    values (
        v_user_id, p_account_id, p_operation_id, p_source, p_source_reference,
        v_calculated_balance, p_observed_balance, v_difference,
        case when v_difference = 0 then 'reconciled' else 'adjusted' end,
        now())
    returning id into v_run_id;

    if v_difference <> 0 then
        insert into public.transactions (
            user_id, account_id, amount, currency, transaction_type,
            status, description, transaction_date, source,
            idempotency_key, adjustment_direction, reconciliation_run_id)
        values (
            v_user_id, p_account_id, abs(v_difference), 'RWF',
            'reconciliation_adjustment', 'posted',
            'Verified balance reconciliation adjustment',
            now(), 'system',
            p_operation_id::text || ':reconciliation',
            case when v_difference > 0 then 1 else -1 end,
            v_run_id);
    end if;

    update public.operation_log set result_id = v_run_id
     where user_id = v_user_id and operation_id = p_operation_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (
        v_user_id, 'user', 'account.reconciled', 'reconciliation_run', v_run_id,
        jsonb_build_object(
            'account_id', p_account_id, 'source', p_source,
            'calculated_balance', v_calculated_balance,
            'observed_balance', p_observed_balance,
            'difference', v_difference)
    );

    return v_run_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. anon must not execute anything in public
-- ---------------------------------------------------------------------------
revoke execute on all functions in schema public from public, anon;
alter default privileges in schema public revoke execute on functions from public, anon;

grant execute on function public.post_transaction(uuid, uuid, bigint, text, text, timestamptz, uuid, text, text) to authenticated;
grant execute on function public.create_account_transfer(uuid, uuid, uuid, bigint, text, timestamptz) to authenticated;
grant execute on function public.reverse_transaction(uuid, uuid, text) to authenticated;
grant execute on function public.get_account_balance(uuid) to authenticated;
grant execute on function public.reconcile_account(uuid, uuid, bigint, text, text) to authenticated;
