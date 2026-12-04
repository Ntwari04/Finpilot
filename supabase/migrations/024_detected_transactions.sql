-- FinPilot: SMS detection, database side (optional track, pending-only, feature-flagged OFF).
-- The phone reads a mobile-money SMS on the device and sends only the few facts it needs: an amount, a direction,
-- a short counterparty label and a time. The message text is never sent or stored here. A detected transaction is a
-- PENDING proposal kept in its own table. Nothing in the ledger, balances, budgets, reports, reconciliation, reminders or
-- the weekly review reads this table, so a pending item cannot change any figure. Only the person confirming it creates a
-- real entry, through the same `post_transaction` they use by hand (source 'manual', same checks, same audit).
-- The ledger still rejects any other source (SOURCE_NOT_ALLOWED). SMS is never a trusted balance source.

-- ---------------------------------------------------------------------------------------------------------
-- Feature flags: server-side only. SMS detection ships OFF; turning it on is a deliberate act by the operator.
-- ---------------------------------------------------------------------------------------------------------
create table public.feature_flags (
    name text primary key check (name ~ '^[a-z][a-z0-9_]{1,40}$'),
    enabled boolean not null default false,
    updated_at timestamptz not null default now()
);
alter table public.feature_flags enable row level security;
revoke all on public.feature_flags from anon, authenticated;
insert into public.feature_flags (name, enabled) values ('sms_detection', false);

