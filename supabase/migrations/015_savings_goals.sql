-- FinPilot: savings goals (PRD 6.7; TDS 5 "Goals").
--
-- Rules implemented here, in one place:
--   * A goal is a PLANNING object. Money set aside for a goal is a record kept beside the ledger: it never posts a
--     transaction, never changes an account balance, and is never income or spending in a budget. Moving money into
--     a savings account is a transfer in the ledger; the goal only notes how much of it is earmarked.
--   * To avoid counting one movement twice, a contribution may point at the transfer into a savings account that
--     it is based on. The sum earmarked from one transfer can never exceed that transfer, and a contribution whose
--     transfer was later reversed stops counting.
--   * Contribution history is append-only. A mistake is corrected with a withdrawal, never by editing; a
--     withdrawal can never take out more than has been saved.
--   * Recording a contribution is idempotent on an operation id chosen by the app.
--   * Progress is computed here (saved, remaining, whether complete, what is needed per month); the app only
--     shows it. Saved is never shown below zero.
--   * A goal can be archived (and brought back) but not deleted, so its history stays.

-- ---------------------------------------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------------------------------------
create table public.savings_goals (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    name text not null check (length(name) between 1 and 80 and name = btrim(name)),
    target_amount bigint not null check (target_amount > 0 and target_amount <= 999999999999999),
    target_date date,
    -- The account the savings are kept in, if the person says so. Informational: it limits which transfers can be
    -- pointed at, nothing else.
    account_id uuid references public.financial_accounts(id) on delete set null,
    is_archived boolean not null default false,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (id, user_id)
);

create index savings_goals_user_idx on public.savings_goals (user_id, is_archived);

create table public.goal_contributions (
    id uuid primary key default gen_random_uuid(),
    -- The order contributions were recorded in, for display; a sequence cannot tie.
    seq bigint generated always as identity,
    user_id uuid not null references auth.users(id) on delete cascade,
    goal_id uuid not null,
    kind text not null check (kind in ('contribution', 'withdrawal')),
    amount bigint not null check (amount > 0 and amount <= 999999999999999),
    contributed_on date not null,
    note text check (note is null or length(note) <= 200),
    -- The transfer into a savings account this contribution is based on (contributions only).
    transaction_id uuid,
    operation_id uuid not null,
    created_at timestamptz not null default now(),
    unique (user_id, operation_id),
    check (kind = 'contribution' or transaction_id is null),
    foreign key (goal_id, user_id) references public.savings_goals(id, user_id) on delete cascade,
    foreign key (transaction_id, user_id) references public.transactions(id, user_id)
);

create index goal_contributions_goal_idx on public.goal_contributions (goal_id, seq desc);
create index goal_contributions_tx_idx on public.goal_contributions (transaction_id) where transaction_id is not null;

alter table public.savings_goals enable row level security;
alter table public.goal_contributions enable row level security;

create policy savings_goals_select_own on public.savings_goals for select to authenticated
using (user_id = (select auth.uid()));
create policy goal_contributions_select_own on public.goal_contributions for select to authenticated
using (user_id = (select auth.uid()));

revoke all on public.savings_goals from anon, authenticated;
revoke all on public.goal_contributions from anon, authenticated;
grant select on public.savings_goals to authenticated;
grant select on public.goal_contributions to authenticated;

create trigger savings_goals_set_updated_at before update on public.savings_goals
for each row execute function public.set_updated_at();

create trigger savings_goals_block_pending_deletion
before insert or update or delete on public.savings_goals
for each row execute function public.block_plan_writes_when_deletion_pending();

create trigger goal_contributions_append_only
before update or delete on public.goal_contributions
for each row execute function public.prevent_ledger_mutation();
create trigger goal_contributions_block_pending_deletion
before insert on public.goal_contributions
for each row execute function public.block_writes_when_deletion_pending();

-- ---------------------------------------------------------------------------------------------------------
-- Internal helpers (not callable by clients)
-- ---------------------------------------------------------------------------------------------------------

