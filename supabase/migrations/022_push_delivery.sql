-- FinPilot: push delivery (PRD 6.9; TDS 11). The notification record stays the source of truth; a push message is only
-- a copy of one, sent by a server-side sender (the send-push Edge Function) through Firebase Cloud Messaging.
--
-- Rules implemented here:
--   * A phone registers a device token for the signed-in person. Tokens are never readable by clients (the app only
--     registers and removes its own). A token seen again under another person moves to that person, and anything not yet
--     sent for it under the old person is dropped, so a shared phone never delivers one person's reminder to another.
--   * The sender asks for work with claim_push_deliveries(): unread reminders whose push_after has passed (quiet hours),
--     created in the last 24 hours, for tokens that are enabled, for people not pending deletion. Each (reminder, token)
--     pair is delivered at most once: a delivery row is unique per pair, claimed with SKIP LOCKED so two senders never take
--     the same one, retried up to 3 times after a pause, and a token FCM reports as invalid is disabled.
--   * What the sender puts on the lock screen is generic text; the details stay in the app (see push_message()).
--   * Nothing here posts a transaction or changes a balance. All sender functions are service-role only.

create table public.device_tokens (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    token text not null unique check (length(token) between 20 and 4096),
    platform text not null check (platform in ('android', 'ios')),
    created_at timestamptz not null default now(),
    last_seen_at timestamptz not null default now(),
    disabled_at timestamptz
);
create index device_tokens_user_idx on public.device_tokens (user_id);

create table public.push_deliveries (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    notification_id uuid not null references public.notifications(id) on delete cascade,
    device_token_id uuid not null references public.device_tokens(id) on delete cascade,
    status text not null default 'pending' check (status in ('pending', 'claimed', 'sent', 'failed', 'invalid', 'skipped')),
    attempts smallint not null default 0,
    last_error text check (length(last_error) <= 500),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    sent_at timestamptz,
    unique (notification_id, device_token_id)
);
create index push_deliveries_work_idx on public.push_deliveries (status, updated_at);

alter table public.device_tokens enable row level security;
alter table public.push_deliveries enable row level security;
revoke all on public.device_tokens from anon, authenticated;
revoke all on public.push_deliveries from anon, authenticated;
-- No policies and no grants: clients reach these only through the functions below.

-- ---------------------------------------------------------------------------------------------------------
-- Client functions
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.register_device_token(p_token text, p_platform text default 'android')
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_token text := btrim(coalesce(p_token, ''));
    v_old uuid;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if length(v_token) < 20 or length(v_token) > 4096 then
        raise exception 'INVALID_TOKEN' using errcode = '22023';
    end if;
    if p_platform is null or p_platform not in ('android', 'ios') then
        raise exception 'INVALID_PLATFORM' using errcode = '22023';
    end if;

    select user_id into v_old from public.device_tokens where token = v_token;
    if found and v_old <> v_user_id then
        update public.push_deliveries set status = 'skipped', updated_at = now()
         where device_token_id = (select id from public.device_tokens where token = v_token)
           and status in ('pending', 'claimed', 'failed');
    end if;

    insert into public.device_tokens (user_id, token, platform) values (v_user_id, v_token, p_platform)
    on conflict (token) do update
       set user_id = excluded.user_id, platform = excluded.platform, last_seen_at = now(), disabled_at = null;

    -- At most 10 phones per person: the oldest are dropped.
    delete from public.device_tokens
     where user_id = v_user_id
       and id in (select id from public.device_tokens where user_id = v_user_id
                   order by last_seen_at desc, created_at desc offset 10);
end;
$$;

create or replace function public.unregister_device_token(p_token text)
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
    delete from public.device_tokens where token = btrim(coalesce(p_token, '')) and user_id = v_user_id;
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Sender functions (service role only)
-- ---------------------------------------------------------------------------------------------------------

-- What appears on the lock screen. Deliberately generic: amounts and names of bills and debts stay inside the app.
create or replace function public.push_message(p_kind text)
returns jsonb
language sql
immutable
set search_path = ''
as $$
    select jsonb_build_object(
        'title', case p_kind
                    when 'bill_overdue' then 'A bill is overdue'
                    when 'bill_due' then 'A bill is coming up'
                    when 'debt_due' then 'A debt payment is coming up'
                    when 'goal_due' then 'A savings goal date is coming up'
                    else 'FinPilot reminder' end,
        'body', 'Open FinPilot to see the details.')
