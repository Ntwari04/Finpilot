-- FinPilot: in-app notifications and reminders (PRD 6.9; TDS 11 "Realtime and notifications").
--
-- Rules implemented here, in one place:
--   * A notification is a durable RECORD in the database. It is the source of truth; a push message (a later step,
--     needing a Firebase project and a device) is only a copy of a record, sent no earlier than push_after.
--   * Records are created by generate_notifications() from what is already known: bills due soon or overdue, debt
--     payments due soon, savings-goal target dates coming up. It can be called any number of times: each reminder has
--     a dedupe key, so the same reminder is never created twice (idempotent).
--   * Preferences decide which kinds are created and how many days ahead. Quiet hours do not hide a record from the
--     in-app inbox; they only move push_after to the end of the quiet period.
--   * A bill's reminder is skipped when it is already paid in full or skipped; a debt's when it is paid off, archived,
--     or a payment was already made since the previous due date; a goal's when it is complete or archived.
--   * Nothing here posts a transaction or changes a balance. Notifications can only be marked read by the person.
--   * While account deletion is pending nothing new is generated and nothing can be changed; reading still works.

-- ---------------------------------------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------------------------------------
create table public.notification_preferences (
    user_id uuid primary key references auth.users(id) on delete cascade,
    bills_enabled boolean not null default true,
    debts_enabled boolean not null default true,
    goals_enabled boolean not null default true,
    -- How many days before a due date the reminder appears (0 = on the day).
    lead_days smallint not null default 3 check (lead_days between 0 and 14),
    quiet_hours_enabled boolean not null default false,
    -- Local times in the profile's time zone; the period may run past midnight.
    quiet_start time not null default time '21:00',
    quiet_end time not null default time '07:00',
    check (quiet_start <> quiet_end),
    updated_at timestamptz not null default now()
);

create table public.notifications (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    kind text not null check (kind in ('bill_due', 'bill_overdue', 'debt_due', 'goal_due')),
    title text not null check (length(title) between 1 and 120),
    body text not null check (length(body) between 1 and 400),
    entity_type text not null check (entity_type in ('recurring_occurrence', 'debt', 'savings_goal')),
    entity_id uuid not null,
    due_on date,
    -- One reminder per thing and date: generating again never creates it a second time.
    dedupe_key text not null check (length(dedupe_key) between 1 and 200),
    created_at timestamptz not null default now(),
    -- A push copy must not be sent before this time (quiet hours).
    push_after timestamptz not null default now(),
    read_at timestamptz,
    unique (user_id, dedupe_key)
);

create index notifications_user_idx on public.notifications (user_id, created_at desc);

alter table public.notification_preferences enable row level security;
alter table public.notifications enable row level security;

create policy notification_preferences_select_own on public.notification_preferences for select to authenticated
using (user_id = (select auth.uid()));
create policy notifications_select_own on public.notifications for select to authenticated
using (user_id = (select auth.uid()));

revoke all on public.notification_preferences from anon, authenticated;
revoke all on public.notifications from anon, authenticated;
grant select on public.notification_preferences to authenticated;
grant select on public.notifications to authenticated;

create trigger notification_preferences_set_updated_at before update on public.notification_preferences
for each row execute function public.set_updated_at();

create trigger notification_preferences_block_pending_deletion
before insert or update or delete on public.notification_preferences
for each row execute function public.block_plan_writes_when_deletion_pending();
create trigger notifications_block_pending_deletion
before insert or update or delete on public.notifications
for each row execute function public.block_plan_writes_when_deletion_pending();

-- ---------------------------------------------------------------------------------------------------------
-- Internal helpers (not callable by clients)
-- ---------------------------------------------------------------------------------------------------------

-- "RWF 80,000"
create or replace function public.notification_money(p_amount bigint)
returns text
language sql
immutable
set search_path = ''
as $$
    select 'RWF ' || to_char(p_amount, 'FM999,999,999,999,999')
$$;

-- When a push copy may be sent: now, unless it falls in the person's quiet hours, then the end of them.
create or replace function public.notification_push_time(p_user_id uuid, p_at timestamptz)
returns timestamptz
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_pref public.notification_preferences%rowtype;
    v_tz text;
    v_local timestamp;
    v_time time;
    v_in_quiet boolean;
    v_day date;
