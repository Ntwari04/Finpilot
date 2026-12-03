-- FinPilot: debts (PRD 6.7; TDS 5 "Obligations").
--
-- Rules implemented here, in one place:
--   * A debt is money the person OWES. The balance is the principal still outstanding: the starting balance less
--     the principal part of every payment that still counts.
--   * Paying is recorded as ONE ordinary ledger expense for the whole amount paid (through post_transaction), plus a
--     row in debt_payments that splits it into principal, interest and fees. Only the principal reduces the balance;
--     interest and fees are what the lender charged on top and are shown separately. A payment of only interest or
--     fees is allowed.
--   * The split must add up to the amount paid and principal cannot exceed the balance (no overpaying a debt).
--   * A payment whose ledger entry was later reversed stays in the history but stops counting (the balance goes back
--     up), exactly like a bill payment.
--   * History is append-only. A debt is archived, never deleted. Changing the starting balance is allowed only if the
--     balance would not go below zero, and is audited.
--   * Idempotent on the operation id; replaying with different details is refused.
--   * Interest is not accrued automatically: the balance only changes when a payment is recorded. Due dates are a
--     day of the month (a 31st falls on the last day of a shorter month). Reminders are a later phase.

-- ---------------------------------------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------------------------------------
create table public.debts (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    name text not null check (length(name) between 1 and 80 and name = btrim(name)),
    creditor text check (creditor is null or (length(creditor) between 1 and 80 and creditor = btrim(creditor))),
    starting_balance bigint not null check (starting_balance > 0 and starting_balance <= 999999999999999),
    minimum_payment bigint check (minimum_payment is null or (minimum_payment > 0 and minimum_payment <= 999999999999999)),
    due_day smallint check (due_day is null or due_day between 1 and 31),
    is_archived boolean not null default false,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (id, user_id)
);

create index debts_user_idx on public.debts (user_id, is_archived);

create table public.debt_payments (
    id uuid primary key default gen_random_uuid(),
    seq bigint generated always as identity,
    user_id uuid not null references auth.users(id) on delete cascade,
    debt_id uuid not null,
    principal bigint not null check (principal >= 0),
    interest bigint not null check (interest >= 0),
    fee bigint not null check (fee >= 0),
    paid_on date not null,
    note text check (note is null or length(note) <= 200),
    transaction_id uuid not null,
    operation_id uuid not null,
    created_at timestamptz not null default now(),
    check (principal + interest + fee > 0),
    unique (user_id, operation_id),
    unique (transaction_id),
    foreign key (debt_id, user_id) references public.debts(id, user_id) on delete cascade,
    foreign key (transaction_id, user_id) references public.transactions(id, user_id)
);

create index debt_payments_debt_idx on public.debt_payments (debt_id, seq);

alter table public.debts enable row level security;
alter table public.debt_payments enable row level security;

create policy debts_select_own on public.debts for select to authenticated
using (user_id = (select auth.uid()));
create policy debt_payments_select_own on public.debt_payments for select to authenticated
using (user_id = (select auth.uid()));

revoke all on public.debts from anon, authenticated;
revoke all on public.debt_payments from anon, authenticated;
grant select on public.debts to authenticated;
grant select on public.debt_payments to authenticated;

create trigger debts_set_updated_at before update on public.debts
for each row execute function public.set_updated_at();

create trigger debts_block_pending_deletion
before insert or update or delete on public.debts
for each row execute function public.block_plan_writes_when_deletion_pending();

create trigger debt_payments_append_only
before update or delete on public.debt_payments
for each row execute function public.prevent_ledger_mutation();
create trigger debt_payments_block_pending_deletion
before insert on public.debt_payments
for each row execute function public.block_writes_when_deletion_pending();

-- ---------------------------------------------------------------------------------------------------------
-- Internal helpers (not callable by clients)
-- ---------------------------------------------------------------------------------------------------------

