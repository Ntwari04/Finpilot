-- FinPilot: zero-based monthly budgets and category changes (PRD 5, 6.5; TDS 5 "Planning").
--
-- Rules implemented here, in one place:
--   * Available to budget = income actually RECEIVED in the month (income and interest entries, less reversals
--     of them). Expected income is a forecast only: it is used only in the explicit, labelled 'planning' mode,
--     where the person types a planned income. Allocation beyond the available amount is refused by the server.
--   * A budget allocation is a plan, not a transaction: it never touches an account balance.
--   * Spending per category = expenses and fees, less refunds, less reversals of those. Transfers between the
--     person's own accounts and reconciliation adjustments are never income or spending.
--   * A reversal counts in the month of the entry it reverses, and in that entry's category.
--   * Months run in the profile's time zone.
--   * The ledger is immutable, so changing a transaction's category is an append-only history
--     (transaction_category_changes); the latest change wins, and every change is audited.

-- ---------------------------------------------------------------------------------------------------------
-- Category changes (append-only)
-- ---------------------------------------------------------------------------------------------------------
create table public.transaction_category_changes (
    id uuid primary key default gen_random_uuid(),
    -- "Latest wins" is decided by this sequence, never by created_at: several changes can share one transaction
    -- time, and a sequence cannot tie.
    seq bigint generated always as identity,
    user_id uuid not null references auth.users(id) on delete cascade,
    transaction_id uuid not null,
    category_id uuid references public.categories(id),   -- null = uncategorised
    created_at timestamptz not null default now(),
    foreign key (transaction_id, user_id)
        references public.transactions(id, user_id)
);

create index transaction_category_changes_tx_idx
    on public.transaction_category_changes (transaction_id, seq desc);

alter table public.transaction_category_changes enable row level security;
create policy category_changes_select_own
on public.transaction_category_changes for select
to authenticated
using (user_id = (select auth.uid()));

revoke all on public.transaction_category_changes from anon, authenticated;
grant select on public.transaction_category_changes to authenticated;

create trigger category_changes_append_only
before update or delete on public.transaction_category_changes
for each row execute function public.prevent_ledger_mutation();

create trigger category_changes_block_pending_deletion
before insert on public.transaction_category_changes
for each row execute function public.block_writes_when_deletion_pending();