-- Does this contribution count? One based on a transfer that was later reversed does not.
create or replace function public.goal_contribution_counts(p_transaction_id uuid, p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select p_transaction_id is null
        or not exists (
            select 1 from public.transactions r
             where r.reversal_of_id = p_transaction_id and r.user_id = p_user_id and r.status = 'posted'
        )
$$;

-- What has been saved for a goal: counted contributions less withdrawals (never below zero).
create or replace function public.goal_saved_amount(p_goal_id uuid, p_user_id uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
    select greatest(coalesce(sum(
               case when c.kind = 'withdrawal' then -c.amount
                    when public.goal_contribution_counts(c.transaction_id, c.user_id) then c.amount
                    else 0 end), 0), 0)::bigint
      from public.goal_contributions c
     where c.goal_id = p_goal_id and c.user_id = p_user_id
$$;

-- How much of a transfer is already earmarked by counted contributions to any goal.
create or replace function public.transfer_earmarked_amount(p_transaction_id uuid, p_user_id uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
    select coalesce(sum(c.amount), 0)::bigint
      from public.goal_contributions c
     where c.transaction_id = p_transaction_id and c.user_id = p_user_id and c.kind = 'contribution'
$$;

create or replace function public.goal_check_account(p_user_id uuid, p_account_id uuid)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_account public.financial_accounts%rowtype;
begin
    if p_account_id is null then
        return;
    end if;
    select * into v_account from public.financial_accounts where id = p_account_id and user_id = p_user_id;
    if not found then
        raise exception 'ACCOUNT_NOT_FOUND_OR_NOT_OWNED' using errcode = '42501';
    end if;
    if not v_account.is_active then
        raise exception 'ACCOUNT_ARCHIVED' using errcode = '23514';
    end if;
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Creating and changing a goal
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.create_savings_goal(
    p_name text,
    p_target_amount bigint,
    p_target_date date default null,
    p_account_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_today date;
    v_name text := btrim(coalesce(p_name, ''));
    v_id uuid;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if length(v_name) < 1 or length(v_name) > 80 then
        raise exception 'INVALID_NAME' using errcode = '22023';
    end if;
    if p_target_amount is null or p_target_amount <= 0 or p_target_amount > 999999999999999 then
        raise exception 'INVALID_AMOUNT' using errcode = '22023';
    end if;
    v_today := public.recurring_today(v_user_id);
    if p_target_date is not null and (p_target_date < v_today or p_target_date > v_today + 18262) then
        raise exception 'INVALID_TARGET_DATE' using errcode = '22023';
    end if;
    if (select count(*) from public.savings_goals where user_id = v_user_id and not is_archived) >= 50 then
        raise exception 'TOO_MANY_GOALS' using errcode = '54000';
    end if;
    perform public.goal_check_account(v_user_id, p_account_id);

    insert into public.savings_goals (user_id, name, target_amount, target_date, account_id)
    values (v_user_id, v_name, p_target_amount, p_target_date, p_account_id)
    returning id into v_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', 'goal.created', 'savings_goal', v_id,
            jsonb_build_object('target_amount', p_target_amount, 'target_date', p_target_date));
    return v_id;
end;
$$;

create or replace function public.update_savings_goal(
    p_id uuid,
    p_name text,
    p_target_amount bigint,
    p_target_date date default null,
    p_account_id uuid default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_today date;
    v_goal public.savings_goals%rowtype;
    v_name text := btrim(coalesce(p_name, ''));
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    select * into v_goal from public.savings_goals where id = p_id and user_id = v_user_id for update;
    if not found then
        raise exception 'GOAL_NOT_FOUND' using errcode = '42501';
    end if;
    if v_goal.is_archived then
        raise exception 'GOAL_ARCHIVED' using errcode = '23514';
    end if;
    if length(v_name) < 1 or length(v_name) > 80 then
        raise exception 'INVALID_NAME' using errcode = '22023';
    end if;
    if p_target_amount is null or p_target_amount <= 0 or p_target_amount > 999999999999999 then
        raise exception 'INVALID_AMOUNT' using errcode = '22023';
    end if;
    v_today := public.recurring_today(v_user_id);
    -- A date that is already past is only refused when the person is choosing it now.
    if p_target_date is not null and p_target_date is distinct from v_goal.target_date
       and (p_target_date < v_today or p_target_date > v_today + 18262) then
        raise exception 'INVALID_TARGET_DATE' using errcode = '22023';
    end if;
    if p_account_id is distinct from v_goal.account_id then
        perform public.goal_check_account(v_user_id, p_account_id);
    end if;

    update public.savings_goals
       set name = v_name, target_amount = p_target_amount, target_date = p_target_date, account_id = p_account_id
     where id = p_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', 'goal.updated', 'savings_goal', p_id,
            jsonb_build_object('from_target', v_goal.target_amount, 'to_target', p_target_amount,
                               'from_date', v_goal.target_date, 'to_date', p_target_date));
end;
$$;

create or replace function public.set_goal_archived(p_id uuid, p_archived boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_goal public.savings_goals%rowtype;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_archived is null then
        raise exception 'INVALID_ARGUMENT' using errcode = '22023';
    end if;
    select * into v_goal from public.savings_goals where id = p_id and user_id = v_user_id for update;
    if not found then
        raise exception 'GOAL_NOT_FOUND' using errcode = '42501';
    end if;
    if v_goal.is_archived = p_archived then
        return;
    end if;
    if not p_archived
       and (select count(*) from public.savings_goals where user_id = v_user_id and not is_archived) >= 50 then
        raise exception 'TOO_MANY_GOALS' using errcode = '54000';
    end if;
    update public.savings_goals set is_archived = p_archived where id = p_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', case when p_archived then 'goal.archived' else 'goal.unarchived' end,
            'savings_goal', p_id, '{}'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Contributions
-- ---------------------------------------------------------------------------------------------------------

-- Records money set aside for a goal (or taken back out). Never touches the ledger. Retrying with the same
-- operation id returns the same record; the same id with different details is refused.
create or replace function public.add_goal_contribution(
    p_operation_id uuid,
    p_goal_id uuid,
    p_kind text,
    p_amount bigint,
    p_contributed_on date,
    p_note text default null,
    p_transaction_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_goal public.savings_goals%rowtype;
    v_existing public.goal_contributions%rowtype;
    v_tx public.transactions%rowtype;
    v_today date;
    v_note text := nullif(btrim(coalesce(p_note, '')), '');
    v_id uuid;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_operation_id is null then
        raise exception 'OPERATION_ID_REQUIRED' using errcode = '22023';
    end if;
    if p_kind is null or p_kind not in ('contribution', 'withdrawal') then
        raise exception 'INVALID_CONTRIBUTION_KIND' using errcode = '22023';
    end if;
    if p_amount is null or p_amount <= 0 or p_amount > 999999999999999 then
        raise exception 'INVALID_AMOUNT' using errcode = '22023';
    end if;
    if length(coalesce(v_note, '')) > 200 then
        raise exception 'INPUT_TOO_LONG' using errcode = '22001';
    end if;
    v_today := public.recurring_today(v_user_id);
    if p_contributed_on is null or p_contributed_on < date '2000-01-01' or p_contributed_on > v_today then
        raise exception 'INVALID_DATE' using errcode = '22023';
    end if;

    -- Lock the goal first so that concurrent contributions and replays are handled one at a time.
    select * into v_goal from public.savings_goals where id = p_goal_id and user_id = v_user_id for update;
    if not found then
        raise exception 'GOAL_NOT_FOUND' using errcode = '42501';
    end if;

    select * into v_existing from public.goal_contributions
     where user_id = v_user_id and operation_id = p_operation_id;
    if found then
        if v_existing.goal_id <> p_goal_id or v_existing.kind <> p_kind or v_existing.amount <> p_amount
           or v_existing.contributed_on <> p_contributed_on
           or v_existing.transaction_id is distinct from p_transaction_id then
            raise exception 'IDEMPOTENCY_KEY_REUSED' using errcode = '22023';
        end if;
        return v_existing.id;
    end if;

    if v_goal.is_archived then
        raise exception 'GOAL_ARCHIVED' using errcode = '23514';
    end if;

    if p_kind = 'withdrawal' then
        if p_transaction_id is not null then
            raise exception 'WITHDRAWAL_CANNOT_LINK_TRANSFER' using errcode = '22023';
        end if;
        if p_amount > public.goal_saved_amount(p_goal_id, v_user_id) then
            raise exception 'GOAL_INSUFFICIENT_SAVED' using errcode = '23514';
        end if;
    elsif p_transaction_id is not null then
        select * into v_tx from public.transactions
         where id = p_transaction_id and user_id = v_user_id for update;
        if not found then
            raise exception 'TRANSACTION_NOT_FOUND' using errcode = '42501';
        end if;
        if v_tx.transaction_type <> 'transfer_in' or v_tx.status <> 'posted' then
            raise exception 'GOAL_TRANSFER_REQUIRED' using errcode = '23514';
        end if;
        if exists (select 1 from public.transactions r
                    where r.reversal_of_id = v_tx.id and r.user_id = v_user_id and r.status = 'posted') then
            raise exception 'GOAL_TRANSFER_REVERSED' using errcode = '23514';
        end if;
        if v_goal.account_id is not null and v_tx.account_id <> v_goal.account_id then
            raise exception 'GOAL_TRANSFER_WRONG_ACCOUNT' using errcode = '23514';
        end if;
        if public.transfer_earmarked_amount(v_tx.id, v_user_id) + p_amount > v_tx.amount then
            raise exception 'GOAL_TRANSFER_OVER_ALLOCATED' using errcode = '23514';
        end if;
    end if;

    insert into public.goal_contributions (
        user_id, goal_id, kind, amount, contributed_on, note, transaction_id, operation_id
    )
    values (
        v_user_id, p_goal_id, p_kind, p_amount, p_contributed_on, v_note, p_transaction_id, p_operation_id
    )
    returning id into v_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', 'goal.' || p_kind, 'savings_goal', p_goal_id,
            jsonb_build_object('contribution_id', v_id, 'amount', p_amount, 'transaction_id', p_transaction_id));
    return v_id;
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------------------------------------

-- Every goal with its progress. Archived goals are included (flagged) so the app can show or hide them.
create or replace function public.get_savings_goals()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_today date;
    v_goals jsonb;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    v_today := public.recurring_today(v_user_id);

    select coalesce(jsonb_agg(row_to_json(x)::jsonb order by x.is_archived, x.is_complete, x.target_date nulls last, x.name, x.id), '[]'::jsonb)
      into v_goals
      from (
        select g.id,
               g.name,
               g.target_amount,
               g.target_date,
               g.account_id,
               g.is_archived,
               s.saved,
               greatest(g.target_amount - s.saved, 0)::bigint as remaining,
               (s.saved >= g.target_amount) as is_complete,
               case when g.target_date is null then null else (g.target_date - v_today) end as days_left,
               case
                   when g.target_date is null or s.saved >= g.target_amount then null
                   when g.target_date < v_today then null
                   when g.target_date = v_today then greatest(g.target_amount - s.saved, 0)
                   else ceil((g.target_amount - s.saved)::numeric * 30.4375 / (g.target_date - v_today))::bigint
               end as monthly_needed,
               (g.target_date is not null and g.target_date < v_today and s.saved < g.target_amount) as is_overdue,
               (select max(c.contributed_on) from public.goal_contributions c
                 where c.goal_id = g.id and c.user_id = g.user_id) as last_contribution_on
          from public.savings_goals g
          cross join lateral (select public.goal_saved_amount(g.id, g.user_id) as saved) s
         where g.user_id = v_user_id
      ) x;

    return jsonb_build_object('today', v_today, 'goals', v_goals);
end;
$$;

-- The history of one goal, newest first. A contribution whose transfer was reversed is listed but flagged as
-- no longer counting.
create or replace function public.get_goal_contributions(p_goal_id uuid, p_limit integer default 100)
returns jsonb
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
    if not exists (select 1 from public.savings_goals where id = p_goal_id and user_id = v_user_id) then
        raise exception 'GOAL_NOT_FOUND' using errcode = '42501';
    end if;
    return coalesce((
        select jsonb_agg(jsonb_build_object(
                   'id', c.id,
                   'kind', c.kind,
                   'amount', c.amount,
                   'contributed_on', c.contributed_on,
                   'note', c.note,
                   'transaction_id', c.transaction_id,
                   'counts', public.goal_contribution_counts(c.transaction_id, c.user_id)
               ) order by c.contributed_on desc, c.seq desc)
          from (
            select * from public.goal_contributions
             where goal_id = p_goal_id and user_id = v_user_id
             order by contributed_on desc, seq desc
             limit greatest(least(coalesce(p_limit, 100), 500), 1)
          ) c
    ), '[]'::jsonb);
end;
$$;

-- Recent transfers into an account (the goal's account, if it has one) with how much of each is not yet
-- earmarked, so the person can base a contribution on a real movement of money.
create or replace function public.get_linkable_transfers(p_goal_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_goal public.savings_goals%rowtype;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    select * into v_goal from public.savings_goals where id = p_goal_id and user_id = v_user_id;
    if not found then
        raise exception 'GOAL_NOT_FOUND' using errcode = '42501';
    end if;
    return coalesce((
        select jsonb_agg(jsonb_build_object(
                   'transaction_id', t.id,
                   'account_id', t.account_id,
                   'account_name', a.name,
                   'date', t.transaction_date,
                   'amount', t.amount,
                   'available', t.amount - public.transfer_earmarked_amount(t.id, t.user_id)
               ) order by t.transaction_date desc, t.id)
          from (
            select t.* from public.transactions t
             where t.user_id = v_user_id and t.transaction_type = 'transfer_in' and t.status = 'posted'
               and t.transaction_date >= now() - interval '180 days'
               and (v_goal.account_id is null or t.account_id = v_goal.account_id)
               and not exists (select 1 from public.transactions r
                                where r.reversal_of_id = t.id and r.user_id = t.user_id and r.status = 'posted')
               and t.amount > public.transfer_earmarked_amount(t.id, t.user_id)
             order by t.transaction_date desc
             limit 30
          ) t
          join public.financial_accounts a on a.id = t.account_id and a.user_id = t.user_id
    ), '[]'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Permissions
-- ---------------------------------------------------------------------------------------------------------
revoke execute on function public.goal_contribution_counts(uuid, uuid) from public, anon, authenticated;
revoke execute on function public.goal_saved_amount(uuid, uuid) from public, anon, authenticated;
revoke execute on function public.transfer_earmarked_amount(uuid, uuid) from public, anon, authenticated;
revoke execute on function public.goal_check_account(uuid, uuid) from public, anon, authenticated;

revoke execute on function public.create_savings_goal(text, bigint, date, uuid) from public, anon;
revoke execute on function public.update_savings_goal(uuid, text, bigint, date, uuid) from public, anon;
revoke execute on function public.set_goal_archived(uuid, boolean) from public, anon;
revoke execute on function public.add_goal_contribution(uuid, uuid, text, bigint, date, text, uuid) from public, anon;
revoke execute on function public.get_savings_goals() from public, anon;
revoke execute on function public.get_goal_contributions(uuid, integer) from public, anon;
revoke execute on function public.get_linkable_transfers(uuid) from public, anon;

grant execute on function public.create_savings_goal(text, bigint, date, uuid) to authenticated;
grant execute on function public.update_savings_goal(uuid, text, bigint, date, uuid) to authenticated;
grant execute on function public.set_goal_archived(uuid, boolean) to authenticated;
grant execute on function public.add_goal_contribution(uuid, uuid, text, bigint, date, text, uuid) to authenticated;
grant execute on function public.get_savings_goals() to authenticated;
grant execute on function public.get_goal_contributions(uuid, integer) to authenticated;
grant execute on function public.get_linkable_transfers(uuid) to authenticated;
