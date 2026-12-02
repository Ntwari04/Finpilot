-- FinPilot: recurring income and bills (PRD 6.6; TDS 5 "Obligations").
--
-- Rules implemented here, in one place:
--   * A schedule (recurring_items) describes what is EXPECTED. It never posts anything and never touches a balance.
--     Only a payment the person records is a transaction, and it goes through post_transaction like any other.
--   * Each due date becomes an occurrence (recurring_occurrences) with the amount expected on that date, so changing
--     a schedule later never rewrites what was expected in the past. Occurrences are created on demand for the
--     next 60 days (no background job is needed), and never for dates before the person created or resumed a
--     schedule.
--   * Paying is recorded as links (recurring_payments) to ordinary ledger transactions. Several payments can settle
--     one occurrence (partial payment). A payment whose transaction was later reversed stops counting.
--   * Pause and cancel remove only the occurrences that are still in the future and untouched. Overdue ones, and
--     anything with a payment, stay as history. Cancelled is final.
--   * Skipping an occurrence is allowed only while it has no payment.
--   * Due dates are plain calendar dates. Today is the profile's time zone's today.
--   * Reminders and push notifications are a later phase; this migration only provides what is due and when.

-- ---------------------------------------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------------------------------------
create table public.recurring_items (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    kind text not null check (kind in ('income', 'bill')),
    name text not null check (length(name) between 1 and 80 and name = btrim(name)),
    amount bigint not null check (amount > 0 and amount <= 999999999999999),
    frequency text not null check (frequency in ('weekly', 'biweekly', 'monthly', 'quarterly', 'yearly')),
    -- The first due date; for monthly and longer schedules its day of the month is the anchor (31 becomes the last
    -- day of a shorter month).
    start_date date not null,
    account_id uuid references public.financial_accounts(id) on delete set null,
    category_id uuid references public.categories(id),
    status text not null default 'active' check (status in ('active', 'paused', 'cancelled')),
    -- Occurrences exist for every due date up to and including this one (never before it was created or resumed).
    generated_through date not null,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (id, user_id)
);

create index recurring_items_user_idx on public.recurring_items (user_id, status);

create table public.recurring_occurrences (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    item_id uuid not null,
    due_date date not null,
    expected_amount bigint not null check (expected_amount > 0),
    state text not null default 'open' check (state in ('open', 'skipped')),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (item_id, due_date),
    unique (id, user_id),
    foreign key (item_id, user_id) references public.recurring_items(id, user_id) on delete cascade
);

create index recurring_occurrences_user_due_idx on public.recurring_occurrences (user_id, due_date);

-- Which ledger transactions settled which occurrence. Append-only: undoing a payment is a ledger reversal.
create table public.recurring_payments (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    occurrence_id uuid not null,
    transaction_id uuid not null,
    created_at timestamptz not null default now(),
    unique (transaction_id),
    foreign key (occurrence_id, user_id) references public.recurring_occurrences(id, user_id) on delete cascade,
    foreign key (transaction_id, user_id) references public.transactions(id, user_id)
);

create index recurring_payments_occurrence_idx on public.recurring_payments (occurrence_id);

alter table public.recurring_items enable row level security;
alter table public.recurring_occurrences enable row level security;
alter table public.recurring_payments enable row level security;

create policy recurring_items_select_own on public.recurring_items for select to authenticated
using (user_id = (select auth.uid()));
create policy recurring_occurrences_select_own on public.recurring_occurrences for select to authenticated
using (user_id = (select auth.uid()));
create policy recurring_payments_select_own on public.recurring_payments for select to authenticated
using (user_id = (select auth.uid()));

revoke all on public.recurring_items from anon, authenticated;
revoke all on public.recurring_occurrences from anon, authenticated;
revoke all on public.recurring_payments from anon, authenticated;
grant select on public.recurring_items to authenticated;
grant select on public.recurring_occurrences to authenticated;
grant select on public.recurring_payments to authenticated;

