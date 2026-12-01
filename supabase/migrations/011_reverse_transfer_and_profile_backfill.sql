-- FinPilot: atomic transfer reversal and profile backfill (the two gaps listed in TDS 18).
--
--  * reverse_transfer(): reverses BOTH legs of a transfer in one transaction, or neither. Individual legs
--    still cannot be reversed with reverse_transaction (that would unbalance the pair).
--  * backfill_profiles(): creates a profile for any auth user who has none (users created before the
--    profile trigger existed, or whose trigger insert was missed). Idempotent; server-side only.

-- The reversal trigger rejected transfer legs outright. Clients cannot insert transactions directly and
-- reverse_transaction still refuses legs, so the only path that reaches here is reverse_transfer.
create or replace function public.validate_reversal()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_original public.transactions%rowtype;
begin
    if new.transaction_type <> 'reversal' then
        return new;
    end if;

    select *
      into v_original
      from public.transactions
     where id = new.reversal_of_id
       and user_id = new.user_id
     for update;

    if not found then
        raise exception 'ORIGINAL_TRANSACTION_NOT_FOUND' using errcode = '23503';
    end if;

    if v_original.transaction_type = 'reversal' then
        raise exception 'TRANSACTION_TYPE_CANNOT_BE_REVERSED_HERE' using errcode = '23514';
    end if;

    if v_original.account_id <> new.account_id
       or v_original.amount <> new.amount then
        raise exception 'REVERSAL_MUST_MATCH_ORIGINAL' using errcode = '23514';
    end if;

    return new;
end;
$$;

create or replace function public.reverse_transfer(
    p_operation_id uuid,
    p_transfer_id uuid,
    p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_transfer public.transaction_transfers%rowtype;
    v_out public.transactions%rowtype;
    v_in public.transactions%rowtype;
    v_logged public.operation_log%rowtype;
    v_fingerprint text;
    v_inserted bigint;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_operation_id is null or p_transfer_id is null
       or length(trim(coalesce(p_reason, ''))) < 3 then
        raise exception 'REVERSAL_REASON_REQUIRED' using errcode = '22023';
    end if;
    if length(p_reason) > 200 then
        raise exception 'INPUT_TOO_LONG' using errcode = '22001';
    end if;

    v_fingerprint := md5(jsonb_build_array(p_transfer_id, p_reason)::text);

    select * into v_transfer from public.transaction_transfers
     where id = p_transfer_id and user_id = v_user_id;
    if not found then
        raise exception 'TRANSFER_NOT_FOUND' using errcode = '42501';
    end if;

    select * into v_out from public.transactions
     where id = v_transfer.outgoing_transaction_id and user_id = v_user_id;
    select * into v_in from public.transactions
     where id = v_transfer.incoming_transaction_id and user_id = v_user_id;

    -- Same serialisation point as posting, reversal and reconciliation: lock both accounts in id order.
    perform 1 from public.financial_accounts
     where user_id = v_user_id and id in (v_out.account_id, v_in.account_id)
     order by id
       for update;

    insert into public.operation_log (user_id, operation_id, operation_type, fingerprint)
    values (v_user_id, p_operation_id, 'reverse_transfer', v_fingerprint)
    on conflict (user_id, operation_id) do nothing;
    get diagnostics v_inserted = row_count;

    if v_inserted = 0 then
        select * into v_logged from public.operation_log
         where user_id = v_user_id and operation_id = p_operation_id;
        if v_logged.operation_type <> 'reverse_transfer'
           or v_logged.fingerprint <> v_fingerprint then
            raise exception 'IDEMPOTENCY_KEY_REUSED' using errcode = '22023';
        end if;
        return v_logged.result_id;
    end if;

    if exists (
        select 1 from public.transactions
         where user_id = v_user_id
           and reversal_of_id in (v_out.id, v_in.id)
    ) then
        raise exception 'TRANSFER_ALREADY_REVERSED' using errcode = '23514';
    end if;

    insert into public.transactions (
        user_id, account_id, category_id, amount, currency,
        transaction_type, status, description, transaction_date,
        source, idempotency_key, reversal_of_id)
    values
        (v_user_id, v_out.account_id, null, v_out.amount, v_out.currency,
         'reversal', 'posted',
         left('Reversal: ' || coalesce(v_out.description, 'Transfer') || ' — ' || p_reason, 500),
         now(), 'system', p_operation_id::text || ':rev_out', v_out.id),
        (v_user_id, v_in.account_id, null, v_in.amount, v_in.currency,
         'reversal', 'posted',
         left('Reversal: ' || coalesce(v_in.description, 'Transfer') || ' — ' || p_reason, 500),
         now(), 'system', p_operation_id::text || ':rev_in', v_in.id);

    update public.operation_log set result_id = p_transfer_id
     where user_id = v_user_id and operation_id = p_operation_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (
        v_user_id, 'user', 'transfer.reversed', 'transaction_transfer', p_transfer_id,
        jsonb_build_object('reason', p_reason, 'amount', v_out.amount,
                           'from_account_id', v_out.account_id,
                           'to_account_id', v_in.account_id)
    );

    return p_transfer_id;
end;
$$;

revoke execute on function public.reverse_transfer(uuid, uuid, text) from public, anon;
grant execute on function public.reverse_transfer(uuid, uuid, text) to authenticated;

-- Profile backfill ---------------------------------------------------------------------------------
create or replace function public.backfill_profiles()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_count integer;
begin
    with inserted as (
        insert into public.profiles (id, full_name)
        select u.id, coalesce(u.raw_user_meta_data ->> 'full_name', '')
          from auth.users u
         where not exists (select 1 from public.profiles p where p.id = u.id)
        on conflict (id) do nothing
        returning 1
    )
    select count(*) into v_count from inserted;
    return v_count;
end;
$$;

revoke execute on function public.backfill_profiles() from public, anon, authenticated;
grant execute on function public.backfill_profiles() to service_role;

-- One-off run for users that already exist when this migration is applied.
select public.backfill_profiles();
