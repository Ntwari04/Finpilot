-- FinPilot: CSV statement import (PRD 6.3 / 7, TDS 8).
--
-- The app parses and validates the file, then sends normalised rows to import_csv_batch(), which:
--   * validates every row again (the server never trusts the client's parsing),
--   * detects duplicates with a stable reference (bank transaction id when mapped, otherwise a fingerprint of
--     account + date + type + amount + description + occurrence within the file), so re-importing a file or an
--     overlapping statement never double-posts, while two genuinely identical rows in one file both import,
--   * posts all new rows atomically (source 'csv', linked to an import batch) or none,
--   * reports duplicates and rejected rows explicitly instead of silently dropping them,
--   * supports a dry run that returns the same report without writing anything,
--   * is idempotent on its operation id.
-- post_transaction still refuses source 'csv' from clients; this function is the only client-reachable path.

-- Replayable results for operations that return more than an id.
alter table public.operation_log add column result jsonb;

create table public.import_batches (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    account_id uuid not null,
    file_name text not null check (length(file_name) between 1 and 200),
    file_hash text not null check (file_hash ~ '^[0-9a-f]{64}$'),
    total_rows integer not null check (total_rows >= 0),
    imported_count integer not null check (imported_count >= 0),
    duplicate_count integer not null check (duplicate_count >= 0),
    rejected_count integer not null check (rejected_count >= 0),
    created_at timestamptz not null default now(),
    unique (id, user_id),
    foreign key (account_id, user_id)
        references public.financial_accounts(id, user_id)
);

create index import_batches_user_account_idx
    on public.import_batches (user_id, account_id, created_at desc);
create index import_batches_user_hash_idx
    on public.import_batches (user_id, account_id, file_hash);

alter table public.import_batches enable row level security;
create policy import_batches_select_own
on public.import_batches for select
to authenticated
using (user_id = (select auth.uid()));

revoke all on public.import_batches from anon, authenticated;
grant select on public.import_batches to authenticated;

create trigger import_batches_append_only
before update or delete on public.import_batches
for each row execute function public.prevent_ledger_mutation();

-- A batch (even one that only reports duplicates) is a write: blocked while deletion is pending.
create trigger import_batches_block_pending_deletion
before insert on public.import_batches
for each row execute function public.block_writes_when_deletion_pending();

alter table public.transactions add column import_batch_id uuid;
alter table public.transactions
    add constraint transactions_import_batch_fk
    foreign key (import_batch_id, user_id)
    references public.import_batches(id, user_id);

create index transactions_import_batch_idx
    on public.transactions (import_batch_id) where import_batch_id is not null;

-- Row format (jsonb array of objects):
--   {"row": 12, "date": "2026-11-30", "amount": 5000, "type": "expense",
--    "description": "Market", "external_id": "TXN-123"}      -- row, description, external_id optional
-- Returns: {"dry_run": bool, "imported": n, "duplicates": [row,...],
--           "rejected": [{"row": n, "reason": "..."}], "batch_id": uuid|null}
create or replace function public.import_csv_batch(
    p_operation_id uuid,
    p_account_id uuid,
    p_file_name text,
    p_file_hash text,
    p_rows jsonb,
    p_allow_partial boolean default false,
    p_dry_run boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    c_max_rows constant integer := 2000;
    v_user_id uuid := auth.uid();
    v_account public.financial_accounts%rowtype;
    v_logged public.operation_log%rowtype;
    v_fingerprint text;
    v_inserted bigint;
    v_tz text;
    v_total integer;
    v_row jsonb;
    v_idx bigint;
    v_n integer;
    v_date date;
    v_amount bigint;
    v_type text;
    v_desc text;
    v_ext text;
    v_ts timestamptz;
    v_ref text;
    v_key text;
    v_occurrence integer;
    v_reason text;
    v_seen jsonb := '{}'::jsonb;
    v_valid jsonb := '[]'::jsonb;
    v_rejected jsonb := '[]'::jsonb;
    v_duplicates jsonb := '[]'::jsonb;
    v_batch_id uuid;
    v_result jsonb;
    v_item jsonb;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_operation_id is null then
        raise exception 'OPERATION_ID_REQUIRED' using errcode = '22023';
    end if;
    if p_rows is null or jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
        raise exception 'IMPORT_EMPTY' using errcode = '22023';
    end if;
    v_total := jsonb_array_length(p_rows);
    if v_total > c_max_rows then
        raise exception 'IMPORT_TOO_MANY_ROWS' using errcode = '22023';
    end if;
    if p_file_name is null or length(trim(p_file_name)) = 0 or length(p_file_name) > 200 then
        raise exception 'INPUT_TOO_LONG' using errcode = '22001';
    end if;
    if p_file_hash is null or p_file_hash !~ '^[0-9a-f]{64}$' then
        raise exception 'INVALID_FILE_HASH' using errcode = '22023';
    end if;

    v_fingerprint := md5(jsonb_build_array(
        p_account_id, p_file_name, p_file_hash, p_rows, coalesce(p_allow_partial, false))::text);

    -- Same serialisation point as every other write to the account.
    select * into v_account from public.financial_accounts
     where id = p_account_id and user_id = v_user_id
       for update;
    if not found then
        raise exception 'ACCOUNT_NOT_FOUND_OR_NOT_OWNED' using errcode = '42501';
    end if;

    if not p_dry_run then
        insert into public.operation_log (user_id, operation_id, operation_type, fingerprint)
        values (v_user_id, p_operation_id, 'import_csv_batch', v_fingerprint)
        on conflict (user_id, operation_id) do nothing;
        get diagnostics v_inserted = row_count;

        if v_inserted = 0 then
            select * into v_logged from public.operation_log
             where user_id = v_user_id and operation_id = p_operation_id;
            if v_logged.operation_type <> 'import_csv_batch'
               or v_logged.fingerprint <> v_fingerprint then
                raise exception 'IDEMPOTENCY_KEY_REUSED' using errcode = '22023';
            end if;
            return v_logged.result;
        end if;
    end if;

    if not v_account.is_active then
        raise exception 'ACCOUNT_ARCHIVED' using errcode = '23514';
    end if;

    select coalesce(timezone, 'Africa/Kigali') into v_tz
      from public.profiles where id = v_user_id;
    v_tz := coalesce(v_tz, 'Africa/Kigali');

    -- Pass 1: validate and classify every row without writing anything.
    for v_row, v_idx in
        select e.value, e.ordinality from jsonb_array_elements(p_rows) with ordinality as e
    loop
        v_n := v_idx::integer;
        v_reason := null;
        begin
            v_n := coalesce(nullif(v_row ->> 'row', '')::integer, v_idx::integer);
            v_date := (v_row ->> 'date')::date;
            v_amount := (v_row ->> 'amount')::bigint;
            v_type := v_row ->> 'type';
            v_desc := nullif(trim(coalesce(v_row ->> 'description', '')), '');
            v_ext := nullif(trim(coalesce(v_row ->> 'external_id', '')), '');
        exception when others then
            v_reason := 'invalid_row';
        end;

        if v_reason is null then
            if v_type is null or v_type not in ('income', 'expense', 'refund', 'fee', 'interest') then
                v_reason := 'invalid_type';
            elsif v_amount is null or v_amount < 1 or v_amount > 999999999999999 then
                v_reason := 'invalid_amount';
            elsif v_date is null or v_date < date '2000-01-01'
                  or v_date > ((now() at time zone v_tz)::date + 1) then
                v_reason := 'invalid_date';
            elsif v_desc is not null and length(v_desc) > 500 then
                v_reason := 'description_too_long';
            elsif v_ext is not null and length(v_ext) > 100 then
                v_reason := 'external_id_too_long';
            end if;
        end if;

        if v_reason is not null then
            v_rejected := v_rejected || jsonb_build_array(jsonb_build_object('row', v_n, 'reason', v_reason));
            continue;
        end if;

        if v_ext is not null then
            v_ref := 'csvid:' || p_account_id::text || ':' || v_ext;
            if v_seen ? v_ref then
                v_duplicates := v_duplicates || to_jsonb(v_n);   -- the same id twice in one file
                continue;
            end if;
            v_seen := v_seen || jsonb_build_object(v_ref, 1);
        else
            v_key := p_account_id::text || '|' || v_date::text || '|' || v_type || '|' || v_amount::text
                  || '|' || lower(regexp_replace(coalesce(v_desc, ''), '\s+', ' ', 'g'));
            v_occurrence := coalesce((v_seen ->> v_key)::integer, 0) + 1;
            v_seen := v_seen || jsonb_build_object(v_key, v_occurrence);
            v_ref := 'csv:' || encode(sha256(convert_to(v_key || '|' || v_occurrence::text, 'UTF8')), 'hex');
        end if;

        if exists (
            select 1 from public.transactions
             where user_id = v_user_id and source = 'csv' and source_reference = v_ref
        ) then
            v_duplicates := v_duplicates || to_jsonb(v_n);
            continue;
        end if;

        v_valid := v_valid || jsonb_build_array(jsonb_build_object(
            'row', v_n, 'idx', v_idx, 'date', v_date, 'amount', v_amount, 'type', v_type,
            'description', v_desc, 'reference', v_ref));
    end loop;

    if jsonb_array_length(v_rejected) > 0 and not coalesce(p_allow_partial, false) then
        raise exception 'IMPORT_HAS_INVALID_ROWS' using errcode = '22023';
    end if;

    v_result := jsonb_build_object(
        'dry_run', p_dry_run,
        'imported', jsonb_array_length(v_valid),
        'duplicates', v_duplicates,
        'rejected', v_rejected,
        'batch_id', null);

    if p_dry_run then
        return v_result;
    end if;

    -- Pass 2: record the batch, then post the new rows linked to it.
    insert into public.import_batches (
        user_id, account_id, file_name, file_hash,
        total_rows, imported_count, duplicate_count, rejected_count)
    values (
        v_user_id, p_account_id, trim(p_file_name), p_file_hash,
        v_total, jsonb_array_length(v_valid),
        jsonb_array_length(v_duplicates), jsonb_array_length(v_rejected))
    returning id into v_batch_id;

    for v_item in select value from jsonb_array_elements(v_valid)
    loop
        v_ts := ((v_item ->> 'date')::date + time '12:00') at time zone v_tz;
        insert into public.transactions (
            user_id, account_id, amount, currency, transaction_type, status,
            description, transaction_date, source, source_reference, idempotency_key,
            import_batch_id)
        values (
            v_user_id, p_account_id, (v_item ->> 'amount')::bigint, 'RWF',
            v_item ->> 'type', 'posted',
            v_item ->> 'description', v_ts, 'csv', v_item ->> 'reference',
            p_operation_id::text || ':row:' || (v_item ->> 'idx'),
            v_batch_id);
    end loop;

    v_result := v_result || jsonb_build_object('batch_id', v_batch_id);

    update public.operation_log
       set result_id = v_batch_id, result = v_result
     where user_id = v_user_id and operation_id = p_operation_id;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (
        v_user_id, 'user', 'import.committed', 'import_batch', v_batch_id,
        jsonb_build_object(
            'account_id', p_account_id, 'file_name', trim(p_file_name),
            'total_rows', v_total, 'imported', jsonb_array_length(v_valid),
            'duplicates', jsonb_array_length(v_duplicates),
            'rejected', jsonb_array_length(v_rejected)));

    return v_result;
end;
$$;

revoke execute on function public.import_csv_batch(uuid, uuid, text, text, jsonb, boolean, boolean) from public, anon;
grant execute on function public.import_csv_batch(uuid, uuid, text, text, jsonb, boolean, boolean) to authenticated;
