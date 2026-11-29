-- FinPilot: product decisions recorded 2026-11-29.
--  1. Insufficient balance: the ledger ALLOWS negative balances and flags them (no INSUFFICIENT_BALANCE error).
--     Real accounts overdraw, and CSV/offline entries arrive out of order. The UI and AI review read
--     account_balances.is_overdrawn.
--  2. User deletion: request -> 30-day grace period (read-only, cancellable) -> hard delete of all user data.
--     A minimal, non-identifying record of the purge is kept as evidence.

-- ---------------------------------------------------------------------------
-- 1. Overdraft flag on the balance view. Existing column order is kept (CREATE OR REPLACE VIEW requires it);
--    opening_balance (missing from the original view, which verification.sql expected) and is_overdrawn are appended.
-- ---------------------------------------------------------------------------
create or replace view public.account_balances
with (security_invoker = true)
as
select
    b.account_id,
    b.user_id,
    b.name,
    b.currency,
    b.current_balance,
    b.opening_balance,
    b.current_balance < 0 as is_overdrawn
from (
    select
        a.id as account_id,
        a.user_id,
        a.name,
        a.currency,
        a.opening_balance,
        a.opening_balance
          + coalesce(sum(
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
          ), 0) as current_balance
    from public.financial_accounts a
    left join public.transactions t
      on t.account_id = a.id
     and t.user_id = a.user_id
     and t.status = 'posted'
    left join public.transactions o
      on o.id = t.reversal_of_id
     and o.user_id = t.user_id
    where a.is_active = true
    group by a.id, a.user_id, a.name, a.currency, a.opening_balance
) b;

-- ---------------------------------------------------------------------------
-- 2. Account deletion lifecycle
-- ---------------------------------------------------------------------------
alter table public.profiles
    add column deletion_requested_at timestamptz,
    add column deletion_scheduled_for timestamptz,
    add constraint profiles_deletion_pair_chk
        check ((deletion_requested_at is null) = (deletion_scheduled_for is null));

-- Evidence that a purge happened. No identity: the user id is stored only as a one-way hash.
create table public.account_deletion_log (
    id uuid primary key default gen_random_uuid(),
    user_hash text not null,
    requested_at timestamptz not null,
    scheduled_for timestamptz not null,
    purged_at timestamptz not null default now()
);
alter table public.account_deletion_log enable row level security;
revoke all on public.account_deletion_log from anon, authenticated;

-- While deletion is pending the account is read-only: no new accounts, postings or reconciliations.
create or replace function public.block_writes_when_deletion_pending()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if exists (
        select 1 from public.profiles
         where id = new.user_id and deletion_scheduled_for is not null
    ) then
        raise exception 'ACCOUNT_DELETION_PENDING' using errcode = '42501';
    end if;
    return new;
end;
$$;

drop trigger if exists transactions_block_pending_deletion on public.transactions;
create trigger transactions_block_pending_deletion
before insert on public.transactions
for each row execute function public.block_writes_when_deletion_pending();

drop trigger if exists reconciliation_runs_block_pending_deletion on public.reconciliation_runs;
create trigger reconciliation_runs_block_pending_deletion
before insert on public.reconciliation_runs
for each row execute function public.block_writes_when_deletion_pending();

drop trigger if exists financial_accounts_block_pending_deletion on public.financial_accounts;
create trigger financial_accounts_block_pending_deletion
before insert on public.financial_accounts
for each row execute function public.block_writes_when_deletion_pending();

-- Request deletion: starts the 30-day grace period. Idempotent; returns the scheduled purge time.
create or replace function public.request_account_deletion()
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_profile public.profiles%rowtype;
    v_scheduled timestamptz;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;

    select * into v_profile from public.profiles where id = v_user_id for update;
    if not found then
        raise exception 'PROFILE_NOT_FOUND' using errcode = '42501';
    end if;

    if v_profile.deletion_scheduled_for is not null then
        return v_profile.deletion_scheduled_for;
    end if;

    v_scheduled := now() + interval '30 days';
    update public.profiles
       set deletion_requested_at = now(), deletion_scheduled_for = v_scheduled
     where id = v_user_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', 'account.deletion_requested', 'profile', v_user_id,
            jsonb_build_object('scheduled_for', v_scheduled));

    return v_scheduled;
end;
$$;

-- Cancel deletion: only inside the grace period.
create or replace function public.cancel_account_deletion()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_profile public.profiles%rowtype;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;

    select * into v_profile from public.profiles where id = v_user_id for update;
    if not found or v_profile.deletion_scheduled_for is null then
        raise exception 'NO_PENDING_DELETION' using errcode = '22023';
    end if;
    if now() >= v_profile.deletion_scheduled_for then
        raise exception 'DELETION_WINDOW_CLOSED' using errcode = '22023';
    end if;

    update public.profiles
       set deletion_requested_at = null, deletion_scheduled_for = null
     where id = v_user_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', 'account.deletion_cancelled', 'profile', v_user_id, '{}'::jsonb);
end;
$$;

-- Purge: hard-deletes every account whose grace period has ended. Server-side only (service_role / scheduler).
-- Deleting auth.users cascades through every user-owned table.
create or replace function public.purge_deleted_accounts(p_limit integer default 100)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    r record;
    v_count integer := 0;
begin
    for r in
        select id, deletion_requested_at, deletion_scheduled_for
          from public.profiles
         where deletion_scheduled_for <= now()
         order by deletion_scheduled_for
         limit greatest(p_limit, 1)
           for update skip locked
    loop
        insert into public.account_deletion_log (user_hash, requested_at, scheduled_for)
        values (encode(sha256(convert_to(r.id::text, 'UTF8')), 'hex'),
                r.deletion_requested_at, r.deletion_scheduled_for);

        delete from auth.users where id = r.id;
        v_count := v_count + 1;
    end loop;
    return v_count;
end;
$$;

revoke execute on function public.request_account_deletion() from public, anon;
revoke execute on function public.cancel_account_deletion() from public, anon;
revoke execute on function public.purge_deleted_accounts(integer) from public, anon, authenticated;
revoke execute on function public.block_writes_when_deletion_pending() from public, anon;

grant execute on function public.request_account_deletion() to authenticated;
grant execute on function public.cancel_account_deletion() to authenticated;
grant execute on function public.purge_deleted_accounts(integer) to service_role;

-- Scheduling is environment-specific. On Supabase enable pg_cron and run once:
--   select cron.schedule('finpilot-purge-deleted-accounts', '0 2 * * *', 'select public.purge_deleted_accounts()');