create trigger recurring_items_set_updated_at before update on public.recurring_items
for each row execute function public.set_updated_at();
create trigger recurring_occurrences_set_updated_at before update on public.recurring_occurrences
for each row execute function public.set_updated_at();

create trigger recurring_items_block_pending_deletion
before insert or update or delete on public.recurring_items
for each row execute function public.block_plan_writes_when_deletion_pending();
create trigger recurring_occurrences_block_pending_deletion
before insert or update or delete on public.recurring_occurrences
for each row execute function public.block_plan_writes_when_deletion_pending();

create trigger recurring_payments_append_only
before update or delete on public.recurring_payments
for each row execute function public.prevent_ledger_mutation();
create trigger recurring_payments_block_pending_deletion
before insert on public.recurring_payments
for each row execute function public.block_writes_when_deletion_pending();

-- ---------------------------------------------------------------------------------------------------------
-- Internal helpers (not callable by clients)
-- ---------------------------------------------------------------------------------------------------------

-- The due dates of a schedule between two dates, inclusive.
create or replace function public.recurring_due_dates(p_frequency text, p_start date, p_from date, p_to date)
returns setof date
language sql
immutable
set search_path = ''
as $$
    select d
      from (
        select case p_frequency
                 when 'weekly' then p_start + 7 * n
                 when 'biweekly' then p_start + 14 * n
                 else (
                     select (m + (least(extract(day from p_start)::int,
                                        extract(day from (m + interval '1 month - 1 day'))::int) - 1))::date
                       from (
                           select (date_trunc('month', p_start)
                                   + make_interval(months => n * case p_frequency
                                                                    when 'monthly' then 1
                                                                    when 'quarterly' then 3
                                                                    else 12 end))::date as m
                       ) q
                 )
               end as d
          from generate_series(0, 1500) n
      ) x
     where d >= p_from and d <= p_to
     order by d
$$;

-- Today's date where the person lives.
create or replace function public.recurring_today(p_user_id uuid)
returns date
language sql
stable
security definer
set search_path = ''
as $$
    select (now() at time zone coalesce(
               (select timezone from public.profiles where id = p_user_id), 'Africa/Kigali'))::date
$$;

