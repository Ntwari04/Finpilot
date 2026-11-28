-- FinPilot: ledger operations
-- Financial writes are performed through SECURITY DEFINER functions.
-- Every function derives ownership from auth.uid().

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
    v_transaction_id uuid;
    v_existing_id uuid;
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

    if p_source not in ('manual', 'csv', 'provider') then
        raise exception 'INVALID_SOURCE' using errcode = '22023';
    end if;

    select id
      into v_existing_id
      from public.transactions
     where user_id = v_user_id
       and idempotency_key = p_operation_id::text;

    if v_existing_id is not null then
        return v_existing_id;
    end if;

    select *
      into v_account
      from public.financial_accounts
     where id = p_account_id
       and user_id = v_user_id
     for update;

    if not found then
        raise exception 'ACCOUNT_NOT_FOUND_OR_NOT_OWNED' using errcode = '42501';
    end if;

    if not v_account.is_active then
        raise exception 'ACCOUNT_ARCHIVED' using errcode = '23514';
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

    insert into public.audit_logs (
        user_id, actor_type, action, entity_type, entity_id, details
    )
    values (
        v_user_id, 'user', 'transaction.posted', 'transaction',
        v_transaction_id,
        jsonb_build_object(
            'account_id', p_account_id,
            'amount', p_amount,
            'transaction_type', p_transaction_type,
            'source', p_source
        )
    );

    return v_transaction_id;
end;
$$;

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
    v_out_id uuid;
    v_in_id uuid;
    v_transfer_id uuid;
    v_existing_transfer uuid;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;

    if p_operation_id is null or p_amount is null or p_amount <= 0 then
        raise exception 'INVALID_TRANSFER_ARGUMENTS' using errcode = '22023';
    end if;

    if p_from_account_id = p_to_account_id then
        raise exception 'TRANSFER_ACCOUNTS_MUST_DIFFER' using errcode = '22023';
    end if;

    select id into v_existing_transfer
      from public.transaction_transfers
     where user_id = v_user_id
       and id = p_operation_id;

    if v_existing_transfer is not null then
        return v_existing_transfer;
    end if;

    -- Lock accounts in stable UUID order to reduce deadlock risk.
    perform 1
      from public.financial_accounts
     where user_id = v_user_id
       and id in (p_from_account_id, p_to_account_id)
     order by id
     for update;

    select * into v_from
      from public.financial_accounts
     where id = p_from_account_id and user_id = v_user_id;

    select * into v_to
      from public.financial_accounts
     where id = p_to_account_id and user_id = v_user_id;

    if v_from.id is null or v_to.id is null then
        raise exception 'ACCOUNT_NOT_FOUND_OR_NOT_OWNED' using errcode = '42501';
    end if;

    if not v_from.is_active or not v_to.is_active then
        raise exception 'ACCOUNT_ARCHIVED' using errcode = '23514';
    end if;

    if v_from.currency <> v_to.currency then
        raise exception 'CURRENCY_MISMATCH' using errcode = '23514';
    end if;

    insert into public.transactions (
        user_id, account_id, amount, currency, transaction_type,
        status, description, transaction_date, source, idempotency_key
    )
    values (
        v_user_id, p_from_account_id, p_amount, v_from.currency,
        'transfer_out', 'posted', p_description, p_transaction_date,
        'system', p_operation_id::text || ':out'
    )
    returning id into v_out_id;

    insert into public.transactions (
        user_id, account_id, amount, currency, transaction_type,
        status, description, transaction_date, source, idempotency_key
    )
    values (
        v_user_id, p_to_account_id, p_amount, v_to.currency,
        'transfer_in', 'posted', p_description, p_transaction_date,
        'system', p_operation_id::text || ':in'
    )
    returning id into v_in_id;

    insert into public.transaction_transfers (
        id, user_id, outgoing_transaction_id, incoming_transaction_id
    )
    values (
        p_operation_id, v_user_id, v_out_id, v_in_id
    )
    returning id into v_transfer_id;

    insert into public.audit_logs (
        user_id, actor_type, action, entity_type, entity_id, details
    )
    values (
        v_user_id, 'user', 'transfer.created', 'transaction_transfer',
        v_transfer_id,
        jsonb_build_object(
            'from_account_id', p_from_account_id,
            'to_account_id', p_to_account_id,
            'amount', p_amount
        )
    );

    return v_transfer_id;
