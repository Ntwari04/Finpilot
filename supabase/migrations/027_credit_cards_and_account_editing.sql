-- FinPilot: credit card accounts and editing an account.
-- A card is an ordinary account whose balance is below zero by the amount owed, so purchases are expenses, paying it is
-- a transfer, and the total already subtracts it. Opening balance and currency stay fixed; the type can now be changed,
-- but only through update_account.

alter table public.financial_accounts drop constraint financial_accounts_account_type_check;
alter table public.financial_accounts add constraint financial_accounts_account_type_check
    check (account_type in ('bank', 'mobile_money', 'cash', 'savings', 'investment', 'credit_card', 'other'));
alter table public.financial_accounts
    add column credit_limit bigint check (credit_limit is null or (credit_limit > 0 and credit_limit <= 999999999999999)),
    add column due_day smallint check (due_day is null or due_day between 1 and 31),
    add constraint financial_accounts_card_fields
        check (account_type = 'credit_card' or (credit_limit is null and due_day is null));

-- Clients still have no column grant for account_type, so a direct update of it is refused as before.
create or replace function public.prevent_account_core_changes()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if new.id is distinct from old.id
       or new.user_id is distinct from old.user_id
       or new.opening_balance is distinct from old.opening_balance
       or new.currency is distinct from old.currency then
        raise exception 'ACCOUNT_CORE_FIELDS_IMMUTABLE' using errcode = '42501';
    end if;
    return new;
end;
$$;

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
    -- A credit card is meant to be below zero: that is what is owed.
    b.current_balance < 0 and b.account_type <> 'credit_card' as is_overdrawn
from (
    select
        a.id as account_id,
        a.user_id,
        a.name,
        a.currency,
        a.opening_balance,
        a.account_type,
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
    group by a.id, a.user_id, a.name, a.currency, a.opening_balance, a.account_type
) b;

create or replace function public.update_account(
    p_account_id uuid,
    p_name text,
    p_provider text,
    p_account_type text,
    p_credit_limit bigint default null,
    p_due_day integer default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_name text := btrim(coalesce(p_name, ''));
    v_card boolean := p_account_type = 'credit_card';
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if exists (select 1 from public.profiles where id = v_user_id and deletion_scheduled_for is not null) then
        raise exception 'ACCOUNT_DELETION_PENDING' using errcode = '42501';
    end if;
    if length(v_name) not between 1 and 80 or length(coalesce(p_provider, '')) > 80 then
        raise exception 'INVALID_ARGUMENT' using errcode = '22023';
    end if;
    update public.financial_accounts
       set name = v_name,
           provider = nullif(btrim(coalesce(p_provider, '')), ''),
           account_type = p_account_type,
           credit_limit = case when v_card then p_credit_limit end,
           due_day = case when v_card then p_due_day end
     where id = p_account_id and user_id = v_user_id and is_active;
    if not found then
        raise exception 'ACCOUNT_NOT_FOUND_OR_NOT_OWNED' using errcode = '42501';
    end if;
    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', 'account.updated', 'financial_account', p_account_id,
            jsonb_build_object('account_type', p_account_type));
end;
$$;
revoke execute on function public.update_account(uuid, text, text, text, bigint, integer) from public, anon;
grant execute on function public.update_account(uuid, text, text, text, bigint, integer) to authenticated;

-- ---------------------------------------------------------------------------------------------------------
-- Card payment reminders: something is owed and the payment day is within the lead time. Follows the debt switch.
-- ---------------------------------------------------------------------------------------------------------
alter table public.notifications drop constraint notifications_kind_check;
alter table public.notifications add constraint notifications_kind_check
    check (kind in ('bill_due', 'bill_overdue', 'debt_due', 'goal_due', 'budget_warning', 'budget_over', 'income_due',
                    'card_due'));
alter table public.notifications drop constraint notifications_entity_type_check;
alter table public.notifications add constraint notifications_entity_type_check
    check (entity_type in ('recurring_occurrence', 'debt', 'savings_goal', 'budget_allocation', 'account'));

-- The next time the given day of the month comes round, using the month's last day when it is shorter.
create or replace function public.next_day_of_month(p_day integer, p_from date)
returns date
language sql
immutable
set search_path = ''
as $$
    select min(d) from (
        select (m + (least(p_day, extract(day from m + interval '1 month - 1 day')::int) - 1) * interval '1 day')::date as d
          from (values (date_trunc('month', p_from)),
                       (date_trunc('month', p_from) + interval '1 month')) as months(m)
    ) c where d >= p_from
$$;
revoke execute on function public.next_day_of_month(integer, date) from public, anon, authenticated;

create or replace function public.generate_card_notifications_for(p_user_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_prefs public.notification_preferences;
    v_today date;
    v_n integer := 0;
begin
    v_prefs := public.notification_prefs(p_user_id);
    if not v_prefs.debts_enabled then
        return 0;
    end if;
    v_today := public.recurring_today(p_user_id);
    insert into public.notifications (user_id, kind, title, body, entity_type, entity_id, due_on, dedupe_key, push_after)
    select p_user_id, 'card_due',
           a.name || ' payment is due ' || case when d.due = v_today then 'today'
                                                when d.due = v_today + 1 then 'tomorrow'
                                                else 'in ' || (d.due - v_today) || ' days' end,
           'You owe ' || public.notification_money((-b.current_balance)::bigint) || '. Payment date '
               || to_char(d.due, 'FMDD Mon YYYY') || '.',
           'account', a.id, d.due, 'card_due:' || a.id || ':' || d.due,
           public.notification_push_time(p_user_id, now())
      from public.financial_accounts a
      join public.account_balances b on b.account_id = a.id
      cross join lateral (select public.next_day_of_month(a.due_day, v_today) as due) d
     where a.user_id = p_user_id and a.is_active and a.account_type = 'credit_card' and a.due_day is not null
       and b.current_balance < 0 and d.due <= v_today + v_prefs.lead_days
    on conflict (user_id, dedupe_key) do nothing;
    get diagnostics v_n = row_count;
    return v_n;
end;
$$;
revoke execute on function public.generate_card_notifications_for(uuid) from public, anon, authenticated;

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
    return public.generate_basic_notifications_for(p_user_id) + public.generate_extra_notifications_for(p_user_id)
         + public.generate_card_notifications_for(p_user_id);
end;
$$;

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
                    when 'card_due' then 'A card payment is coming up'
                    when 'goal_due' then 'A savings goal date is coming up'
                    when 'budget_warning' then 'A budget is nearly used'
                    when 'budget_over' then 'A budget has gone over'
                    when 'income_due' then 'Income is expected soon'
                    else 'FinPilot reminder' end,
        'body', 'Open FinPilot to see the details.')
$$;
