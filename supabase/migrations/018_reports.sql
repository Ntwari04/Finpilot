-- FinPilot: reports with drill-down to the transactions behind each total (Phase 5c).
-- Same rules as the budget: a month is judged in the user's time zone, transfers are neither income nor
-- spending, a reversal counts in the month, and the category, of the entry it reverses, and the category shown
-- is the current one. Every figure is computed here; the app only displays. The drill-down lists exactly the
-- entries that make up a total, so the entries always add up to the figure that was tapped.
-- Reports only read, so they keep working during the account-deletion grace period.

-- One row per posted entry that changes income or spending in the window. Internal.
create or replace function public.report_rows(p_user_id uuid, p_from timestamptz, p_to timestamptz)
returns table (
    transaction_id uuid,
    category_id uuid,
    income_delta bigint,
    spend_delta bigint,
    effective_date timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
    with base as (
        select t.id as tid,
               t.transaction_type as tt,
               t.amount,
               o.transaction_type as ot,
               case when t.transaction_type = 'reversal' then o.transaction_date else t.transaction_date end as eff,
               public.effective_category_id(
                   case when t.transaction_type = 'reversal' then o.id else t.id end, t.user_id) as cat
          from public.transactions t
          left join public.transactions o
            on o.id = t.reversal_of_id and o.user_id = t.user_id
         where t.user_id = p_user_id and t.status = 'posted'
    ), classified as (
        select tid, cat, eff,
               (case
                    when tt in ('income', 'interest') then amount
                    when tt = 'reversal' and ot in ('income', 'interest') then -amount
                    else 0
                end)::bigint as inc,
               (case
                    when tt in ('expense', 'fee') then amount
                    when tt = 'refund' then -amount
                    when tt = 'reversal' and ot in ('expense', 'fee') then -amount
                    when tt = 'reversal' and ot = 'refund' then amount
                    else 0
                end)::bigint as spend
          from base
         where eff >= p_from and eff < p_to
    )
    select tid, cat, inc, spend, eff
      from classified
     where inc <> 0 or spend <> 0
$$;

revoke execute on function public.report_rows(uuid, timestamptz, timestamptz) from public, anon, authenticated;

-- Start of the user's current month, as a date, in their time zone. Internal.
create or replace function public.report_today_month(p_user_id uuid)
returns date
language sql
stable
security definer
set search_path = ''
as $$
    select date_trunc('month', now() at time zone coalesce(
        (select timezone from public.profiles where id = p_user_id), 'Africa/Kigali'))::date
$$;

revoke execute on function public.report_today_month(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------
-- One month: totals, the previous month for comparison, and where the money went / came from.
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.get_month_report(p_month date)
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
    v_prev_from timestamptz;
    v_income bigint;
    v_spent bigint;
    v_prev_income bigint;
    v_prev_spent bigint;
    v_spending jsonb;
    v_income_sources jsonb;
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
    v_prev_from := (v_month - interval '1 month')::timestamp at time zone v_tz;

    select coalesce(sum(income_delta), 0), coalesce(sum(spend_delta), 0)
      into v_income, v_spent
      from public.report_rows(v_user_id, v_from, v_to);

    select coalesce(sum(income_delta), 0), coalesce(sum(spend_delta), 0)
      into v_prev_income, v_prev_spent
      from public.report_rows(v_user_id, v_prev_from, v_from);

    select coalesce(jsonb_agg(jsonb_build_object(
               'category_id', g.category_id,
               'name', c.name,
               'amount', g.amount,
               'share_percent', case when v_spent > 0 then round(g.amount * 100.0 / v_spent)::int else 0 end,
               'entry_count', g.entries
           ) order by g.amount desc, c.name nulls last), '[]'::jsonb)
      into v_spending
      from (
          select r.category_id, sum(r.spend_delta)::bigint as amount, count(*)::int as entries
            from public.report_rows(v_user_id, v_from, v_to) r
           where r.spend_delta <> 0
           group by r.category_id
      ) g
      left join public.categories c on c.id = g.category_id;

    select coalesce(jsonb_agg(jsonb_build_object(
               'category_id', g.category_id,
               'name', c.name,
               'amount', g.amount,
               'share_percent', case when v_income > 0 then round(g.amount * 100.0 / v_income)::int else 0 end,
               'entry_count', g.entries
           ) order by g.amount desc, c.name nulls last), '[]'::jsonb)
      into v_income_sources
      from (
          select r.category_id, sum(r.income_delta)::bigint as amount, count(*)::int as entries
            from public.report_rows(v_user_id, v_from, v_to) r
           where r.income_delta <> 0
           group by r.category_id
      ) g
      left join public.categories c on c.id = g.category_id;

    return jsonb_build_object(
        'month', v_month,
        'income', v_income,
        'spent', v_spent,
        'net', v_income - v_spent,
        'previous_income', v_prev_income,
        'previous_spent', v_prev_spent,
        'spending', v_spending,
        'income_sources', v_income_sources
    );
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Income and spending for each of the last N months (the current month last), months without activity as 0.
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.get_monthly_trend(p_months integer default 6)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_tz text;
    v_current date;
    v_result jsonb;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_months is null or p_months < 1 or p_months > 24 then
        raise exception 'INVALID_RANGE' using errcode = '22023';
    end if;

    select coalesce(timezone, 'Africa/Kigali') into v_tz from public.profiles where id = v_user_id;
    v_tz := coalesce(v_tz, 'Africa/Kigali');
    v_current := public.report_today_month(v_user_id);

    select jsonb_agg(jsonb_build_object(
               'month', m.month,
               'income', coalesce(s.income, 0),
               'spent', coalesce(s.spent, 0)
           ) order by m.month)
      into v_result
      from (
          select (v_current - (n * interval '1 month'))::date as month
            from generate_series(0, p_months - 1) n
      ) m
      left join lateral (
          select sum(r.income_delta)::bigint as income, sum(r.spend_delta)::bigint as spent
            from public.report_rows(
                     v_user_id,
                     m.month::timestamp at time zone v_tz,
                     (m.month + interval '1 month')::timestamp at time zone v_tz) r
      ) s on true;

    return v_result;
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Drill-down: the entries behind one line of the month report. A null category is "uncategorised".
-- `amount` is each entry's contribution (a reversal or refund shows as a negative spending amount), and the
-- returned total is the sum over ALL matching entries, equal to the figure on the report line.
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.get_report_transactions(
    p_month date,
    p_kind text,
    p_category_id uuid,
    p_limit integer default 100,
    p_offset integer default 0
)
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
    v_total bigint;
    v_count integer;
    v_items jsonb;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_month is null then
        raise exception 'INVALID_MONTH' using errcode = '22023';
    end if;
    if p_kind is null or p_kind not in ('spending', 'income') then
        raise exception 'INVALID_KIND' using errcode = '22023';
    end if;
    if p_limit is null or p_limit < 1 or p_limit > 200 or p_offset is null or p_offset < 0 then
        raise exception 'INVALID_LIMIT' using errcode = '22023';
    end if;

    v_month := date_trunc('month', p_month)::date;
    select coalesce(timezone, 'Africa/Kigali') into v_tz from public.profiles where id = v_user_id;
    v_tz := coalesce(v_tz, 'Africa/Kigali');
    v_from := v_month::timestamp at time zone v_tz;
    v_to := (v_month + interval '1 month')::timestamp at time zone v_tz;

    select coalesce(sum(m.amount), 0), count(*)::int
      into v_total, v_count
      from (
          select case when p_kind = 'spending' then r.spend_delta else r.income_delta end as amount
            from public.report_rows(v_user_id, v_from, v_to) r
           where r.category_id is not distinct from p_category_id
      ) m
     where m.amount <> 0;

    select coalesce(jsonb_agg(jsonb_build_object(
               'id', x.transaction_id,
               'account_id', t.account_id,
               'account_name', a.name,
               'description', t.description,
               'transaction_type', t.transaction_type,
               'transaction_date', x.effective_date,
               'amount', x.amount
           ) order by x.effective_date desc, x.transaction_id), '[]'::jsonb)
      into v_items
      from (
          select r.transaction_id, r.effective_date,
                 case when p_kind = 'spending' then r.spend_delta else r.income_delta end as amount
            from public.report_rows(v_user_id, v_from, v_to) r
           where r.category_id is not distinct from p_category_id
             and (case when p_kind = 'spending' then r.spend_delta else r.income_delta end) <> 0
           order by r.effective_date desc, r.transaction_id
           limit p_limit offset p_offset
      ) x
      join public.transactions t on t.id = x.transaction_id and t.user_id = v_user_id
      join public.financial_accounts a on a.id = t.account_id;

    return jsonb_build_object(
        'month', v_month,
        'kind', p_kind,
        'category_id', p_category_id,
        'total', v_total,
        'entry_count', v_count,
        'items', v_items
    );
end;
$$;

revoke execute on function public.get_month_report(date) from public, anon;
revoke execute on function public.get_monthly_trend(integer) from public, anon;
revoke execute on function public.get_report_transactions(date, text, uuid, integer, integer) from public, anon;
grant execute on function public.get_month_report(date) to authenticated;
grant execute on function public.get_monthly_trend(integer) to authenticated;
grant execute on function public.get_report_transactions(date, text, uuid, integer, integer) to authenticated;