-- What has been paid towards an occurrence: its linked transactions, except any that were reversed.
create or replace function public.recurring_paid_amount(p_occurrence_id uuid, p_user_id uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
    select coalesce(sum(t.amount), 0)::bigint
      from public.recurring_payments p
      join public.transactions t on t.id = p.transaction_id and t.user_id = p.user_id
     where p.occurrence_id = p_occurrence_id
       and p.user_id = p_user_id
       and not exists (
           select 1 from public.transactions r
            where r.reversal_of_id = t.id and r.user_id = t.user_id and r.status = 'posted'
       )
$$;

-- Creates the occurrences that are due within the next 60 days (and any earlier ones not yet created since the
-- schedule was last generated). Does nothing while account deletion is pending, so reading still works then.
create or replace function public.ensure_recurring_occurrences(p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_today date := public.recurring_today(p_user_id);
    v_horizon date := public.recurring_today(p_user_id) + 60;
    v_item public.recurring_items%rowtype;
begin
    if exists (select 1 from public.profiles where id = p_user_id and deletion_scheduled_for is not null) then
        return;
    end if;

    for v_item in
        select * from public.recurring_items
         where user_id = p_user_id and status = 'active' and generated_through < v_horizon
           for update
    loop
        insert into public.recurring_occurrences (user_id, item_id, due_date, expected_amount)
        select p_user_id, v_item.id, d, v_item.amount
          from public.recurring_due_dates(v_item.frequency, v_item.start_date, v_item.generated_through + 1, v_horizon) d
        on conflict (item_id, due_date) do nothing;

        update public.recurring_items set generated_through = v_horizon where id = v_item.id;
    end loop;
end;
$$;

-- Checks an account and a category for a schedule. Null means "not chosen".
create or replace function public.recurring_check_links(
    p_user_id uuid, p_kind text, p_account_id uuid, p_category_id uuid
)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_account public.financial_accounts%rowtype;
    v_category public.categories%rowtype;
begin
    if p_account_id is not null then
        select * into v_account from public.financial_accounts where id = p_account_id and user_id = p_user_id;
        if not found then
            raise exception 'ACCOUNT_NOT_FOUND_OR_NOT_OWNED' using errcode = '42501';
        end if;
        if not v_account.is_active then
            raise exception 'ACCOUNT_ARCHIVED' using errcode = '23514';
        end if;
    end if;
    if p_category_id is not null then
        select * into v_category from public.categories
         where id = p_category_id and (user_id is null or user_id = p_user_id);
        if not found then
            raise exception 'CATEGORY_NOT_FOUND' using errcode = '23503';
        end if;
        if (p_kind = 'income' and v_category.category_type <> 'income')
           or (p_kind = 'bill' and v_category.category_type <> 'expense') then
            raise exception 'CATEGORY_TYPE_MISMATCH' using errcode = '23514';
        end if;
    end if;
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Creating, changing, pausing and cancelling a schedule
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.create_recurring_item(
    p_kind text,
    p_name text,
    p_amount bigint,
    p_frequency text,
    p_start_date date,
    p_account_id uuid default null,
    p_category_id uuid default null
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
    if p_kind is null or p_kind not in ('income', 'bill') then
        raise exception 'INVALID_RECURRING_KIND' using errcode = '22023';
    end if;
    if length(v_name) < 1 or length(v_name) > 80 then
        raise exception 'INVALID_NAME' using errcode = '22023';
    end if;
    if p_amount is null or p_amount <= 0 or p_amount > 999999999999999 then
        raise exception 'INVALID_AMOUNT' using errcode = '22023';
    end if;
    if p_frequency is null or p_frequency not in ('weekly', 'biweekly', 'monthly', 'quarterly', 'yearly') then
        raise exception 'INVALID_FREQUENCY' using errcode = '22023';
    end if;
    v_today := public.recurring_today(v_user_id);
    if p_start_date is null or p_start_date < v_today - 366 or p_start_date > v_today + 1095 then
        raise exception 'INVALID_START_DATE' using errcode = '22023';
    end if;
    if (select count(*) from public.recurring_items where user_id = v_user_id and status <> 'cancelled') >= 200 then
        raise exception 'TOO_MANY_RECURRING_ITEMS' using errcode = '54000';
    end if;
    perform public.recurring_check_links(v_user_id, p_kind, p_account_id, p_category_id);

    insert into public.recurring_items (
        user_id, kind, name, amount, frequency, start_date, account_id, category_id, generated_through
    )
    values (
        v_user_id, p_kind, v_name, p_amount, p_frequency, p_start_date, p_account_id, p_category_id,
        greatest(p_start_date - 1, v_today - 1)
    )
    returning id into v_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', 'recurring.created', 'recurring_item', v_id,
            jsonb_build_object('kind', p_kind, 'amount', p_amount, 'frequency', p_frequency));

    perform public.ensure_recurring_occurrences(v_user_id);
    return v_id;
end;
$$;

-- Changes a schedule. Past occurrences keep what was expected then; only future, untouched ones follow the change.
create or replace function public.update_recurring_item(
    p_id uuid,
    p_name text,
    p_amount bigint,
    p_frequency text,
    p_start_date date,
    p_account_id uuid default null,
    p_category_id uuid default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_today date;
    v_item public.recurring_items%rowtype;
    v_name text := btrim(coalesce(p_name, ''));
    v_schedule_changed boolean;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    select * into v_item from public.recurring_items where id = p_id and user_id = v_user_id for update;
    if not found then
        raise exception 'RECURRING_ITEM_NOT_FOUND' using errcode = '42501';
    end if;
    if v_item.status = 'cancelled' then
        raise exception 'RECURRING_CANCELLED' using errcode = '23514';
    end if;
    if length(v_name) < 1 or length(v_name) > 80 then
        raise exception 'INVALID_NAME' using errcode = '22023';
    end if;
    if p_amount is null or p_amount <= 0 or p_amount > 999999999999999 then
        raise exception 'INVALID_AMOUNT' using errcode = '22023';
    end if;
    if p_frequency is null or p_frequency not in ('weekly', 'biweekly', 'monthly', 'quarterly', 'yearly') then
        raise exception 'INVALID_FREQUENCY' using errcode = '22023';
    end if;
    v_today := public.recurring_today(v_user_id);
    v_schedule_changed := p_frequency <> v_item.frequency or p_start_date is distinct from v_item.start_date;
    if v_schedule_changed
       and (p_start_date is null or p_start_date < v_today - 366 or p_start_date > v_today + 1095) then
        raise exception 'INVALID_START_DATE' using errcode = '22023';
    end if;
    perform public.recurring_check_links(v_user_id, v_item.kind, p_account_id, p_category_id);

    if v_schedule_changed then
        -- Untouched future occurrences no longer match the schedule: drop them and let the new one regenerate.
        delete from public.recurring_occurrences o
         where o.item_id = p_id and o.user_id = v_user_id and o.due_date >= v_today and o.state = 'open'
           and not exists (select 1 from public.recurring_payments p where p.occurrence_id = o.id);
        update public.recurring_items
           set name = v_name, amount = p_amount, frequency = p_frequency, start_date = p_start_date,
               account_id = p_account_id, category_id = p_category_id,
               generated_through = greatest(p_start_date - 1, v_today - 1)
         where id = p_id;
    else
        if p_amount <> v_item.amount then
            update public.recurring_occurrences o
               set expected_amount = p_amount
             where o.item_id = p_id and o.user_id = v_user_id and o.due_date >= v_today and o.state = 'open'
               and not exists (select 1 from public.recurring_payments p where p.occurrence_id = o.id);
        end if;
        update public.recurring_items
           set name = v_name, amount = p_amount, account_id = p_account_id, category_id = p_category_id
         where id = p_id;
    end if;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', 'recurring.updated', 'recurring_item', p_id,
            jsonb_build_object('from_amount', v_item.amount, 'to_amount', p_amount,
                               'from_frequency', v_item.frequency, 'to_frequency', p_frequency));

    perform public.ensure_recurring_occurrences(v_user_id);
end;
$$;

create or replace function public.set_recurring_status(p_id uuid, p_status text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_today date;
    v_item public.recurring_items%rowtype;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_status is null or p_status not in ('active', 'paused', 'cancelled') then
        raise exception 'INVALID_RECURRING_STATUS' using errcode = '22023';
    end if;
    select * into v_item from public.recurring_items where id = p_id and user_id = v_user_id for update;
    if not found then
        raise exception 'RECURRING_ITEM_NOT_FOUND' using errcode = '42501';
    end if;
    if v_item.status = p_status then
        return; -- already there: nothing to do, nothing to audit
    end if;
    if v_item.status = 'cancelled' then
        raise exception 'RECURRING_CANCELLED' using errcode = '23514';
    end if;

    v_today := public.recurring_today(v_user_id);

    if p_status in ('paused', 'cancelled') then
        delete from public.recurring_occurrences o
         where o.item_id = p_id and o.user_id = v_user_id and o.due_date >= v_today and o.state = 'open'
           and not exists (select 1 from public.recurring_payments p where p.occurrence_id = o.id);
        update public.recurring_items set status = p_status where id = p_id;
    else
        -- Resuming starts again from today: the future occurrences removed by pausing are regenerated, and the
        -- dates missed while paused are not invented (an overdue occurrence that already exists is kept).
        update public.recurring_items
           set status = 'active', generated_through = v_today - 1
         where id = p_id;
    end if;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', 'recurring.' || p_status, 'recurring_item', p_id,
            jsonb_build_object('from_status', v_item.status));

    perform public.ensure_recurring_occurrences(v_user_id);
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Skipping and paying an occurrence
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.set_occurrence_skipped(p_occurrence_id uuid, p_skipped boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_occ public.recurring_occurrences%rowtype;
    v_new text := case when p_skipped then 'skipped' else 'open' end;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_skipped is null then
        raise exception 'INVALID_ARGUMENT' using errcode = '22023';
    end if;
    select * into v_occ from public.recurring_occurrences
     where id = p_occurrence_id and user_id = v_user_id for update;
    if not found then
        raise exception 'OCCURRENCE_NOT_FOUND' using errcode = '42501';
    end if;
    if v_occ.state = v_new then
        return;
    end if;
    if p_skipped and public.recurring_paid_amount(p_occurrence_id, v_user_id) > 0 then
        raise exception 'OCCURRENCE_HAS_PAYMENTS' using errcode = '23514';
    end if;
    update public.recurring_occurrences set state = v_new where id = p_occurrence_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', case when p_skipped then 'recurring.occurrence_skipped' else 'recurring.occurrence_reopened' end,
            'recurring_occurrence', p_occurrence_id, jsonb_build_object('due_date', v_occ.due_date));
end;
$$;

-- Records a payment (or receipt) towards an occurrence: one ordinary ledger transaction plus the link, together.
-- Retrying with the same operation id returns the same transaction and adds no second link.
create or replace function public.record_recurring_payment(
    p_operation_id uuid,
    p_occurrence_id uuid,
    p_account_id uuid,
    p_amount bigint,
    p_transaction_date timestamptz,
    p_description text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_occ public.recurring_occurrences%rowtype;
    v_item public.recurring_items%rowtype;
    v_tx uuid;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    select * into v_occ from public.recurring_occurrences
     where id = p_occurrence_id and user_id = v_user_id for update;
    if not found then
        raise exception 'OCCURRENCE_NOT_FOUND' using errcode = '42501';
    end if;
    if v_occ.state <> 'open' then
        raise exception 'OCCURRENCE_SKIPPED' using errcode = '23514';
    end if;
    select * into v_item from public.recurring_items where id = v_occ.item_id and user_id = v_user_id;

    v_tx := public.post_transaction(
        p_operation_id,
        p_account_id,
        p_amount,
        case when v_item.kind = 'bill' then 'expense' else 'income' end,
        coalesce(nullif(btrim(p_description), ''), v_item.name),
        p_transaction_date,
        v_item.category_id
    );

    insert into public.recurring_payments (user_id, occurrence_id, transaction_id)
    values (v_user_id, p_occurrence_id, v_tx)
    on conflict (transaction_id) do nothing;

    return v_tx;
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------------------------------------

-- Everything the Bills screen needs: the schedules, and the occurrences that matter now (overdue and unpaid,
-- recent, and due in the next 60 days) with how much has been paid and where each stands.
create or replace function public.get_recurring_overview()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_today date;
    v_items jsonb;
    v_occurrences jsonb;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    v_today := public.recurring_today(v_user_id);
    perform public.ensure_recurring_occurrences(v_user_id);

    select coalesce(jsonb_agg(jsonb_build_object(
               'id', i.id,
               'kind', i.kind,
               'name', i.name,
               'amount', i.amount,
               'frequency', i.frequency,
               'start_date', i.start_date,
               'status', i.status,
               'account_id', i.account_id,
               'category_id', i.category_id,
               'next_due', case when i.status = 'active'
                                then (select min(d) from public.recurring_due_dates(i.frequency, i.start_date, v_today, v_today + 400) d)
                           end
           ) order by i.status = 'cancelled', i.name, i.id), '[]'::jsonb)
      into v_items
      from public.recurring_items i
     where i.user_id = v_user_id;

    select coalesce(jsonb_agg(row_to_json(x)::jsonb order by x.due_date, x.name, x.id), '[]'::jsonb)
      into v_occurrences
      from (
        select o.id,
               o.item_id,
               i.name,
               i.kind,
               o.due_date,
               o.expected_amount,
               paid.amount as paid_amount,
               o.state,
               case
                   when o.state = 'skipped' then 'skipped'
                   when paid.amount >= o.expected_amount then 'paid'
                   when o.due_date < v_today then 'overdue'
                   when paid.amount > 0 then 'partial'
                   else 'upcoming'
               end as status
          from public.recurring_occurrences o
          join public.recurring_items i on i.id = o.item_id and i.user_id = o.user_id
          cross join lateral (select public.recurring_paid_amount(o.id, o.user_id) as amount) paid
         where o.user_id = v_user_id
           and (
                (o.due_date between v_today - 90 and v_today + 60)
                or (o.state = 'open' and o.due_date < v_today and paid.amount < o.expected_amount)
           )
      ) x;

    return jsonb_build_object('today', v_today, 'items', v_items, 'occurrences', v_occurrences);
end;
$$;

-- What the schedules expect in a month: income and bills not skipped. Dates that already have an occurrence use
-- the amount recorded for them; later dates of active schedules use the current amount. It is a forecast and
-- is never counted as received income.
create or replace function public.get_month_schedule(p_month date)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_from date;
    v_to date;
    v_income bigint;
    v_bills bigint;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_month is null or p_month <> date_trunc('month', p_month)::date then
        raise exception 'INVALID_MONTH' using errcode = '22023';
    end if;
    v_from := p_month;
    v_to := (p_month + interval '1 month - 1 day')::date;

    with expected as (
        select i.kind, o.expected_amount as amount
          from public.recurring_occurrences o
          join public.recurring_items i on i.id = o.item_id and i.user_id = o.user_id
         where o.user_id = v_user_id and o.state = 'open' and o.due_date between v_from and v_to
        union all
        select i.kind, i.amount
          from public.recurring_items i
         cross join lateral public.recurring_due_dates(i.frequency, i.start_date, greatest(v_from, i.generated_through + 1), v_to) d
         where i.user_id = v_user_id and i.status = 'active'
           and not exists (select 1 from public.recurring_occurrences o where o.item_id = i.id and o.due_date = d)
    )
    select coalesce(sum(amount) filter (where kind = 'income'), 0)::bigint,
           coalesce(sum(amount) filter (where kind = 'bill'), 0)::bigint
      into v_income, v_bills
      from expected;

    return jsonb_build_object('month', p_month, 'scheduled_income', v_income, 'scheduled_bills', v_bills);
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Permissions
-- ---------------------------------------------------------------------------------------------------------
revoke execute on function public.recurring_due_dates(text, date, date, date) from public, anon, authenticated;
revoke execute on function public.recurring_today(uuid) from public, anon, authenticated;
revoke execute on function public.recurring_paid_amount(uuid, uuid) from public, anon, authenticated;
revoke execute on function public.ensure_recurring_occurrences(uuid) from public, anon, authenticated;
revoke execute on function public.recurring_check_links(uuid, text, uuid, uuid) from public, anon, authenticated;

revoke execute on function public.create_recurring_item(text, text, bigint, text, date, uuid, uuid) from public, anon;
revoke execute on function public.update_recurring_item(uuid, text, bigint, text, date, uuid, uuid) from public, anon;
revoke execute on function public.set_recurring_status(uuid, text) from public, anon;
revoke execute on function public.set_occurrence_skipped(uuid, boolean) from public, anon;
revoke execute on function public.record_recurring_payment(uuid, uuid, uuid, bigint, timestamptz, text) from public, anon;
revoke execute on function public.get_recurring_overview() from public, anon;
revoke execute on function public.get_month_schedule(date) from public, anon;

grant execute on function public.create_recurring_item(text, text, bigint, text, date, uuid, uuid) to authenticated;
grant execute on function public.update_recurring_item(uuid, text, bigint, text, date, uuid, uuid) to authenticated;
grant execute on function public.set_recurring_status(uuid, text) to authenticated;
grant execute on function public.set_occurrence_skipped(uuid, boolean) to authenticated;
grant execute on function public.record_recurring_payment(uuid, uuid, uuid, bigint, timestamptz, text) to authenticated;
grant execute on function public.get_recurring_overview() to authenticated;
grant execute on function public.get_month_schedule(date) to authenticated;
