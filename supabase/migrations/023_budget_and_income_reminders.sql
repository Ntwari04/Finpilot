-- FinPilot: two more kinds of reminder (Phase 5 leftovers).
--
--   * Budget reminders: this month's spending in a budgeted category has reached 80% of what was assigned to it
--     ('budget_warning'), or has gone past it ('budget_over'). They are about the current month only, use the same
--     figures as the budget screen (budget_month_rows), and say how much is left or over.
--   * Expected-income reminders: a regular income is due within the lead time and has not been received yet
--     ('income_due'). The wording says "expected": it is a forecast, never money received (PRD forecast rule).
--
-- Same rules as the other reminders (migration 017): a durable record with a dedupe key, so generating again never
-- repeats one; preferences decide which kinds are created; quiet hours only move push_after; nothing here posts a
-- transaction or changes a balance; nothing is generated while account deletion is pending.

-- ---------------------------------------------------------------------------------------------------------
-- Wider kinds and a switch for each new kind
-- ---------------------------------------------------------------------------------------------------------
alter table public.notifications drop constraint notifications_kind_check;
alter table public.notifications add constraint notifications_kind_check
    check (kind in ('bill_due', 'bill_overdue', 'debt_due', 'goal_due', 'budget_warning', 'budget_over', 'income_due'));

alter table public.notifications drop constraint notifications_entity_type_check;
alter table public.notifications add constraint notifications_entity_type_check
    check (entity_type in ('recurring_occurrence', 'debt', 'savings_goal', 'budget_allocation'));

alter table public.notification_preferences add column budgets_enabled boolean not null default true;
alter table public.notification_preferences add column income_enabled boolean not null default true;

