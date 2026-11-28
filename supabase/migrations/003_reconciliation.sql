-- FinPilot: trusted-source account reconciliation.
-- SMS is intentionally not accepted as a trusted balance source.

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
    v_calculated_balance bigint;
    v_difference bigint;
    v_run_id uuid;
    v_existing_id uuid;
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

    select id into v_existing_id
      from public.reconciliation_runs
     where user_id = v_user_id
       and operation_id = p_operation_id;

    if v_existing_id is not null then
        return v_existing_id;
    end if;

    select * into v_account
      from public.financial_accounts
     where id = p_account_id
       and user_id = v_user_id
     for update;

    if not found then
        raise exception 'ACCOUNT_NOT_FOUND_OR_NOT_OWNED' using errcode = '42501';
    end if;

    v_calculated_balance := public.get_account_balance(p_account_id);
    v_difference := p_observed_balance - v_calculated_balance;

    insert into public.reconciliation_runs (
        user_id, account_id, operation_id, source, source_reference,
        calculated_balance, observed_balance, difference, status,
        completed_at
    )
    values (
        v_user_id, p_account_id, p_operation_id, p_source, p_source_reference,
        v_calculated_balance, p_observed_balance, v_difference,
        case when v_difference = 0 then 'reconciled' else 'adjusted' end,
        now()
    )
    returning id into v_run_id;

    if v_difference <> 0 then
        insert into public.transactions (
            user_id, account_id, amount, currency, transaction_type,
            status, description, transaction_date, source,
            idempotency_key, adjustment_direction, reconciliation_run_id
        )
        values (
            v_user_id, p_account_id, abs(v_difference), 'RWF',
            'reconciliation_adjustment', 'posted',
            'Verified balance reconciliation adjustment',
            now(), 'system',
            p_operation_id::text || ':reconciliation',
            case when v_difference > 0 then 1 else -1 end,
            v_run_id
        );
    end if;

    insert into public.audit_logs (
        user_id, actor_type, action, entity_type, entity_id, details
    )
    values (
        v_user_id, 'user', 'account.reconciled', 'reconciliation_run',
        v_run_id,
        jsonb_build_object(
            'account_id', p_account_id,
            'source', p_source,
            'calculated_balance', v_calculated_balance,
            'observed_balance', p_observed_balance,
            'difference', v_difference
        )
    );

    return v_run_id;
end;
$$;

revoke all on function public.reconcile_account(uuid, uuid, bigint, text, text) from public;
grant execute on function public.reconcile_account(uuid, uuid, bigint, text, text) to authenticated;