$$;

create or replace function public.claim_push_deliveries(p_limit integer default 50)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 200);
    v_result jsonb;
begin
    -- Reminders read in the meantime, or whose person asked for deletion, are not sent.
    update public.push_deliveries d set status = 'skipped', updated_at = now()
     where d.status in ('pending', 'failed')
       and (exists (select 1 from public.notifications n where n.id = d.notification_id and n.read_at is not null)
            or exists (select 1 from public.profiles p where p.id = d.user_id and p.deletion_scheduled_for is not null));

    insert into public.push_deliveries (user_id, notification_id, device_token_id)
    select n.user_id, n.id, t.id
      from public.notifications n
      join public.device_tokens t on t.user_id = n.user_id and t.disabled_at is null
      join public.profiles p on p.id = n.user_id and p.deletion_scheduled_for is null
     where n.read_at is null and n.push_after <= now() and n.created_at > now() - interval '24 hours'
       and not exists (select 1 from public.push_deliveries x where x.notification_id = n.id and x.device_token_id = t.id)
     order by n.push_after, n.id, t.id
     limit v_limit
    on conflict (notification_id, device_token_id) do nothing;

    with picked as (
        select d.id from public.push_deliveries d
         where d.status = 'pending'
            or (d.status = 'failed' and d.attempts < 3 and d.updated_at < now() - interval '5 minutes')
            or (d.status = 'claimed' and d.attempts < 3 and d.updated_at < now() - interval '10 minutes')
         order by d.created_at, d.id
         limit v_limit
         for update skip locked
    ), claimed as (
        update public.push_deliveries d
           set status = 'claimed', attempts = d.attempts + 1, updated_at = now()
          from picked where d.id = picked.id
        returning d.id, d.notification_id, d.device_token_id, d.attempts
    )
    select coalesce(jsonb_agg(jsonb_build_object(
               'delivery_id', c.id,
               'token', t.token,
               'platform', t.platform,
               'notification_id', n.id,
               'kind', n.kind,
               'entity_type', n.entity_type,
               'entity_id', n.entity_id,
               'attempt', c.attempts) || public.push_message(n.kind) order by c.id), '[]'::jsonb)
      into v_result
      from claimed c
      join public.notifications n on n.id = c.notification_id
      join public.device_tokens t on t.id = c.device_token_id and t.disabled_at is null;
    return v_result;
end;
$$;

create or replace function public.complete_push_delivery(p_delivery_id uuid, p_outcome text, p_error text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_row public.push_deliveries%rowtype;
begin
    if p_outcome is null or p_outcome not in ('sent', 'failed', 'invalid_token') then
        raise exception 'INVALID_OUTCOME' using errcode = '22023';
    end if;
    select * into v_row from public.push_deliveries where id = p_delivery_id for update;
    if not found or v_row.status <> 'claimed' then
        raise exception 'DELIVERY_NOT_CLAIMED' using errcode = '22023';
    end if;
    update public.push_deliveries
       set status = case p_outcome when 'sent' then 'sent' when 'failed' then 'failed' else 'invalid' end,
           last_error = left(p_error, 500),
           sent_at = case when p_outcome = 'sent' then now() else sent_at end,
           updated_at = now()
     where id = p_delivery_id;
    if p_outcome = 'invalid_token' then
        update public.device_tokens set disabled_at = now() where id = v_row.device_token_id;
    end if;
end;
$$;

revoke execute on function public.register_device_token(text, text) from public, anon;
revoke execute on function public.unregister_device_token(text) from public, anon;
grant execute on function public.register_device_token(text, text) to authenticated;
grant execute on function public.unregister_device_token(text) to authenticated;

revoke execute on function public.push_message(text) from public, anon, authenticated;
revoke execute on function public.claim_push_deliveries(integer) from public, anon, authenticated;
revoke execute on function public.complete_push_delivery(uuid, text, text) from public, anon, authenticated;
grant execute on function public.claim_push_deliveries(integer) to service_role;
grant execute on function public.complete_push_delivery(uuid, text, text) to service_role;
grant execute on function public.generate_all_notifications() to service_role;