-- Does this payment count? One whose ledger entry was reversed does not.
create or replace function public.debt_payment_counts(p_transaction_id uuid, p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select not exists (
        select 1 from public.transactions r
         where r.reversal_of_id = p_transaction_id and r.user_id = p_user_id and r.status = 'posted'
    )
$$;

-- Principal paid so far, from payments that still count.
create or replace function public.debt_principal_paid(p_debt_id uuid, p_user_id uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
    select coalesce(sum(p.principal), 0)::bigint
      from public.debt_payments p
     where p.debt_id = p_debt_id and p.user_id = p_user_id
       and public.debt_payment_counts(p.transaction_id, p.user_id)
$$;

-- Principal still outstanding.
create or replace function public.debt_balance(p_debt_id uuid, p_user_id uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
    select d.starting_balance - public.debt_principal_paid(d.id, d.user_id)
      from public.debts d
     where d.id = p_debt_id and d.user_id = p_user_id
$$;

-- The next date this debt falls due on or after p_today (a day of the month, clamped to the month's last day).
create or replace function public.debt_next_due(p_due_day integer, p_today date)
returns date
language sql
immutable
set search_path = ''
as $$
    select case
        when p_due_day is null then null
        else (
            select case when this_month >= p_today then this_month else next_month end
              from (
                select (date_trunc('month', p_today)::date
                          + (least(p_due_day, extract(day from (date_trunc('month', p_today) + interval '1 month - 1 day'))::int) - 1)) as this_month,
                       (date_trunc('month', p_today + interval '1 month')::date
                          + (least(p_due_day, extract(day from (date_trunc('month', p_today + interval '1 month') + interval '1 month - 1 day'))::int) - 1)) as next_month
              ) m
        )
    end
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Creating and changing a debt
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.create_debt(
    p_name text,
    p_creditor text,
    p_starting_balance bigint,
    p_minimum_payment bigint default null,
    p_due_day integer default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_name text := btrim(coalesce(p_name, ''));
    v_creditor text := nullif(btrim(coalesce(p_creditor, '')), '');
    v_id uuid;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if length(v_name) < 1 or length(v_name) > 80 or length(coalesce(v_creditor, '')) > 80 then
        raise exception 'INVALID_NAME' using errcode = '22023';
    end if;
    if p_starting_balance is null or p_starting_balance <= 0 or p_starting_balance > 999999999999999
       or (p_minimum_payment is not null and (p_minimum_payment <= 0 or p_minimum_payment > 999999999999999)) then
        raise exception 'INVALID_AMOUNT' using errcode = '22023';
    end if;
    if p_due_day is not null and (p_due_day < 1 or p_due_day > 31) then
        raise exception 'INVALID_DUE_DAY' using errcode = '22023';
    end if;
    if (select count(*) from public.debts where user_id = v_user_id and not is_archived) >= 50 then
        raise exception 'TOO_MANY_DEBTS' using errcode = '54000';
    end if;

    insert into public.debts (user_id, name, creditor, starting_balance, minimum_payment, due_day)
    values (v_user_id, v_name, v_creditor, p_starting_balance, p_minimum_payment, p_due_day)
    returning id into v_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', 'debt.created', 'debt', v_id,
            jsonb_build_object('starting_balance', p_starting_balance));
    return v_id;
end;
$$;

create or replace function public.update_debt(
    p_id uuid,
    p_name text,
    p_creditor text,
    p_starting_balance bigint,
    p_minimum_payment bigint default null,
    p_due_day integer default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_debt public.debts%rowtype;
    v_name text := btrim(coalesce(p_name, ''));
    v_creditor text := nullif(btrim(coalesce(p_creditor, '')), '');
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if length(v_name) < 1 or length(v_name) > 80 or length(coalesce(v_creditor, '')) > 80 then
        raise exception 'INVALID_NAME' using errcode = '22023';
    end if;
    if p_starting_balance is null or p_starting_balance <= 0 or p_starting_balance > 999999999999999
       or (p_minimum_payment is not null and (p_minimum_payment <= 0 or p_minimum_payment > 999999999999999)) then
        raise exception 'INVALID_AMOUNT' using errcode = '22023';
    end if;
    if p_due_day is not null and (p_due_day < 1 or p_due_day > 31) then
        raise exception 'INVALID_DUE_DAY' using errcode = '22023';
    end if;
    select * into v_debt from public.debts where id = p_id and user_id = v_user_id for update;
    if not found then
        raise exception 'DEBT_NOT_FOUND' using errcode = '42501';
    end if;
    if v_debt.is_archived then
        raise exception 'DEBT_ARCHIVED' using errcode = '23514';
    end if;
    if p_starting_balance < public.debt_principal_paid(p_id, v_user_id) then
        raise exception 'DEBT_BALANCE_BELOW_PAID' using errcode = '23514';
    end if;

    update public.debts
       set name = v_name, creditor = v_creditor, starting_balance = p_starting_balance,
           minimum_payment = p_minimum_payment, due_day = p_due_day
     where id = p_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', 'debt.updated', 'debt', p_id,
            jsonb_build_object('starting_balance', p_starting_balance,
                               'previous_starting_balance', v_debt.starting_balance));
end;
$$;

create or replace function public.set_debt_archived(p_id uuid, p_archived boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_debt public.debts%rowtype;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_archived is null then
        raise exception 'INVALID_ARGUMENT' using errcode = '22023';
    end if;
    select * into v_debt from public.debts where id = p_id and user_id = v_user_id for update;
    if not found then
        raise exception 'DEBT_NOT_FOUND' using errcode = '42501';
    end if;
    if v_debt.is_archived = p_archived then
        return;
    end if;
    if not p_archived
       and (select count(*) from public.debts where user_id = v_user_id and not is_archived) >= 50 then
        raise exception 'TOO_MANY_DEBTS' using errcode = '54000';
    end if;
    update public.debts set is_archived = p_archived where id = p_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', case when p_archived then 'debt.archived' else 'debt.unarchived' end,
            'debt', p_id, '{}'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Payments
-- ---------------------------------------------------------------------------------------------------------

-- Records a payment: one ledger expense for principal + interest + fee, and its split. Retrying with the same
-- operation id returns the same payment; the same id with different details is refused.
create or replace function public.record_debt_payment(
    p_operation_id uuid,
    p_debt_id uuid,
    p_account_id uuid,
    p_principal bigint,
    p_interest bigint,
    p_fee bigint,
    p_paid_on date,
    p_note text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_debt public.debts%rowtype;
    v_existing public.debt_payments%rowtype;
    v_tz text;
    v_today date;
    v_note text := nullif(btrim(coalesce(p_note, '')), '');
    v_total bigint;
    v_tx uuid;
    v_id uuid;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_operation_id is null then
        raise exception 'OPERATION_ID_REQUIRED' using errcode = '22023';
    end if;
    if p_principal is null or p_interest is null or p_fee is null
       or p_principal < 0 or p_interest < 0 or p_fee < 0
       or p_principal + p_interest + p_fee <= 0
       or p_principal + p_interest + p_fee > 999999999999999 then
        raise exception 'INVALID_AMOUNT' using errcode = '22023';
    end if;
    v_total := p_principal + p_interest + p_fee;
    if length(coalesce(v_note, '')) > 200 then
        raise exception 'INPUT_TOO_LONG' using errcode = '22001';
    end if;
    v_today := public.recurring_today(v_user_id);
    if p_paid_on is null or p_paid_on < date '2000-01-01' or p_paid_on > v_today then
        raise exception 'INVALID_DATE' using errcode = '22023';
    end if;

    -- Lock the debt first so that concurrent payments and replays are handled one at a time.
    select * into v_debt from public.debts where id = p_debt_id and user_id = v_user_id for update;
    if not found then
        raise exception 'DEBT_NOT_FOUND' using errcode = '42501';
    end if;

    select * into v_existing from public.debt_payments
     where user_id = v_user_id and operation_id = p_operation_id;
    if found then
        if v_existing.debt_id <> p_debt_id or v_existing.principal <> p_principal
           or v_existing.interest <> p_interest or v_existing.fee <> p_fee
           or v_existing.paid_on <> p_paid_on then
            raise exception 'IDEMPOTENCY_KEY_REUSED' using errcode = '22023';
        end if;
        return v_existing.id;
    end if;

    if v_debt.is_archived then
        raise exception 'DEBT_ARCHIVED' using errcode = '23514';
    end if;
    if p_principal > public.debt_balance(p_debt_id, v_user_id) then
        raise exception 'DEBT_OVERPAYMENT' using errcode = '23514';
    end if;

    select coalesce(timezone, 'Africa/Kigali') into v_tz from public.profiles where id = v_user_id;
    v_tz := coalesce(v_tz, 'Africa/Kigali');

    -- The same operation id drives the ledger entry, so a replay can never post a second expense.
    v_tx := public.post_transaction(
        p_operation_id,
        p_account_id,
        v_total,
        'expense',
        coalesce(v_note, 'Payment: ' || v_debt.name),
        ((p_paid_on::timestamp + time '12:00') at time zone v_tz)
    );

    insert into public.debt_payments (
        user_id, debt_id, principal, interest, fee, paid_on, note, transaction_id, operation_id
    )
    values (
        v_user_id, p_debt_id, p_principal, p_interest, p_fee, p_paid_on, v_note, v_tx, p_operation_id
    )
    returning id into v_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', 'debt.payment', 'debt', p_debt_id,
            jsonb_build_object('payment_id', v_id, 'principal', p_principal, 'interest', p_interest,
                               'fee', p_fee, 'transaction_id', v_tx));
    return v_id;
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------------------------------------

-- Every debt with its balance and totals. Archived debts are included (flagged) so the app can show or hide them.
create or replace function public.get_debts()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_today date;
    v_debts jsonb;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    v_today := public.recurring_today(v_user_id);

    select coalesce(jsonb_agg(row_to_json(x)::jsonb
               order by x.is_archived, x.is_paid_off, x.next_due_date nulls last, x.name, x.id), '[]'::jsonb)
      into v_debts
      from (
        select d.id,
               d.name,
               d.creditor,
               d.starting_balance,
               d.minimum_payment,
               d.due_day,
               d.is_archived,
               b.balance,
               (b.balance <= 0) as is_paid_off,
               n.next_due_date,
               case when n.next_due_date is null then null else (n.next_due_date - v_today) end as days_until_due,
               t.principal_paid,
               t.interest_paid,
               t.fees_paid,
               t.last_payment_on
          from public.debts d
          cross join lateral (select public.debt_balance(d.id, d.user_id) as balance) b
          cross join lateral (select public.debt_next_due(d.due_day, v_today) as next_due_date) n
          cross join lateral (
              select coalesce(sum(p.principal), 0)::bigint as principal_paid,
                     coalesce(sum(p.interest), 0)::bigint as interest_paid,
                     coalesce(sum(p.fee), 0)::bigint as fees_paid,
                     max(p.paid_on) as last_payment_on
                from public.debt_payments p
               where p.debt_id = d.id and p.user_id = d.user_id
                 and public.debt_payment_counts(p.transaction_id, p.user_id)
          ) t
         where d.user_id = v_user_id
      ) x;

    return jsonb_build_object('today', v_today, 'debts', v_debts);
end;
$$;

-- The payments of one debt, newest first. A payment whose ledger entry was reversed is listed but flagged as no
-- longer counting.
create or replace function public.get_debt_payments(p_debt_id uuid, p_limit integer default 100)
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
    if not exists (select 1 from public.debts where id = p_debt_id and user_id = v_user_id) then
        raise exception 'DEBT_NOT_FOUND' using errcode = '42501';
    end if;

    return coalesce((
        select jsonb_agg(jsonb_build_object(
                   'id', p.id,
                   'principal', p.principal,
                   'interest', p.interest,
                   'fee', p.fee,
                   'total', p.principal + p.interest + p.fee,
                   'paid_on', p.paid_on,
                   'note', p.note,
                   'transaction_id', p.transaction_id,
                   'counts', public.debt_payment_counts(p.transaction_id, p.user_id)
               ) order by p.paid_on desc, p.seq desc)
          from (
            select * from public.debt_payments
             where debt_id = p_debt_id and user_id = v_user_id
             order by paid_on desc, seq desc
             limit least(greatest(coalesce(p_limit, 100), 1), 500)
          ) p
    ), '[]'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Permissions
-- ---------------------------------------------------------------------------------------------------------
revoke execute on function public.debt_payment_counts(uuid, uuid) from public, anon, authenticated;
revoke execute on function public.debt_principal_paid(uuid, uuid) from public, anon, authenticated;
revoke execute on function public.debt_balance(uuid, uuid) from public, anon, authenticated;
revoke execute on function public.debt_next_due(integer, date) from public, anon, authenticated;

revoke execute on function public.create_debt(text, text, bigint, bigint, integer) from public, anon;
revoke execute on function public.update_debt(uuid, text, text, bigint, bigint, integer) from public, anon;
revoke execute on function public.set_debt_archived(uuid, boolean) from public, anon;
revoke execute on function public.record_debt_payment(uuid, uuid, uuid, bigint, bigint, bigint, date, text) from public, anon;
revoke execute on function public.get_debts() from public, anon;
revoke execute on function public.get_debt_payments(uuid, integer) from public, anon;

grant execute on function public.create_debt(text, text, bigint, bigint, integer) to authenticated;
grant execute on function public.update_debt(uuid, text, text, bigint, bigint, integer) to authenticated;
grant execute on function public.set_debt_archived(uuid, boolean) to authenticated;
grant execute on function public.record_debt_payment(uuid, uuid, uuid, bigint, bigint, bigint, date, text) to authenticated;
grant execute on function public.get_debts() to authenticated;
grant execute on function public.get_debt_payments(uuid, integer) to authenticated;