begin
    select * into v_pref from public.notification_preferences where user_id = p_user_id;
    if not found or not v_pref.quiet_hours_enabled then
        return p_at;
    end if;
    select coalesce(timezone, 'Africa/Kigali') into v_tz from public.profiles where id = p_user_id;
    v_tz := coalesce(v_tz, 'Africa/Kigali');
    v_local := p_at at time zone v_tz;
    v_time := v_local::time;
    if v_pref.quiet_start < v_pref.quiet_end then
        v_in_quiet := v_time >= v_pref.quiet_start and v_time < v_pref.quiet_end;
        v_day := v_local::date;
    else
        v_in_quiet := v_time >= v_pref.quiet_start or v_time < v_pref.quiet_end;
        v_day := case when v_time >= v_pref.quiet_start then v_local::date + 1 else v_local::date end;
    end if;
    if not v_in_quiet then
        return p_at;
    end if;
    return (v_day + v_pref.quiet_end) at time zone v_tz;
end;
$$;

-- The preferences in force (the defaults when none were saved).
create or replace function public.notification_prefs(p_user_id uuid)
returns public.notification_preferences
language sql
stable
security definer
set search_path = ''
as $$
    select coalesce(
        (select p from public.notification_preferences p where p.user_id = p_user_id),
        row(p_user_id, true, true, true, 3::smallint, false, time '21:00', time '07:00', now())::public.notification_preferences
    )
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Generating reminders
-- ---------------------------------------------------------------------------------------------------------

