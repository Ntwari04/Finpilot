-- FinPilot: reconciliation is now preview -> confirm.
-- PRD 6.4 / TDS 9: the user must see and accept a difference before an adjustment is booked.
--
--  * preview_reconciliation(): read-only. Returns the calculated balance, observed balance, difference and
--    whether an adjustment would be created. Writes nothing.
--  * reconcile_account(): gains p_expected_calculated_balance, the calculated balance the user was shown.
--    If the ledger has moved since (BALANCE_CHANGED), nothing is booked and the client must preview again.
--    Source 'user_verified' (a number the user typed) REQUIRES it, so a typed balance can never adjust the
--    ledger without a preview. Automatic trusted sources (csv_statement, provider_api) may omit it.

drop function if exists public.reconcile_account(uuid, uuid, bigint, text, text);

create or replace function public.preview_reconciliation(
    p_account_id uuid,
    p_observed_balance bigint,
    p_source text
)
returns table (
    calculated_balance bigint,
    observed_balance bigint,
    difference bigint,
    will_adjust boolean,
    adjustment_direction smallint
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_calculated bigint;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_observed_balance is null then
        raise exception 'INVALID_RECONCILIATION_ARGUMENTS' using errcode = '22023';
    end if;
    if p_source not in ('user_verified', 'csv_statement', 'provider_api') then
        raise exception 'UNTRUSTED_RECONCILIATION_SOURCE' using errcode = '22023';
    end if;

    -- get_account_balance verifies ownership and raises ACCOUNT_NOT_FOUND_OR_NOT_OWNED.
    v_calculated := public.get_account_balance(p_account_id);

    return query select
        v_calculated,
        p_observed_balance,
        p_observed_balance - v_calculated,
        (p_observed_balance - v_calculated) <> 0,
        (case
            when p_observed_balance - v_calculated > 0 then 1
            when p_observed_balance - v_calculated < 0 then -1
            else null
        end)::smallint;
end;
$$;

create or replace function public.reconcile_account(
    p_operation_id uuid,
    p_account_id uuid,
    p_observed_balance bigint,
    p_source text,
    p_source_reference text default null,
    p_expected_calculated_balance bigint default null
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
    if p_source = 'user_verified' and p_expected_calculated_balance is null then
        raise exception 'EXPECTED_BALANCE_REQUIRED' using errcode = '22023';
    end if;
    if length(coalesce(p_source_reference, '')) > 200 then
        raise exception 'INPUT_TOO_LONG' using errcode = '22001';
    end if;

    v_fingerprint := md5(jsonb_build_array(
        p_account_id, p_observed_balance, p_source, p_source_reference,
        p_expected_calculated_balance)::text);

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

    -- The user confirmed a specific difference; refuse if the ledger moved since the preview.
    if p_expected_calculated_balance is not null
       and p_expected_calculated_balance <> v_calculated_balance then
        raise exception 'BALANCE_CHANGED' using errcode = '22023';
    end if;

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
            'difference', v_difference,
            'confirmed_against', p_expected_calculated_balance)
    );

    return v_run_id;
end;
$$;

revoke execute on function public.preview_reconciliation(uuid, bigint, text) from public, anon;
revoke execute on function public.reconcile_account(uuid, uuid, bigint, text, text, bigint) from public, anon;
grant execute on function public.preview_reconciliation(uuid, bigint, text) to authenticated;
grant execute on function public.reconcile_account(uuid, uuid, bigint, text, text, bigint) to authenticated;