-- The defaults row has one more column per switch (they follow updated_at in the table's order).
create or replace function public.notification_prefs(p_user_id uuid)
returns public.notification_preferences
language sql
stable
security definer
set search_path = ''
as $$
    select coalesce(
        (select p from public.notification_preferences p where p.user_id = p_user_id),
        row(p_user_id, true, true, true, 3::smallint, false, time '21:00', time '07:00', now(), true, true)::public.notification_preferences
    )
$$;
revoke execute on function public.notification_prefs(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------
-- Generating: the earlier kinds are unchanged; the new ones are added by a second internal function that the
-- existing one calls, so every caller (the app, the scheduler) gets them.
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.generate_extra_notifications_for(p_user_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_prefs public.notification_preferences;
    v_today date;
    v_month date;
    v_tz text;
    v_from timestamptz;
    v_to timestamptz;
    v_push timestamptz;
    v_new integer := 0;
    v_n integer;
begin
    v_prefs := public.notification_prefs(p_user_id);
    v_today := public.recurring_today(p_user_id);
    v_push := public.notification_push_time(p_user_id, now());

    -- Budgets: the current month, each budgeted category at 80% or more of what was assigned.
    if v_prefs.budgets_enabled then
        v_month := date_trunc('month', v_today)::date;
        select coalesce(timezone, 'Africa/Kigali') into v_tz from public.profiles where id = p_user_id;
        v_tz := coalesce(v_tz, 'Africa/Kigali');
        v_from := v_month::timestamp at time zone v_tz;
        v_to := (v_month + interval '1 month')::timestamp at time zone v_tz;

        -- Over the assigned amount.
        insert into public.notifications (user_id, kind, title, body, entity_type, entity_id, due_on, dedupe_key, push_after)
        select p_user_id, 'budget_over',
               c.name || ' is over its plan',
               public.notification_money(s.spent - a.amount) || ' over the ' || public.notification_money(a.amount)
                   || ' assigned this month.',
               'budget_allocation', a.id, v_month, 'budget_over:' || a.id || ':' || v_month, v_push
          from public.budgets b
          join public.budget_allocations a on a.budget_id = b.id
          join public.categories c on c.id = a.category_id
          join lateral (
              select coalesce(sum(r.spend_delta), 0)::bigint as spent
                from public.budget_month_rows(p_user_id, v_from, v_to) r
               where r.category_id = a.category_id
          ) s on true
         where b.user_id = p_user_id and b.month = v_month
           and a.amount > 0 and s.spent > a.amount
        on conflict (user_id, dedupe_key) do nothing;
        get diagnostics v_n = row_count;
        v_new := v_new + v_n;

        -- At 80% or more but not over (a category already reported as over is not warned about as well).
        insert into public.notifications (user_id, kind, title, body, entity_type, entity_id, due_on, dedupe_key, push_after)
        select p_user_id, 'budget_warning',
               c.name || ' has used ' || (s.spent * 100 / a.amount) || '% of its plan',
               public.notification_money(a.amount - s.spent) || ' left of the ' || public.notification_money(a.amount)
                   || ' assigned this month.',
               'budget_allocation', a.id, v_month, 'budget_warning:' || a.id || ':' || v_month, v_push
          from public.budgets b
          join public.budget_allocations a on a.budget_id = b.id
          join public.categories c on c.id = a.category_id
          join lateral (
              select coalesce(sum(r.spend_delta), 0)::bigint as spent
                from public.budget_month_rows(p_user_id, v_from, v_to) r
               where r.category_id = a.category_id
          ) s on true
         where b.user_id = p_user_id and b.month = v_month
           and a.amount > 0 and s.spent * 100 >= a.amount * 80 and s.spent <= a.amount
        on conflict (user_id, dedupe_key) do nothing;
        get diagnostics v_n = row_count;
        v_new := v_new + v_n;
    end if;

    -- Expected income: open, active, not yet received in full, due within the lead time (including today).
    if v_prefs.income_enabled then
        insert into public.notifications (user_id, kind, title, body, entity_type, entity_id, due_on, dedupe_key, push_after)
        select o.user_id, 'income_due',
               i.name || ' is expected ' || case when o.due_date = v_today then 'today'
                                                  when o.due_date = v_today + 1 then 'tomorrow'
                                                  else 'in ' || (o.due_date - v_today) || ' days' end,
               'Expected ' || public.notification_money(o.expected_amount - paid.amount)
                   || ' on ' || to_char(o.due_date, 'FMDD Mon YYYY') || '. This is a forecast, not money received.',
               'recurring_occurrence', o.id, o.due_date, 'income_due:' || o.id, v_push
          from public.recurring_occurrences o
          join public.recurring_items i on i.id = o.item_id and i.user_id = o.user_id
          cross join lateral (select public.recurring_paid_amount(o.id, o.user_id) as amount) paid
         where o.user_id = p_user_id and i.kind = 'income' and i.status = 'active' and o.state = 'open'
           and o.due_date between v_today and v_today + v_prefs.lead_days
           and paid.amount < o.expected_amount
        on conflict (user_id, dedupe_key) do nothing;
        get diagnostics v_n = row_count;
        v_new := v_new + v_n;
    end if;

    return v_new;
end;
$$;
revoke execute on function public.generate_extra_notifications_for(uuid) from public, anon, authenticated;

-- generate_notifications_for keeps its body from 017; this wrapper adds the new kinds to its count. The original is
-- renamed so there is exactly one public entry point per caller (generate_my_notifications / generate_all_...).
alter function public.generate_notifications_for(uuid) rename to generate_basic_notifications_for;

create or replace function public.generate_notifications_for(p_user_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
    if exists (select 1 from public.profiles where id = p_user_id and deletion_scheduled_for is not null) then
        return 0;
    end if;
    return public.generate_basic_notifications_for(p_user_id) + public.generate_extra_notifications_for(p_user_id);
end;
$$;
revoke execute on function public.generate_basic_notifications_for(uuid) from public, anon, authenticated;
revoke execute on function public.generate_notifications_for(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------
-- Preferences: the two new switches. Seven-argument calls keep working (a missing switch keeps its value).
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
        'budgets_enabled', v_p.budgets_enabled,
        'income_enabled', v_p.income_enabled,
        'lead_days', v_p.lead_days,
        'quiet_hours_enabled', v_p.quiet_hours_enabled,
        'quiet_start', to_char(v_p.quiet_start, 'HH24:MI'),
        'quiet_end', to_char(v_p.quiet_end, 'HH24:MI')
    );
end;
$$;
revoke execute on function public.get_notification_preferences() from public, anon;
grant execute on function public.get_notification_preferences() to authenticated;

drop function public.set_notification_preferences(boolean, boolean, boolean, integer, boolean, time, time);

create or replace function public.set_notification_preferences(
    p_bills_enabled boolean,
    p_debts_enabled boolean,
    p_goals_enabled boolean,
    p_lead_days integer,
    p_quiet_hours_enabled boolean,
    p_quiet_start time,
    p_quiet_end time,
    p_budgets_enabled boolean default null,
    p_income_enabled boolean default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_current public.notification_preferences;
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

    v_current := public.notification_prefs(v_user_id);

    insert into public.notification_preferences (
        user_id, bills_enabled, debts_enabled, goals_enabled, lead_days,
        quiet_hours_enabled, quiet_start, quiet_end, budgets_enabled, income_enabled
    )
    values (
        v_user_id, p_bills_enabled, p_debts_enabled, p_goals_enabled, p_lead_days,
        p_quiet_hours_enabled, p_quiet_start, p_quiet_end,
        coalesce(p_budgets_enabled, v_current.budgets_enabled),
        coalesce(p_income_enabled, v_current.income_enabled)
    )
    on conflict (user_id) do update
       set bills_enabled = excluded.bills_enabled,
           debts_enabled = excluded.debts_enabled,
           goals_enabled = excluded.goals_enabled,
           lead_days = excluded.lead_days,
           quiet_hours_enabled = excluded.quiet_hours_enabled,
           quiet_start = excluded.quiet_start,
           quiet_end = excluded.quiet_end,
           budgets_enabled = excluded.budgets_enabled,
           income_enabled = excluded.income_enabled;

    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', 'notification_preferences.updated', 'notification_preferences', v_user_id,
            jsonb_build_object('lead_days', p_lead_days, 'quiet_hours_enabled', p_quiet_hours_enabled));
end;
$$;
revoke execute on function public.set_notification_preferences(boolean, boolean, boolean, integer, boolean, time, time, boolean, boolean) from public, anon;
grant execute on function public.set_notification_preferences(boolean, boolean, boolean, integer, boolean, time, time, boolean, boolean) to authenticated;

-- ---------------------------------------------------------------------------------------------------------
-- Lock-screen wording for the new kinds: as generic as the others (no names or amounts).
-- ---------------------------------------------------------------------------------------------------------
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
                    when 'budget_warning' then 'A budget is nearly used'
                    when 'budget_over' then 'A budget has gone over'
                    when 'income_due' then 'Income is expected soon'
                    else 'FinPilot reminder' end,
        'body', 'Open FinPilot to see the details.')
$$;
