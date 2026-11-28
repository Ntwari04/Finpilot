-- FinPilot: core schema
-- Requires Supabase auth schema and PostgreSQL 15+.

create extension if not exists pgcrypto;

create table if not exists public.profiles (
    id uuid primary key references auth.users(id) on delete cascade,
    full_name text not null default '',
    currency text not null default 'RWF' check (currency = 'RWF'),
    timezone text not null default 'Africa/Kigali',
    onboarding_completed boolean not null default false,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    insert into public.profiles (id, full_name)
    values (
        new.id,
        coalesce(new.raw_user_meta_data ->> 'full_name', '')
    )
    on conflict (id) do nothing;
    return new;
end;
$$;

drop trigger if exists on_auth_user_created_finpilot on auth.users;
create trigger on_auth_user_created_finpilot
after insert on auth.users
for each row execute function public.handle_new_user();

create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    new.updated_at = now();
    return new;
end;
$$;

create table if not exists public.financial_accounts (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    name text not null check (length(trim(name)) between 1 and 80),
    account_type text not null check (
        account_type in ('bank', 'mobile_money', 'cash', 'savings', 'investment', 'other')
    ),
    provider text,
    currency text not null default 'RWF' check (currency = 'RWF'),
    opening_balance bigint not null default 0,
    is_active boolean not null default true,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (id, user_id)
);

create table if not exists public.categories (
    id uuid primary key default gen_random_uuid(),
    user_id uuid references auth.users(id) on delete cascade,
    name text not null check (length(trim(name)) between 1 and 60),
    category_type text not null check (category_type in ('income', 'expense')),
    is_system boolean not null default false,
    created_at timestamptz not null default now(),
    check (
        (is_system = true and user_id is null)
        or
        (is_system = false and user_id is not null)
    ),
    unique (id, user_id)
);

create unique index if not exists categories_system_name_type_uq
on public.categories (lower(name), category_type)
where user_id is null;

create unique index if not exists categories_user_name_type_uq
on public.categories (user_id, lower(name), category_type)
where user_id is not null;

create table if not exists public.reconciliation_runs (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    account_id uuid not null,
    operation_id uuid not null,
    source text not null check (
        source in ('user_verified', 'csv_statement', 'provider_api')
    ),
    source_reference text,
    calculated_balance bigint not null,
    observed_balance bigint not null,
    difference bigint not null,
    status text not null check (
        status in ('reconciled', 'adjusted', 'review_required', 'failed')
    ),
    created_at timestamptz not null default now(),
    completed_at timestamptz,
    unique (id, user_id),
    unique (user_id, operation_id),
    foreign key (account_id, user_id)
        references public.financial_accounts(id, user_id)
);

create table if not exists public.transactions (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    account_id uuid not null,
    category_id uuid,
    amount bigint not null check (amount > 0),
    currency text not null default 'RWF' check (currency = 'RWF'),
    transaction_type text not null check (
        transaction_type in (
            'income',
            'expense',
            'transfer_in',
            'transfer_out',
            'refund',
            'fee',
            'interest',
            'reconciliation_adjustment',
            'reversal'
        )
    ),
    status text not null default 'posted' check (status in ('posted')),
    description text,
    transaction_date timestamptz not null,
    source text not null check (
        source in ('manual', 'csv', 'provider', 'system')
    ),
    source_reference text,
    idempotency_key text not null,
    adjustment_direction smallint,
    reversal_of_id uuid,
    reconciliation_run_id uuid,
    created_at timestamptz not null default now(),
    unique (id, user_id),
    unique (user_id, idempotency_key),
    foreign key (account_id, user_id)
        references public.financial_accounts(id, user_id),
    foreign key (reconciliation_run_id, user_id)
        references public.reconciliation_runs(id, user_id),
    foreign key (reversal_of_id, user_id)
        references public.transactions(id, user_id),
    check (
        (transaction_type = 'reconciliation_adjustment'
            and adjustment_direction in (-1, 1))
        or
        (transaction_type <> 'reconciliation_adjustment'
            and adjustment_direction is null)
    ),
    check (
        (transaction_type = 'reversal' and reversal_of_id is not null)
        or
        (transaction_type <> 'reversal' and reversal_of_id is null)
    )
);

create unique index if not exists transactions_one_reversal_per_original
on public.transactions (reversal_of_id)
where reversal_of_id is not null;

create table if not exists public.transaction_transfers (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    outgoing_transaction_id uuid not null,
    incoming_transaction_id uuid not null,
    created_at timestamptz not null default now(),
    unique (outgoing_transaction_id),
    unique (incoming_transaction_id),
    check (outgoing_transaction_id <> incoming_transaction_id),
    foreign key (outgoing_transaction_id, user_id)
        references public.transactions(id, user_id),
    foreign key (incoming_transaction_id, user_id)
        references public.transactions(id, user_id)
);

create table if not exists public.audit_logs (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    actor_type text not null check (actor_type in ('user', 'system', 'admin')),
    action text not null,
    entity_type text not null,
    entity_id uuid,
    details jsonb not null default '{}'::jsonb,
    created_at timestamptz not null default now()
);

drop trigger if exists financial_accounts_set_updated_at on public.financial_accounts;
create trigger financial_accounts_set_updated_at
before update on public.financial_accounts
for each row execute function public.set_updated_at();

drop trigger if exists profiles_set_updated_at on public.profiles;
create trigger profiles_set_updated_at
before update on public.profiles
for each row execute function public.set_updated_at();

-- Validate category ownership and semantic type at the database boundary.
create or replace function public.validate_transaction_category()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_category public.categories%rowtype;
begin
    if new.category_id is null then
        return new;
    end if;

    select *
      into v_category
      from public.categories
     where id = new.category_id;

    if not found then
        raise exception 'CATEGORY_NOT_FOUND' using errcode = '23503';
    end if;

    if v_category.user_id is not null and v_category.user_id <> new.user_id then
        raise exception 'CATEGORY_NOT_OWNED' using errcode = '42501';
    end if;

    if new.transaction_type in ('income', 'interest')
       and v_category.category_type <> 'income' then
        raise exception 'CATEGORY_TYPE_MISMATCH' using errcode = '23514';
    end if;

    if new.transaction_type in ('expense', 'fee', 'refund')
       and v_category.category_type <> 'expense' then
        raise exception 'CATEGORY_TYPE_MISMATCH' using errcode = '23514';
    end if;

    return new;
end;
$$;

drop trigger if exists transactions_validate_category on public.transactions;
create trigger transactions_validate_category
before insert or update of category_id, transaction_type, user_id
on public.transactions
for each row execute function public.validate_transaction_category();

-- A reversal must reference a posted non-transfer, non-reversal transaction
-- owned by the same user and on the same account.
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

    if v_original.transaction_type in ('transfer_in', 'transfer_out', 'reversal') then
        raise exception 'TRANSACTION_TYPE_CANNOT_BE_REVERSED_HERE' using errcode = '23514';
    end if;

    if v_original.account_id <> new.account_id
       or v_original.amount <> new.amount then
        raise exception 'REVERSAL_MUST_MATCH_ORIGINAL' using errcode = '23514';
    end if;

    return new;
end;
$$;

drop trigger if exists transactions_validate_reversal on public.transactions;
create trigger transactions_validate_reversal
before insert on public.transactions
for each row execute function public.validate_reversal();
