-- FinPilot: keep the balance a money message reports, so the app can say when FinPilot disagrees (builds on 025).
-- It is only ever compared and shown. Nothing is adjusted without the usual balance check, which the person confirms.

alter table public.detected_transactions
    add column reported_balance bigint check (reported_balance is null or reported_balance between 0 and 999999999999999);

-- Called only by the receive-message function (service role).
create or replace function public.set_message_balance(p_key_hash text, p_fingerprint text, p_balance bigint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    update public.detected_transactions d
       set reported_balance = p_balance
      from public.message_keys k
     where k.key_hash = p_key_hash and d.user_id = k.user_id and d.fingerprint = p_fingerprint
       and d.reported_balance is null;
end;
$$;
revoke execute on function public.set_message_balance(text, text, bigint) from public, anon, authenticated;
grant execute on function public.set_message_balance(text, text, bigint) to service_role;

-- The latest reported balance for an account, beside the calculated one. Null when there is nothing fair to compare:
-- no such message, part of that payment still waiting, or entries dated after it.
create or replace function public.get_message_balance_check(p_account_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_item record;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    select d.reported_balance, d.detected_at, d.fingerprint into v_item
      from public.detected_transactions d
      join public.transactions t on t.id = d.transaction_id
     where d.user_id = v_user_id and t.account_id = p_account_id and d.reported_balance is not null
     order by d.detected_at desc
     limit 1;
    if not found
       or exists (select 1 from public.detected_transactions d
                   -- the payment and its fee share the transaction number
                   where d.user_id = v_user_id and d.status = 'pending'
                     and split_part(d.fingerprint, ':', 3) = split_part(v_item.fingerprint, ':', 3))
       or exists (select 1 from public.transactions t
                   where t.user_id = v_user_id and t.account_id = p_account_id and t.status = 'posted'
                     and t.transaction_date > v_item.detected_at) then
        return null;
    end if;
    return jsonb_build_object(
        'reported', v_item.reported_balance,
        'calculated', public.get_account_balance(p_account_id),
        'at', v_item.detected_at);
end;
$$;
revoke execute on function public.get_message_balance_check(uuid) from public, anon;
grant execute on function public.get_message_balance_check(uuid) to authenticated;