-- The category a transaction currently has: the latest change if there is one (which may be "none"), otherwise
-- the category it was created with. Internal: used by the budget functions, not callable by clients.
create or replace function public.effective_category_id(p_transaction_id uuid, p_user_id uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
    select case
        when exists (
            select 1 from public.transaction_category_changes c
             where c.transaction_id = p_transaction_id and c.user_id = p_user_id
        ) then (
            select c.category_id from public.transaction_category_changes c
             where c.transaction_id = p_transaction_id and c.user_id = p_user_id
             order by c.seq desc
             limit 1
        )
        else (
            select t.category_id from public.transactions t
             where t.id = p_transaction_id and t.user_id = p_user_id
        )
    end
$$;

revoke execute on function public.effective_category_id(uuid, uuid) from public, anon, authenticated;

-- The activity read model now shows the current category. Same columns, same order; only category_id changes.
create or replace view public.ledger_entries
with (security_invoker = true)
as
select
    t.id,
    t.account_id,
    case
        when cc.has_change then cc.category_id
        when t.transaction_type = 'reversal' then o.category_id
        else t.category_id
    end as category_id,
    t.transaction_type,
    t.amount,
    t.currency,
    t.description,
    t.transaction_date,
    t.source,
    t.source_reference,
    t.reversal_of_id,
    t.reconciliation_run_id,
    t.created_at,
    (case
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
    end)::bigint as signed_amount,
    exists (
        select 1 from public.transactions r
         where r.reversal_of_id = t.id and r.user_id = t.user_id
    ) as is_reversed,
    tt.id as transfer_id,
    c.account_id as counterpart_account_id
from public.transactions t
left join public.transactions o
  on o.id = t.reversal_of_id
 and o.user_id = t.user_id
left join public.transaction_transfers tt
  on (tt.outgoing_transaction_id = t.id or tt.incoming_transaction_id = t.id)
 and tt.user_id = t.user_id
left join public.transactions c
  on c.id = case when tt.outgoing_transaction_id = t.id
                 then tt.incoming_transaction_id
                 else tt.outgoing_transaction_id end
 and c.user_id = t.user_id
left join lateral (
    select ch.category_id, true as has_change
      from public.transaction_category_changes ch
     where ch.transaction_id = case when t.transaction_type = 'reversal' then t.reversal_of_id else t.id end
       and ch.user_id = t.user_id
     order by ch.seq desc
     limit 1
) cc on true
where t.status = 'posted';

grant select on public.ledger_entries to authenticated;

create or replace function public.set_transaction_category(
    p_transaction_id uuid,
    p_category_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_tx public.transactions%rowtype;
    v_cat public.categories%rowtype;
    v_current uuid;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;

    select * into v_tx from public.transactions
     where id = p_transaction_id and user_id = v_user_id
       for update;
    if not found then
        raise exception 'TRANSACTION_NOT_FOUND' using errcode = '42501';
    end if;

    -- Transfers and adjustments are not income or spending; a reversal follows the entry it reverses.
    if v_tx.transaction_type in ('transfer_in', 'transfer_out', 'reconciliation_adjustment', 'reversal') then
        raise exception 'CATEGORY_NOT_ALLOWED_FOR_TYPE' using errcode = '23514';
    end if;

    if p_category_id is not null then
        select * into v_cat from public.categories
         where id = p_category_id and (user_id is null or user_id = v_user_id);
        if not found then
            raise exception 'CATEGORY_NOT_FOUND' using errcode = '23503';
        end if;
        if (v_tx.transaction_type in ('income', 'interest') and v_cat.category_type <> 'income')
           or (v_tx.transaction_type in ('expense', 'fee', 'refund') and v_cat.category_type <> 'expense') then
            raise exception 'CATEGORY_TYPE_MISMATCH' using errcode = '23514';
        end if;
    end if;

    v_current := public.effective_category_id(p_transaction_id, v_user_id);
    if v_current is not distinct from p_category_id then
        return; -- nothing to change, so no history is added
    end if;

    insert into public.transaction_category_changes (user_id, transaction_id, category_id)
    values (v_user_id, p_transaction_id, p_category_id);

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', 'transaction.categorized', 'transaction', p_transaction_id,
            jsonb_build_object('from_category_id', v_current, 'to_category_id', p_category_id));
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Budgets
-- ---------------------------------------------------------------------------------------------------------
create table public.budgets (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    month date not null check (month = date_trunc('month', month)::date),
    planning_mode text not null default 'received' check (planning_mode in ('received', 'planning')),
    planned_income bigint check (planned_income is null or planned_income >= 0),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (user_id, month),
    unique (id, user_id),
    check ((planning_mode = 'planning') = (planned_income is not null))
);

create table public.budget_allocations (
    id uuid primary key default gen_random_uuid(),
    budget_id uuid not null,
    user_id uuid not null references auth.users(id) on delete cascade,
    category_id uuid not null references public.categories(id),
    amount bigint not null check (amount > 0 and amount <= 999999999999999),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (budget_id, category_id),
    foreign key (budget_id, user_id) references public.budgets(id, user_id) on delete cascade
);

create index budget_allocations_budget_idx on public.budget_allocations (budget_id);

alter table public.budgets enable row level security;
alter table public.budget_allocations enable row level security;

create policy budgets_select_own on public.budgets for select to authenticated
using (user_id = (select auth.uid()));
create policy budget_allocations_select_own on public.budget_allocations for select to authenticated
using (user_id = (select auth.uid()));

revoke all on public.budgets from anon, authenticated;
revoke all on public.budget_allocations from anon, authenticated;
grant select on public.budgets to authenticated;
grant select on public.budget_allocations to authenticated;

create trigger budgets_set_updated_at before update on public.budgets
for each row execute function public.set_updated_at();
create trigger budget_allocations_set_updated_at before update on public.budget_allocations
for each row execute function public.set_updated_at();

-- Budget data is a plan, so it can be edited, but not while deletion is pending. A cascade from deleting the
-- user (trigger depth > 1) must still work.
create or replace function public.block_plan_writes_when_deletion_pending()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user uuid;
begin
    if tg_op = 'DELETE' then
        if pg_trigger_depth() > 1 then return old; end if;
        v_user := old.user_id;
    else
        v_user := new.user_id;
    end if;
    if exists (
        select 1 from public.profiles where id = v_user and deletion_scheduled_for is not null
    ) then
        raise exception 'ACCOUNT_DELETION_PENDING' using errcode = '42501';
    end if;
    return case when tg_op = 'DELETE' then old else new end;
end;
$$;

create trigger budgets_block_pending_deletion
before insert or update or delete on public.budgets
for each row execute function public.block_plan_writes_when_deletion_pending();
create trigger budget_allocations_block_pending_deletion
before insert or update or delete on public.budget_allocations
for each row execute function public.block_plan_writes_when_deletion_pending();

-- ---------------------------------------------------------------------------------------------------------
-- The month's income and spending (internal)
-- ---------------------------------------------------------------------------------------------------------

-- One row per posted transaction in the month, classified. A reversal is attributed to the month, and the
-- category, of the entry it reverses. Internal: used by the budget functions only.
create or replace function public.budget_month_rows(p_user_id uuid, p_from timestamptz, p_to timestamptz)
returns table (category_id uuid, income_delta bigint, spend_delta bigint)
language sql
stable
security definer
set search_path = ''
as $$
    with base as (
        select t.transaction_type as tt,
               t.amount,
               o.transaction_type as ot,
               case when t.transaction_type = 'reversal' then o.transaction_date else t.transaction_date end as effective_date,
               public.effective_category_id(
                   case when t.transaction_type = 'reversal' then o.id else t.id end, t.user_id) as cat
          from public.transactions t
          left join public.transactions o
            on o.id = t.reversal_of_id and o.user_id = t.user_id
         where t.user_id = p_user_id and t.status = 'posted'
    )
    select cat,
           (case
                when tt in ('income', 'interest') then amount
                when tt = 'reversal' and ot in ('income', 'interest') then -amount
                else 0
            end)::bigint,
           (case
                when tt in ('expense', 'fee') then amount
                when tt = 'refund' then -amount
                when tt = 'reversal' and ot in ('expense', 'fee') then -amount
                when tt = 'reversal' and ot = 'refund' then amount
                else 0
            end)::bigint
      from base
     where effective_date >= p_from and effective_date < p_to
$$;

revoke execute on function public.budget_month_rows(uuid, timestamptz, timestamptz) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------
-- Reading and changing a budget
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.get_budget_status(p_month date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_month date;
    v_tz text;
    v_from timestamptz;
    v_to timestamptz;
    v_budget public.budgets%rowtype;
    v_received bigint;
    v_total_spent bigint;
    v_uncategorised bigint;
    v_available bigint;
    v_allocated bigint;
    v_categories jsonb;
    v_unbudgeted jsonb;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_month is null then
        raise exception 'INVALID_MONTH' using errcode = '22023';
    end if;

    v_month := date_trunc('month', p_month)::date;
    select coalesce(timezone, 'Africa/Kigali') into v_tz from public.profiles where id = v_user_id;
    v_tz := coalesce(v_tz, 'Africa/Kigali');
    v_from := v_month::timestamp at time zone v_tz;
    v_to := (v_month + interval '1 month')::timestamp at time zone v_tz;

    select * into v_budget from public.budgets where user_id = v_user_id and month = v_month;

    select coalesce(sum(income_delta), 0), coalesce(sum(spend_delta), 0),
           coalesce(sum(spend_delta) filter (where category_id is null), 0)
      into v_received, v_total_spent, v_uncategorised
      from public.budget_month_rows(v_user_id, v_from, v_to);

    v_available := case
        when v_budget.planning_mode = 'planning' then coalesce(v_budget.planned_income, 0)
        else greatest(v_received, 0)
    end;

    select coalesce(sum(amount), 0) into v_allocated
      from public.budget_allocations where budget_id = v_budget.id;

    select coalesce(jsonb_agg(jsonb_build_object(
               'category_id', a.category_id,
               'name', c.name,
               'allocated', a.amount,
               'spent', coalesce(s.spent, 0),
               'remaining', a.amount - coalesce(s.spent, 0)
           ) order by c.name), '[]'::jsonb)
      into v_categories
      from public.budget_allocations a
      join public.categories c on c.id = a.category_id
      left join (
          select category_id, sum(spend_delta)::bigint as spent
            from public.budget_month_rows(v_user_id, v_from, v_to)
           where category_id is not null
           group by category_id
      ) s on s.category_id = a.category_id
     where a.budget_id = v_budget.id;

    select coalesce(jsonb_agg(jsonb_build_object(
               'category_id', s.category_id, 'name', c.name, 'spent', s.spent
           ) order by c.name), '[]'::jsonb)
      into v_unbudgeted
      from (
          select category_id, sum(spend_delta)::bigint as spent
            from public.budget_month_rows(v_user_id, v_from, v_to)
           where category_id is not null
           group by category_id
          having sum(spend_delta) <> 0
      ) s
      join public.categories c on c.id = s.category_id
     where not exists (
         select 1 from public.budget_allocations a
          where a.budget_id = v_budget.id and a.category_id = s.category_id
     );

    return jsonb_build_object(
        'month', v_month,
        'exists', v_budget.id is not null,
        'mode', coalesce(v_budget.planning_mode, 'received'),
        'planned_income', v_budget.planned_income,
        'received_income', v_received,
        'available', v_available,
        'allocated', v_allocated,
        'unallocated', v_available - v_allocated,
        'over_allocated', v_allocated > v_available,
        'total_spent', v_total_spent,
        'uncategorised_spent', v_uncategorised,
        'categories', v_categories,
        'unbudgeted', v_unbudgeted
    );
end;
$$;

-- 'received' (default): only income already received can be allocated.
-- 'planning': the person types a planned income (a forecast) and allocates against it. Clearly a forecast.
create or replace function public.set_budget_mode(
    p_month date,
    p_mode text,
    p_planned_income bigint default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_month date;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_month is null then
        raise exception 'INVALID_MONTH' using errcode = '22023';
    end if;
    if p_mode not in ('received', 'planning') then
        raise exception 'INVALID_BUDGET_MODE' using errcode = '22023';
    end if;
    if p_mode = 'planning' and (p_planned_income is null or p_planned_income < 0
                                or p_planned_income > 999999999999999) then
        raise exception 'PLANNED_INCOME_REQUIRED' using errcode = '22023';
    end if;

    v_month := date_trunc('month', p_month)::date;

    insert into public.budgets (user_id, month, planning_mode, planned_income)
    values (v_user_id, v_month, p_mode, case when p_mode = 'planning' then p_planned_income else null end)
    on conflict (user_id, month) do update
        set planning_mode = excluded.planning_mode,
            planned_income = excluded.planned_income;
end;
$$;

-- Sets how much of the month's available money goes to a spending category. 0 removes the allocation.
-- Increasing an allocation beyond the available amount is refused (BUDGET_OVER_ALLOCATED); lowering one is
-- always allowed, even if the budget is already over-allocated.
create or replace function public.set_budget_allocation(
    p_month date,
    p_category_id uuid,
    p_amount bigint
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_month date;
    v_tz text;
    v_from timestamptz;
    v_to timestamptz;
    v_budget public.budgets%rowtype;
    v_cat public.categories%rowtype;
    v_existing bigint;
    v_others bigint;
    v_received bigint;
    v_available bigint;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_month is null then
        raise exception 'INVALID_MONTH' using errcode = '22023';
    end if;
    if p_amount is null or p_amount < 0 or p_amount > 999999999999999 then
        raise exception 'INVALID_AMOUNT' using errcode = '22023';
    end if;

    select * into v_cat from public.categories
     where id = p_category_id and (user_id is null or user_id = v_user_id);
    if not found then
        raise exception 'CATEGORY_NOT_FOUND' using errcode = '23503';
    end if;
    if v_cat.category_type <> 'expense' then
        raise exception 'CATEGORY_TYPE_MISMATCH' using errcode = '23514';
    end if;

    v_month := date_trunc('month', p_month)::date;

    -- Create the budget if it does not exist yet, then lock it so concurrent edits are checked one at a time.
    insert into public.budgets (user_id, month)
    values (v_user_id, v_month)
    on conflict (user_id, month) do nothing;
    select * into v_budget from public.budgets
     where user_id = v_user_id and month = v_month
       for update;

    select amount into v_existing from public.budget_allocations
     where budget_id = v_budget.id and category_id = p_category_id;
    v_existing := coalesce(v_existing, 0);

    if p_amount > v_existing then
        select coalesce(timezone, 'Africa/Kigali') into v_tz from public.profiles where id = v_user_id;
        v_tz := coalesce(v_tz, 'Africa/Kigali');
        v_from := v_month::timestamp at time zone v_tz;
        v_to := (v_month + interval '1 month')::timestamp at time zone v_tz;

        select coalesce(sum(income_delta), 0) into v_received
          from public.budget_month_rows(v_user_id, v_from, v_to);
        v_available := case
            when v_budget.planning_mode = 'planning' then coalesce(v_budget.planned_income, 0)
            else greatest(v_received, 0)
        end;

        select coalesce(sum(amount), 0) into v_others from public.budget_allocations
         where budget_id = v_budget.id and category_id <> p_category_id;

        if v_others + p_amount > v_available then
            raise exception 'BUDGET_OVER_ALLOCATED' using errcode = '22023';
        end if;
    end if;

    if p_amount = 0 then
        delete from public.budget_allocations
         where budget_id = v_budget.id and category_id = p_category_id;
    else
        insert into public.budget_allocations (budget_id, user_id, category_id, amount)
        values (v_budget.id, v_user_id, p_category_id, p_amount)
        on conflict (budget_id, category_id) do update set amount = excluded.amount;
    end if;
end;
$$;

revoke execute on function public.set_transaction_category(uuid, uuid) from public, anon;
revoke execute on function public.get_budget_status(date) from public, anon;
revoke execute on function public.set_budget_mode(date, text, bigint) from public, anon;
revoke execute on function public.set_budget_allocation(date, uuid, bigint) from public, anon;
grant execute on function public.set_transaction_category(uuid, uuid) to authenticated;
grant execute on function public.get_budget_status(date) to authenticated;
grant execute on function public.set_budget_mode(date, text, bigint) to authenticated;
grant execute on function public.set_budget_allocation(date, uuid, bigint) to authenticated;

-- Trigger functions are never called by clients.
revoke execute on function public.block_plan_writes_when_deletion_pending() from public, anon, authenticated;