create or replace function public.feature_enabled(p_name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select coalesce((select f.enabled from public.feature_flags f where f.name = p_name), false)
$$;
revoke execute on function public.feature_enabled(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------
-- Detected transactions (pending proposals). Clients can read their own; every change goes through a function.
-- ---------------------------------------------------------------------------------------------------------
create table public.detected_transactions (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    amount bigint not null check (amount > 0 and amount <= 100000000000),
    direction text not null check (direction in ('in', 'out')),
    counterparty text check (counterparty is null or length(counterparty) between 1 and 60),
    detected_at timestamptz not null,
    -- A short fingerprint computed on the phone (never the message itself): the same message sent twice is one item.
    fingerprint text not null check (length(fingerprint) between 8 and 80),
    status text not null default 'pending' check (status in ('pending', 'confirmed', 'dismissed')),
    transaction_id uuid references public.transactions(id),
    created_at timestamptz not null default now(),
    decided_at timestamptz,
    unique (user_id, fingerprint),
    check ((status = 'pending') = (decided_at is null)),
    check ((status = 'confirmed') = (transaction_id is not null))
);
create index detected_transactions_user_idx on public.detected_transactions (user_id, status, detected_at desc);

alter table public.detected_transactions enable row level security;
create policy detected_transactions_select_own on public.detected_transactions for select to authenticated
using (user_id = (select auth.uid()));
revoke all on public.detected_transactions from anon, authenticated;
grant select on public.detected_transactions to authenticated;

create trigger detected_transactions_block_pending_deletion
before insert or update or delete on public.detected_transactions
for each row execute function public.block_plan_writes_when_deletion_pending();

-- ---------------------------------------------------------------------------------------------------------
-- Submit one detected transaction. Idempotent on the fingerprint. Returns its id. Refused while the flag is off.
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.submit_detected_transaction(
    p_amount bigint,
    p_direction text,
    p_counterparty text,
    p_detected_at timestamptz,
    p_fingerprint text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_label text := nullif(left(btrim(coalesce(p_counterparty, '')), 60), '');
    v_id uuid;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if not public.feature_enabled('sms_detection') then
        raise exception 'FEATURE_DISABLED' using errcode = '55000';
    end if;
    if exists (select 1 from public.profiles where id = v_user_id and deletion_requested_at is not null) then
        raise exception 'ACCOUNT_DELETION_PENDING' using errcode = '55000';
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

    insert into public.detected_transactions (user_id, amount, direction, counterparty, detected_at, fingerprint)
    values (v_user_id, p_amount, p_direction, v_label, p_detected_at, p_fingerprint)
    on conflict (user_id, fingerprint) do nothing
    returning id into v_id;
    if v_id is null then
        select d.id into v_id from public.detected_transactions d
         where d.user_id = v_user_id and d.fingerprint = p_fingerprint;
    end if;
    return v_id;
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- The person's detected items, newest first. Readable even when the flag is off or deletion is pending.
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.get_detected_transactions(p_status text default 'pending')
returns table (
    id uuid, amount bigint, direction text, counterparty text, detected_at timestamptz,
    status text, transaction_id uuid, decided_at timestamptz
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
    select d.id, d.amount, d.direction, d.counterparty, d.detected_at, d.status, d.transaction_id, d.decided_at
      from public.detected_transactions d
     where d.user_id = v_user_id and (p_status is null or d.status = p_status)
     order by d.detected_at desc, d.id
     limit 200;
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Confirm: the person chooses the account (and optionally a category); one ordinary manual entry is posted by the same
-- function used by hand. Idempotent on the operation id. A confirmed or dismissed item cannot be confirmed again.
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.confirm_detected_transaction(
    p_id uuid,
    p_operation_id uuid,
    p_account_id uuid,
    p_category_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_item public.detected_transactions%rowtype;
    v_tx uuid;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if exists (select 1 from public.profiles where id = v_user_id and deletion_requested_at is not null) then
        raise exception 'ACCOUNT_DELETION_PENDING' using errcode = '55000';
    end if;
    select * into v_item from public.detected_transactions d where d.id = p_id and d.user_id = v_user_id for update;
    if not found then
        raise exception 'NOT_FOUND' using errcode = 'P0002';
    end if;
    if v_item.status = 'confirmed' then
        -- Repeating the same confirmation returns the same entry; it never posts twice.
        return v_item.transaction_id;
    end if;
    if v_item.status <> 'pending' then
        raise exception 'ALREADY_DECIDED' using errcode = '55000';
    end if;

    v_tx := public.post_transaction(
        p_operation_id, p_account_id, v_item.amount,
        case v_item.direction when 'in' then 'income' else 'expense' end,
        coalesce(v_item.counterparty, 'Mobile money'),
        v_item.detected_at, p_category_id, 'manual', null);

    update public.detected_transactions
       set status = 'confirmed', transaction_id = v_tx, decided_at = now()
     where id = v_item.id;
    return v_tx;
end;
$$;

create or replace function public.dismiss_detected_transaction(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_status text;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if exists (select 1 from public.profiles where id = v_user_id and deletion_requested_at is not null) then
        raise exception 'ACCOUNT_DELETION_PENDING' using errcode = '55000';
    end if;
    select d.status into v_status from public.detected_transactions d where d.id = p_id and d.user_id = v_user_id for update;
    if not found then
        raise exception 'NOT_FOUND' using errcode = 'P0002';
    end if;
    if v_status = 'dismissed' then
        return;
    end if;
    if v_status <> 'pending' then
        raise exception 'ALREADY_DECIDED' using errcode = '55000';
    end if;
    update public.detected_transactions set status = 'dismissed', decided_at = now() where id = p_id;
end;
$$;

revoke execute on function public.submit_detected_transaction(bigint, text, text, timestamptz, text) from public, anon;
revoke execute on function public.get_detected_transactions(text) from public, anon;
revoke execute on function public.confirm_detected_transaction(uuid, uuid, uuid, uuid) from public, anon;
revoke execute on function public.dismiss_detected_transaction(uuid) from public, anon;
grant execute on function public.submit_detected_transaction(bigint, text, text, timestamptz, text) to authenticated;
grant execute on function public.get_detected_transactions(text) to authenticated;
grant execute on function public.confirm_detected_transaction(uuid, uuid, uuid, uuid) to authenticated;
grant execute on function public.dismiss_detected_transaction(uuid) to authenticated;