end;
$$;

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
    v_original public.transactions%rowtype;
    v_reversal_id uuid;
    v_existing_id uuid;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;

    if p_operation_id is null or length(trim(coalesce(p_reason, ''))) < 3 then
        raise exception 'REVERSAL_REASON_REQUIRED' using errcode = '22023';
    end if;

    select id into v_existing_id
      from public.transactions
     where user_id = v_user_id
       and idempotency_key = p_operation_id::text;

    if v_existing_id is not null then
        return v_existing_id;
    end if;

    select * into v_original
      from public.transactions
     where id = p_transaction_id
       and user_id = v_user_id
     for update;

    if not found then
        raise exception 'TRANSACTION_NOT_FOUND' using errcode = '42501';
    end if;

    if v_original.transaction_type in ('transfer_in', 'transfer_out', 'reversal') then
        raise exception 'TRANSACTION_TYPE_CANNOT_BE_REVERSED_HERE' using errcode = '23514';
    end if;

    if exists (
        select 1 from public.transactions
         where reversal_of_id = p_transaction_id
    ) then
        raise exception 'TRANSACTION_ALREADY_REVERSED' using errcode = '23514';
    end if;

    insert into public.transactions (
        user_id, account_id, category_id, amount, currency,
        transaction_type, status, description, transaction_date,
        source, idempotency_key, reversal_of_id
    )
    values (
        v_user_id, v_original.account_id, v_original.category_id,
        v_original.amount, v_original.currency,
        'reversal', 'posted',
        'Reversal: ' || coalesce(v_original.description, '') || ' — ' || p_reason,
        now(), 'system', p_operation_id::text, p_transaction_id
    )
    returning id into v_reversal_id;

    insert into public.audit_logs (
        user_id, actor_type, action, entity_type, entity_id, details
    )
    values (
        v_user_id, 'user', 'transaction.reversed', 'transaction',
        v_reversal_id,
        jsonb_build_object(
            'original_transaction_id', p_transaction_id,
            'reason', p_reason
        )
    );

    return v_reversal_id;
end;
$$;

create or replace function public.get_account_balance(p_account_id uuid)
returns bigint
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_opening_balance bigint;
    v_transaction_effect bigint;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;

    select opening_balance
      into v_opening_balance
      from public.financial_accounts
     where id = p_account_id and user_id = v_user_id;

    if not found then
        raise exception 'ACCOUNT_NOT_FOUND_OR_NOT_OWNED' using errcode = '42501';
    end if;

    select coalesce(sum(
        case
            when t.transaction_type = 'income' then t.amount
            when t.transaction_type = 'expense' then -t.amount
            when t.transaction_type = 'transfer_in' then t.amount
            when t.transaction_type = 'transfer_out' then -t.amount
            when t.transaction_type = 'refund' then t.amount
            when t.transaction_type = 'fee' then -t.amount
            when t.transaction_type = 'interest' then t.amount
            when t.transaction_type = 'reconciliation_adjustment'
                then t.amount * t.adjustment_direction
            when t.transaction_type = 'reversal' then
                -case
                    when o.transaction_type in ('income', 'transfer_in', 'refund', 'interest')
                        then o.amount
                    when o.transaction_type in ('expense', 'transfer_out', 'fee')
                        then -o.amount
                    when o.transaction_type = 'reconciliation_adjustment'
                        then o.amount * o.adjustment_direction
                    else 0
                end
            else 0
        end
    ), 0)
      into v_transaction_effect
      from public.transactions t
      left join public.transactions o
        on o.id = t.reversal_of_id
       and o.user_id = t.user_id
     where t.account_id = p_account_id
       and t.user_id = v_user_id
       and t.status = 'posted';

    return v_opening_balance + v_transaction_effect;
end;
$$;

revoke all on function public.post_transaction(uuid, uuid, bigint, text, text, timestamptz, uuid, text, text) from public;
revoke all on function public.create_account_transfer(uuid, uuid, uuid, bigint, text, timestamptz) from public;
revoke all on function public.reverse_transaction(uuid, uuid, text) from public;
revoke all on function public.get_account_balance(uuid) from public;

grant execute on function public.post_transaction(uuid, uuid, bigint, text, text, timestamptz, uuid, text, text) to authenticated;
grant execute on function public.create_account_transfer(uuid, uuid, uuid, bigint, text, timestamptz) to authenticated;
grant execute on function public.reverse_transaction(uuid, uuid, text) to authenticated;
grant execute on function public.get_account_balance(uuid) to authenticated;