-- Creates the reminders that are due for one person and returns how many were new. Safe to call repeatedly.
create or replace function public.generate_notifications_for(p_user_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_prefs public.notification_preferences;
    v_today date;
    v_push timestamptz;
    v_new integer := 0;
    v_n integer;
begin
    if exists (select 1 from public.profiles where id = p_user_id and deletion_scheduled_for is not null) then
        return 0;
    end if;
    v_prefs := public.notification_prefs(p_user_id);
    v_today := public.recurring_today(p_user_id);
    v_push := public.notification_push_time(p_user_id, now());

    -- Bills coming up: open, active schedule, not yet paid in full, due within the lead time (including today).
    if v_prefs.bills_enabled then
        insert into public.notifications (user_id, kind, title, body, entity_type, entity_id, due_on, dedupe_key, push_after)
        select o.user_id, 'bill_due',
               i.name || case when o.due_date = v_today then ' is due today'
                              when o.due_date = v_today + 1 then ' is due tomorrow'
                              else ' is due in ' || (o.due_date - v_today) || ' days' end,
               public.notification_money(o.expected_amount - paid.amount) || ' to pay by '
                   || to_char(o.due_date, 'FMDD Mon YYYY') || '.',
               'recurring_occurrence', o.id, o.due_date, 'bill_due:' || o.id, v_push
          from public.recurring_occurrences o
          join public.recurring_items i on i.id = o.item_id and i.user_id = o.user_id
          cross join lateral (select public.recurring_paid_amount(o.id, o.user_id) as amount) paid
         where o.user_id = p_user_id and i.kind = 'bill' and i.status = 'active' and o.state = 'open'
           and o.due_date between v_today and v_today + v_prefs.lead_days
           and paid.amount < o.expected_amount
        on conflict (user_id, dedupe_key) do nothing;
        get diagnostics v_n = row_count;
        v_new := v_new + v_n;

        -- Bills that are past due and still not paid in full (only the last 30 days, so old history is not revived).
        insert into public.notifications (user_id, kind, title, body, entity_type, entity_id, due_on, dedupe_key, push_after)
        select o.user_id, 'bill_overdue',
               i.name || ' is overdue',
               public.notification_money(o.expected_amount - paid.amount) || ' was due on '
                   || to_char(o.due_date, 'FMDD Mon YYYY') || '.',
               'recurring_occurrence', o.id, o.due_date, 'bill_overdue:' || o.id, v_push
          from public.recurring_occurrences o
          join public.recurring_items i on i.id = o.item_id and i.user_id = o.user_id
          cross join lateral (select public.recurring_paid_amount(o.id, o.user_id) as amount) paid
         where o.user_id = p_user_id and i.kind = 'bill' and i.status = 'active' and o.state = 'open'
           and o.due_date < v_today and o.due_date >= v_today - 30
           and paid.amount < o.expected_amount
        on conflict (user_id, dedupe_key) do nothing;
        get diagnostics v_n = row_count;
        v_new := v_new + v_n;
    end if;

    -- Debt payments coming up: still owing, not archived, and nothing paid since the previous due date.
    if v_prefs.debts_enabled then
        insert into public.notifications (user_id, kind, title, body, entity_type, entity_id, due_on, dedupe_key, push_after)
        select d.user_id, 'debt_due',
               'Payment on ' || d.name || case when x.next_due = v_today then ' is due today'
                                               when x.next_due = v_today + 1 then ' is due tomorrow'
                                               else ' is due in ' || (x.next_due - v_today) || ' days' end,
               case when d.minimum_payment is null
                    then public.notification_money(bal.amount) || ' still owed.'
                    else 'Minimum ' || public.notification_money(d.minimum_payment) || '; '
                         || public.notification_money(bal.amount) || ' still owed.' end,
               'debt', d.id, x.next_due, 'debt_due:' || d.id || ':' || x.next_due, v_push
          from public.debts d
          cross join lateral (select public.debt_next_due(d.due_day, v_today) as next_due) x
          cross join lateral (select public.debt_balance(d.id, d.user_id) as amount) bal
         where d.user_id = p_user_id and not d.is_archived and d.due_day is not null
           and bal.amount > 0
           and x.next_due between v_today and v_today + v_prefs.lead_days
           and not exists (
               select 1 from public.debt_payments p
                where p.debt_id = d.id and p.user_id = d.user_id
                  and p.paid_on > (x.next_due - interval '1 month')::date
                  and public.debt_payment_counts(p.transaction_id, p.user_id)
           )
        on conflict (user_id, dedupe_key) do nothing;
        get diagnostics v_n = row_count;
        v_new := v_new + v_n;
    end if;

    -- Savings goals whose target date is coming up and which are not complete.
    if v_prefs.goals_enabled then
        insert into public.notifications (user_id, kind, title, body, entity_type, entity_id, due_on, dedupe_key, push_after)
        select g.user_id, 'goal_due',
               g.name || ' target date ' || case when g.target_date = v_today then 'is today'
                                                  when g.target_date = v_today + 1 then 'is tomorrow'
                                                  else 'is in ' || (g.target_date - v_today) || ' days' end,
               public.notification_money(greatest(g.target_amount - s.saved, 0)) || ' still to set aside.',
               'savings_goal', g.id, g.target_date, 'goal_due:' || g.id || ':' || g.target_date, v_push
          from public.savings_goals g
          cross join lateral (select public.goal_saved_amount(g.id, g.user_id) as saved) s
         where g.user_id = p_user_id and not g.is_archived and g.target_date is not null
           and g.target_date between v_today and v_today + v_prefs.lead_days
           and s.saved < g.target_amount
        on conflict (user_id, dedupe_key) do nothing;
        get diagnostics v_n = row_count;
        v_new := v_new + v_n;
    end if;

    return v_new;
end;
$$;

-- The app calls this when it opens or refreshes; a scheduler can call generate_all_notifications() instead.
create or replace function public.generate_my_notifications()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
    if auth.uid() is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    return public.generate_notifications_for(auth.uid());
end;
$$;

-- For a trusted server-side scheduler (service role) only: every person with an account.
create or replace function public.generate_all_notifications()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user uuid;
    v_total integer := 0;
begin
    for v_user in select id from public.profiles where deletion_scheduled_for is null loop
        v_total := v_total + public.generate_notifications_for(v_user);
    end loop;
    return v_total;
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Reading and marking read
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.get_notifications(p_limit integer default 100)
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
    return jsonb_build_object(
        'unread', (select count(*) from public.notifications where user_id = v_user_id and read_at is null),
        'items', coalesce((
            select jsonb_agg(jsonb_build_object(
                       'id', n.id,
                       'kind', n.kind,
                       'title', n.title,
                       'body', n.body,
                       'entity_type', n.entity_type,
                       'entity_id', n.entity_id,
                       'due_on', n.due_on,
                       'created_at', n.created_at,
                       'is_read', n.read_at is not null
                   ) order by n.created_at desc, n.id)
              from (
                select * from public.notifications
                 where user_id = v_user_id
                 order by created_at desc, id
                 limit least(greatest(coalesce(p_limit, 100), 1), 200)
              ) n
        ), '[]'::jsonb)
    );
end;
$$;

create or replace function public.mark_notification_read(p_id uuid)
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
    update public.notifications set read_at = coalesce(read_at, now())
     where id = p_id and user_id = v_user_id;
    if not found then
        raise exception 'NOTIFICATION_NOT_FOUND' using errcode = '42501';
    end if;
end;
$$;

create or replace function public.mark_all_notifications_read()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_n integer;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    update public.notifications set read_at = now() where user_id = v_user_id and read_at is null;
    get diagnostics v_n = row_count;
    return v_n;
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Preferences
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.get_notification_preferences()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_p public.notification_preferences;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    v_p := public.notification_prefs(v_user_id);
    return jsonb_build_object(
        'bills_enabled', v_p.bills_enabled,
        'debts_enabled', v_p.debts_enabled,
        'goals_enabled', v_p.goals_enabled,
        'lead_days', v_p.lead_days,
        'quiet_hours_enabled', v_p.quiet_hours_enabled,
        'quiet_start', to_char(v_p.quiet_start, 'HH24:MI'),
        'quiet_end', to_char(v_p.quiet_end, 'HH24:MI')
    );
end;
$$;

create or replace function public.set_notification_preferences(
    p_bills_enabled boolean,
    p_debts_enabled boolean,
    p_goals_enabled boolean,
    p_lead_days integer,
    p_quiet_hours_enabled boolean,
    p_quiet_start time,
    p_quiet_end time
)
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
    if p_bills_enabled is null or p_debts_enabled is null or p_goals_enabled is null
       or p_quiet_hours_enabled is null then
        raise exception 'INVALID_ARGUMENT' using errcode = '22023';
    end if;
    if p_lead_days is null or p_lead_days < 0 or p_lead_days > 14 then
        raise exception 'INVALID_LEAD_DAYS' using errcode = '22023';
    end if;
    if p_quiet_start is null or p_quiet_end is null or p_quiet_start = p_quiet_end then
        raise exception 'INVALID_QUIET_HOURS' using errcode = '22023';
    end if;

    insert into public.notification_preferences (
        user_id, bills_enabled, debts_enabled, goals_enabled, lead_days,
        quiet_hours_enabled, quiet_start, quiet_end
    )
    values (
        v_user_id, p_bills_enabled, p_debts_enabled, p_goals_enabled, p_lead_days,
        p_quiet_hours_enabled, p_quiet_start, p_quiet_end
    )
    on conflict (user_id) do update
       set bills_enabled = excluded.bills_enabled,
           debts_enabled = excluded.debts_enabled,
           goals_enabled = excluded.goals_enabled,
           lead_days = excluded.lead_days,
           quiet_hours_enabled = excluded.quiet_hours_enabled,
           quiet_start = excluded.quiet_start,
           quiet_end = excluded.quiet_end;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', 'notification_preferences.updated', 'notification_preferences', v_user_id,
            jsonb_build_object('lead_days', p_lead_days, 'quiet_hours_enabled', p_quiet_hours_enabled));
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Permissions
-- ---------------------------------------------------------------------------------------------------------
revoke execute on function public.notification_money(bigint) from public, anon, authenticated;
revoke execute on function public.notification_push_time(uuid, timestamptz) from public, anon, authenticated;
revoke execute on function public.notification_prefs(uuid) from public, anon, authenticated;
revoke execute on function public.generate_notifications_for(uuid) from public, anon, authenticated;
-- The all-users generator is for the service role only.
revoke execute on function public.generate_all_notifications() from public, anon, authenticated;

revoke execute on function public.generate_my_notifications() from public, anon;
revoke execute on function public.get_notifications(integer) from public, anon;
revoke execute on function public.mark_notification_read(uuid) from public, anon;
revoke execute on function public.mark_all_notifications_read() from public, anon;
revoke execute on function public.get_notification_preferences() from public, anon;
revoke execute on function public.set_notification_preferences(boolean, boolean, boolean, integer, boolean, time, time) from public, anon;

grant execute on function public.generate_my_notifications() to authenticated;
grant execute on function public.get_notifications(integer) to authenticated;
grant execute on function public.mark_notification_read(uuid) to authenticated;
grant execute on function public.mark_all_notifications_read() to authenticated;
grant execute on function public.get_notification_preferences() to authenticated;
grant execute on function public.set_notification_preferences(boolean, boolean, boolean, integer, boolean, time, time) to authenticated;
