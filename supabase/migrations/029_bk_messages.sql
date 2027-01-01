-- FinPilot: BK account and card messages (builds on 025 to 028). Bank money coming in always waits, a hand-entered
-- transfer also holds an item back, and a card's reported figure is its available credit.

alter table public.detected_transactions drop constraint detected_transactions_source_check;
alter table public.detected_transactions add constraint detected_transactions_source_check
    check (source is null or source in ('m_money', 'bk', 'bk_card', 'rnit'));
alter table public.message_auto_add drop constraint message_auto_add_source_check;
alter table public.message_auto_add add constraint message_auto_add_source_check
    check (source in ('m_money', 'bk', 'bk_card'));

create or replace function public.submit_message_transaction(
    p_key_hash text,
    p_source text,
    p_amount bigint,
    p_direction text,
    p_counterparty text,
    p_detected_at timestamptz,
    p_fingerprint text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid;
    v_label text := nullif(left(btrim(coalesce(p_counterparty, '')), 60), '');
    v_id uuid;
    v_rule public.message_auto_add%rowtype;
    v_claim text := current_setting('request.jwt.claim.sub', true);
    v_claims text := current_setting('request.jwt.claims', true);
begin
    if not public.feature_enabled('sms_detection') then
        raise exception 'FEATURE_DISABLED' using errcode = '55000';
    end if;
    select user_id into v_user_id from public.message_keys where key_hash = p_key_hash for update;
    if not found then
        raise exception 'UNKNOWN_KEY' using errcode = '28000';
    end if;
    if p_source is null or p_source not in ('m_money', 'bk', 'bk_card', 'rnit') then
        raise exception 'INVALID_SOURCE' using errcode = '22023';
    end if;
    if p_amount is null or p_amount <= 0 or p_amount > 100000000000 then
        raise exception 'INVALID_AMOUNT' using errcode = '22023';
    end if;
    if p_direction is null or p_direction not in ('in', 'out') then
        raise exception 'INVALID_DIRECTION' using errcode = '22023';
    end if;
    if p_detected_at is null or p_detected_at > now() + interval '1 day' then
        raise exception 'INVALID_DATE' using errcode = '22023';
    end if;
    if p_fingerprint is null or length(p_fingerprint) not between 8 and 80 then
        raise exception 'INVALID_FINGERPRINT' using errcode = '22023';
    end if;
    -- A leaked key can only add pending items, and not without limit.
    if (select count(*) from public.detected_transactions
         where user_id = v_user_id and created_at > now() - interval '1 day') >= 200 then
        raise exception 'TOO_MANY' using errcode = '54000';
    end if;

    update public.message_keys set last_used_at = now() where user_id = v_user_id;
    insert into public.detected_transactions (user_id, source, amount, direction, counterparty, detected_at, fingerprint)
    values (v_user_id, p_source, p_amount, p_direction, v_label, p_detected_at, p_fingerprint)
    on conflict (user_id, fingerprint) do nothing
    returning id into v_id;
    if v_id is null then
        return 'duplicate';
    end if;

    -- Add it straight to the chosen account, unless that could count money twice.
    select * into v_rule from public.message_auto_add where user_id = v_user_id and source = p_source;
    -- Money arriving at the bank is often the person's own (a withdrawal from an investment, say), so it waits.
    if p_source = 'bk' and p_direction = 'in' then
        return 'saved';
    end if;
    -- Older than the choice: the account's opening balance may already include it.
    if not found or p_detected_at < v_rule.enabled_at - interval '5 minutes' then
        return 'saved';
    end if;
    -- Something like it was entered by hand: let the person look first.
    if exists (
        select 1 from public.transactions t
         where t.user_id = v_user_id and t.account_id = v_rule.account_id and t.amount = p_amount
           -- a transfer typed in counts too, such as cash taken out or a card paid
           and t.transaction_type in (case p_direction when 'in' then 'income' else 'expense' end,
                                      case p_direction when 'in' then 'transfer_in' else 'transfer_out' end)
           and t.transaction_date between p_detected_at - interval '1 day' and p_detected_at + interval '1 day'
           and not exists (select 1 from public.detected_transactions d where d.transaction_id = t.id)
    ) then
        return 'saved';
    end if;

    -- Post as the key's owner through the same confirmation a person uses, with all of its checks. If it is refused
    -- (for example the account was archived) the item simply stays waiting.
    begin
        perform set_config('request.jwt.claim.sub', v_user_id::text, true);
        perform set_config('request.jwt.claims', jsonb_build_object('sub', v_user_id)::text, true);
        perform public.confirm_detected_transaction(v_id, gen_random_uuid(), v_rule.account_id, null);
        update public.detected_transactions set auto_added = true where id = v_id;
    exception when others then
        perform set_config('request.jwt.claim.sub', coalesce(v_claim, ''), true);
        perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
        return 'saved';
    end;
    perform set_config('request.jwt.claim.sub', coalesce(v_claim, ''), true);
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
    return 'added';
end;
$$;

create or replace function public.set_message_auto_add(p_source text, p_account_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_source is null or p_source not in ('m_money', 'bk', 'bk_card') then
        raise exception 'INVALID_SOURCE' using errcode = '22023';
    end if;
    -- Switching off is always allowed.
    if p_account_id is null then
        delete from public.message_auto_add where user_id = v_user_id and source = p_source;
        return;
    end if;
    if not public.feature_enabled('sms_detection') then
        raise exception 'FEATURE_DISABLED' using errcode = '55000';
    end if;
    if exists (select 1 from public.profiles where id = v_user_id and deletion_scheduled_for is not null) then
        raise exception 'ACCOUNT_DELETION_PENDING' using errcode = '42501';
    end if;
    if not exists (select 1 from public.financial_accounts
                    where id = p_account_id and user_id = v_user_id and is_active) then
        raise exception 'ACCOUNT_NOT_FOUND_OR_NOT_OWNED' using errcode = '42501';
    end if;
    insert into public.message_auto_add (user_id, source, account_id)
    values (v_user_id, p_source, p_account_id)
    on conflict (user_id, source) do update set account_id = excluded.account_id, enabled_at = now();
end;
$$;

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
    v_account record;
    v_reported bigint;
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
    -- A card alert reports the credit still available, so the balance is that less the limit.
    select a.account_type, a.credit_limit into v_account
      from public.financial_accounts a where a.id = p_account_id and a.user_id = v_user_id;
    v_reported := v_item.reported_balance;
    if v_account.account_type = 'credit_card' then
        if v_account.credit_limit is null then
            return null;
        end if;
        v_reported := v_item.reported_balance - v_account.credit_limit;
    end if;
    return jsonb_build_object(
        'reported', v_reported,
        'calculated', public.get_account_balance(p_account_id),
        'at', v_item.detected_at);
end;
$$;
