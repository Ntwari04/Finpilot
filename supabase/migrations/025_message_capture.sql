-- FinPilot: capture from forwarded messages (builds on 024, still gated by the sms_detection flag).
-- An iPhone Shortcuts automation posts a money message to the receive-message function with a private key. The function
-- reads the few facts it needs and stores a PENDING item; the message text is never stored. Nothing reaches a balance
-- until the person confirms it (024). Only the SHA-256 of a key is stored, so a key cannot be read back.

create table public.message_keys (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    key_hash text not null unique check (key_hash ~ '^[0-9a-f]{64}$'),
    created_at timestamptz not null default now(),
    last_used_at timestamptz
);
-- One key per person: creating a new one replaces the old.
create unique index message_keys_one_per_user on public.message_keys (user_id);
alter table public.message_keys enable row level security;
revoke all on public.message_keys from anon, authenticated;

-- Which sender a pending item came from, so the app can suggest the matching account.
alter table public.detected_transactions
    add column source text check (source is null or source in ('m_money', 'bk', 'rnit'));

create or replace function public.create_message_key()
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_key text;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if not public.feature_enabled('sms_detection') then
        raise exception 'FEATURE_DISABLED' using errcode = '55000';
    end if;
    if exists (select 1 from public.profiles where id = v_user_id and deletion_scheduled_for is not null) then
        raise exception 'ACCOUNT_DELETION_PENDING' using errcode = '42501';
    end if;
    v_key := 'fpm_' || replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
    delete from public.message_keys where user_id = v_user_id;
    insert into public.message_keys (user_id, key_hash)
    values (v_user_id, encode(sha256(convert_to(v_key, 'UTF8')), 'hex'));
    return v_key;
end;
$$;

-- Whether capture can be used and whether this person has a key. Never returns the key or its hash.
create or replace function public.get_message_key_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_row public.message_keys%rowtype;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    select * into v_row from public.message_keys where user_id = v_user_id;
    return jsonb_build_object(
        'enabled', public.feature_enabled('sms_detection'),
        'created_at', v_row.created_at,
        'last_used_at', v_row.last_used_at);
end;
$$;

-- Turning capture off is always allowed, whatever else is going on.
create or replace function public.revoke_message_key()
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if auth.uid() is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    delete from public.message_keys where user_id = auth.uid();
end;
$$;

-- Called only by the receive-message function (service role). Idempotent on the fingerprint.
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
begin
    if not public.feature_enabled('sms_detection') then
        raise exception 'FEATURE_DISABLED' using errcode = '55000';
    end if;
    select user_id into v_user_id from public.message_keys where key_hash = p_key_hash for update;
    if not found then
        raise exception 'UNKNOWN_KEY' using errcode = '28000';
    end if;
    if p_source is null or p_source not in ('m_money', 'bk', 'rnit') then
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
    return case when v_id is null then 'duplicate' else 'saved' end;
end;
$$;

-- The list now also says which sender an item came from.
drop function public.get_detected_transactions(text);
create function public.get_detected_transactions(p_status text default 'pending')
returns table (
    id uuid, amount bigint, direction text, counterparty text, detected_at timestamptz,
    status text, transaction_id uuid, decided_at timestamptz, source text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_status is not null and p_status not in ('pending', 'confirmed', 'dismissed') then
        raise exception 'INVALID_STATUS' using errcode = '22023';
    end if;
    return query
    select d.id, d.amount, d.direction, d.counterparty, d.detected_at, d.status, d.transaction_id, d.decided_at,
           d.source
      from public.detected_transactions d
     where d.user_id = v_user_id and (p_status is null or d.status = p_status)
     order by d.detected_at desc, d.id
     limit 200;
end;
$$;

revoke execute on function public.create_message_key() from public, anon;
revoke execute on function public.get_message_key_status() from public, anon;
revoke execute on function public.revoke_message_key() from public, anon;
revoke execute on function public.get_detected_transactions(text) from public, anon;
revoke execute on function public.submit_message_transaction(text, text, bigint, text, text, timestamptz, text)
    from public, anon, authenticated;
grant execute on function public.create_message_key() to authenticated;
grant execute on function public.get_message_key_status() to authenticated;
grant execute on function public.revoke_message_key() to authenticated;
grant execute on function public.get_detected_transactions(text) to authenticated;
grant execute on function public.submit_message_transaction(text, text, bigint, text, text, timestamptz, text)
    to service_role;
