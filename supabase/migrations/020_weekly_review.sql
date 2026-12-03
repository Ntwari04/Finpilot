-- FinPilot: AI Manager, step 2 (Phase 6b): the weekly review.
-- Deterministic and read-only. Every sentence is built here from the same figures the reports and budget use, and
-- every finding says what kind of statement it is and which records it rests on:
--   label 'actual'    recorded in the ledger (what happened)
--   label 'forecast'  scheduled or expected, not money received or paid
--   label 'check'     something that may be a mistake and needs the person to look
--   label 'uncertain' a limit of the data, so the review may be incomplete
-- Every 'actual', 'forecast' and 'check' finding carries evidence (a kind, up to 20 record ids and the full count)
-- and is only produced when that evidence exists, so nothing is claimed without a record behind it.
-- A language model can later put these findings into friendlier words; it may not add a figure that is not here.

-- One finding. Internal.
create or replace function public.weekly_finding(
    p_kind text,
    p_label text,
    p_text text,
    p_amount bigint,
    p_evidence_kind text,
    p_ids jsonb,
    p_count integer
)
returns jsonb
language sql
immutable
set search_path = ''
as $$
    select jsonb_build_object(
        'kind', p_kind,
        'label', p_label,
        'text', p_text,
        'amount', p_amount,
        'evidence', jsonb_build_object(
            'kind', p_evidence_kind,
            'ids', coalesce(p_ids, '[]'::jsonb),
            'count', p_count
        )
    )
$$;

revoke execute on function public.weekly_finding(text, text, text, bigint, text, jsonb, integer) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------
-- The review for one Monday-to-Sunday week in the person's time zone. With no week given it is the latest week
-- that has finished. The current, unfinished week and future weeks are refused (INVALID_WEEK): a review of half a
-- week would read as a statement about a whole one.
-- The "coming up" findings always look forward from today, whichever week is shown.
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.get_weekly_review(p_week_start date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_tz text;
    v_today date;
    v_latest date;
    v_start date;
    v_end date;
    v_from timestamptz;
    v_to timestamptz;
    v_pfrom timestamptz;
    v_spent bigint;
    v_income bigint;
    v_pspent bigint;
    v_pincome bigint;
    v_entries integer;
    v_through date;
    v_findings jsonb := '[]'::jsonb;
    v_text text;
    v_n integer;
    v_amount bigint;
    v_ids jsonb;
    v_row record;
    v_month date;
    v_mfrom timestamptz;
    v_mto timestamptz;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;

    select coalesce(timezone, 'Africa/Kigali') into v_tz from public.profiles where id = v_user_id;
    v_tz := coalesce(v_tz, 'Africa/Kigali');
    v_today := public.recurring_today(v_user_id);
    v_latest := date_trunc('week', v_today)::date - 7;

    if p_week_start is null then
        v_start := v_latest;
    else
        v_start := date_trunc('week', p_week_start)::date;
        if v_start > v_latest or v_start < date '2000-01-01' then
            raise exception 'INVALID_WEEK' using errcode = '22023';
        end if;
    end if;
    v_end := v_start + 6;
    v_from := v_start::timestamp at time zone v_tz;
    v_to := (v_start + 7)::timestamp at time zone v_tz;
    v_pfrom := (v_start - 7)::timestamp at time zone v_tz;

    select coalesce(sum(spend_delta), 0), coalesce(sum(income_delta), 0), count(*)::int
      into v_spent, v_income, v_entries
      from public.report_rows(v_user_id, v_from, v_to);
    select coalesce(sum(spend_delta), 0), coalesce(sum(income_delta), 0)
      into v_pspent, v_pincome
      from public.report_rows(v_user_id, v_pfrom, v_from);

    select (max(transaction_date) at time zone v_tz)::date into v_through
      from public.transactions where user_id = v_user_id and status = 'posted';

    -- ---- What the data can and cannot say -------------------------------------------------------------
    if v_through is null then
        v_findings := v_findings || public.weekly_finding('no_data', 'uncertain',
            'Nothing has been recorded yet, so there is nothing to review.', null, 'none', null, 0);
    else
        if v_through < v_today - 14 then
            v_findings := v_findings || public.weekly_finding('stale_data', 'uncertain',
                'Your latest entry is from ' || to_char(v_through, 'FMDD Mon YYYY')
                    || ', so the last two weeks may be missing.', null, 'none', null, 0);
        end if;
        if v_entries < 3 then
            select coalesce(jsonb_agg(r.transaction_id), '[]'::jsonb) into v_ids
              from public.report_rows(v_user_id, v_from, v_to) r;
            v_findings := v_findings || public.weekly_finding('thin_week', 'uncertain',
                case when v_entries = 0
                     then 'No income or spending was recorded this week, so this review may not show everything.'
                     when v_entries = 1
                     then 'Only 1 entry was recorded this week, so this review may not show everything you spent or received.'
                     else 'Only ' || v_entries || ' entries were recorded this week, so this review may not show everything you spent or received.' end,
                null, 'entries', v_ids, v_entries);
        end if;
    end if;

    -- ---- Spending and income against the week before ---------------------------------------------------
    if v_spent <> 0 then
        select coalesce(jsonb_agg(x.transaction_id), '[]'::jsonb) into v_ids
          from (select transaction_id from public.report_rows(v_user_id, v_from, v_to)
                 where spend_delta <> 0 order by effective_date desc, transaction_id limit 20) x;
        select count(*)::int into v_n from public.report_rows(v_user_id, v_from, v_to) where spend_delta <> 0;
        v_findings := v_findings || public.weekly_finding('spending', 'actual',
            'You spent ' || public.notification_money(v_spent) || ' this week. '
                || case when v_pspent = 0 then 'Nothing was spent the week before.'
                        when v_spent = v_pspent then 'That is the same as the week before.'
                        when v_spent > v_pspent then 'That is ' || public.notification_money(v_spent - v_pspent) || ' more than the week before ('
                                                     || public.notification_money(v_pspent) || ').'
                        else 'That is ' || public.notification_money(v_pspent - v_spent) || ' less than the week before ('
                             || public.notification_money(v_pspent) || ').' end,
            v_spent, 'entries', v_ids, v_n);
    end if;

    if v_income <> 0 then
        select coalesce(jsonb_agg(x.transaction_id), '[]'::jsonb) into v_ids
          from (select transaction_id from public.report_rows(v_user_id, v_from, v_to)
                 where income_delta <> 0 order by effective_date desc, transaction_id limit 20) x;
        select count(*)::int into v_n from public.report_rows(v_user_id, v_from, v_to) where income_delta <> 0;
        v_findings := v_findings || public.weekly_finding('income', 'actual',
            'You received ' || public.notification_money(v_income) || ' this week. '
                || case when v_pincome = 0 then 'Nothing was received the week before.'
                        when v_income = v_pincome then 'That is the same as the week before.'
                        when v_income > v_pincome then 'That is ' || public.notification_money(v_income - v_pincome) || ' more than the week before ('
                                                       || public.notification_money(v_pincome) || ').'
                        else 'That is ' || public.notification_money(v_pincome - v_income) || ' less than the week before ('
                             || public.notification_money(v_pincome) || ').' end,
            v_income, 'entries', v_ids, v_n);
    end if;

    -- ---- Where the spending went -----------------------------------------------------------------------
    if v_spent > 0 then
        with g as (
            select r.category_id, sum(r.spend_delta)::bigint as amt
              from public.report_rows(v_user_id, v_from, v_to) r
             where r.spend_delta <> 0
             group by r.category_id
            having sum(r.spend_delta) > 0
             order by sum(r.spend_delta) desc, r.category_id
             limit 3
        )
        select string_agg(coalesce(c.name, 'Uncategorised') || ' (' || public.notification_money(g.amt) || ')', ', '
                          order by g.amt desc, c.name nulls last),
               coalesce(sum(g.amt), 0)::bigint
          into v_text, v_amount
          from g left join public.categories c on c.id = g.category_id;

        if v_text is not null then
            with g as (
                select r.category_id
                  from public.report_rows(v_user_id, v_from, v_to) r
                 where r.spend_delta <> 0
                 group by r.category_id
                having sum(r.spend_delta) > 0
                 order by sum(r.spend_delta) desc, r.category_id
                 limit 3
            ), rows as (
                select r.transaction_id, r.effective_date
                  from public.report_rows(v_user_id, v_from, v_to) r
                  join g on g.category_id is not distinct from r.category_id
                 where r.spend_delta <> 0
            )
            select coalesce((select jsonb_agg(x.transaction_id)
                               from (select transaction_id from rows order by effective_date desc, transaction_id limit 20) x),
                            '[]'::jsonb),
                   (select count(*)::int from rows)
              into v_ids, v_n;
            v_findings := v_findings || public.weekly_finding('top_categories', 'actual',
                'Most of your spending went to ' || v_text || '.', v_amount, 'entries', v_ids, coalesce(v_n, 0));
        end if;

        select t.id, t.description, t.amount, t.transaction_date
          into v_row
          from public.transactions t
         where t.user_id = v_user_id and t.status = 'posted'
           and t.transaction_type in ('expense', 'fee')
           and t.transaction_date >= v_from and t.transaction_date < v_to
           and not exists (select 1 from public.transactions r where r.reversal_of_id = t.id and r.user_id = v_user_id)
         order by t.amount desc, t.id
         limit 1;
        if v_row.id is not null then
            v_findings := v_findings || public.weekly_finding('biggest_expense', 'actual',
                'Your biggest single expense was ' || public.notification_money(v_row.amount)
                    || case when btrim(coalesce(v_row.description, '')) <> ''
                            then ' (' || left(btrim(v_row.description), 60) || ')' else '' end
                    || ' on ' || to_char(v_row.transaction_date at time zone v_tz, 'Dy FMDD Mon') || '.',
                v_row.amount, 'entries', jsonb_build_array(v_row.id), 1);
        end if;

        select coalesce(sum(r.spend_delta), 0)::bigint, count(*)::int into v_amount, v_n
          from public.report_rows(v_user_id, v_from, v_to) r
         where r.spend_delta > 0 and r.category_id is null;
        select coalesce(jsonb_agg(x.transaction_id), '[]'::jsonb) into v_ids
          from (select r.transaction_id from public.report_rows(v_user_id, v_from, v_to) r
                 where r.spend_delta > 0 and r.category_id is null
                 order by r.effective_date desc, r.transaction_id limit 20) x;
        if v_n > 0 then
            v_findings := v_findings || public.weekly_finding('uncategorised', 'actual',
                case when v_n = 1 then '1 entry (' else v_n || ' entries (' end
                    || public.notification_money(v_amount) || ') this week '
                    || case when v_n = 1 then 'has' else 'have' end
                    || ' no category. The AI Manager can suggest categories.',
                v_amount, 'entries', v_ids, v_n);
        end if;
    end if;

    -- ---- Possible mistakes: the same expense entered twice ---------------------------------------------
    select count(*)::int,
           string_agg('"' || left(btrim(d.description), 40) || '" ' || public.notification_money(d.amount), ', '
                      order by d.sort_date desc, d.aid) filter (where d.rn <= 3),
           coalesce(jsonb_agg(to_jsonb(d.aid)) filter (where d.rn <= 10), '[]'::jsonb)
             || coalesce(jsonb_agg(to_jsonb(d.bid)) filter (where d.rn <= 10), '[]'::jsonb)
      into v_n, v_text, v_ids
      from (
          select a.id as aid, b.id as bid, a.description, a.amount,
                 greatest(a.transaction_date, b.transaction_date) as sort_date,
                 row_number() over (order by greatest(a.transaction_date, b.transaction_date) desc, a.id) as rn
            from public.transactions a
            join public.transactions b
              on b.user_id = a.user_id and a.id < b.id
             and a.account_id = b.account_id and a.amount = b.amount
             and a.transaction_type in ('expense', 'fee') and b.transaction_type in ('expense', 'fee')
             and public.ai_normalise_text(a.description) = public.ai_normalise_text(b.description)
             and public.ai_normalise_text(a.description) <> ''
             and abs(extract(epoch from (a.transaction_date - b.transaction_date))) <= 172800
           where a.user_id = v_user_id and a.status = 'posted' and b.status = 'posted'
             and not exists (select 1 from public.transactions r where r.reversal_of_id = a.id and r.user_id = v_user_id)
             and not exists (select 1 from public.transactions r where r.reversal_of_id = b.id and r.user_id = v_user_id)
             and ((a.transaction_date >= v_from and a.transaction_date < v_to)
                  or (b.transaction_date >= v_from and b.transaction_date < v_to))
      ) d;
    if v_n > 0 then
        v_findings := v_findings || public.weekly_finding('possible_duplicates', 'check',
            case when v_n = 1 then '1 expense might have been entered twice: ' else v_n || ' expenses might have been entered twice: ' end
                || v_text || '. The same amount and description appear twice within two days. Check whether both are real.',
            null, 'entries', v_ids, v_n * 2);
    end if;

    -- ---- Budget: categories over their plan in the week's month ----------------------------------------
    v_month := date_trunc('month', v_end)::date;
    v_mfrom := v_month::timestamp at time zone v_tz;
    v_mto := (v_month + interval '1 month')::timestamp at time zone v_tz;
    select string_agg(c.name || ' is ' || public.notification_money(o.over) || ' over its plan', ', ' order by o.over desc, c.name),
           count(*)::int,
           coalesce(jsonb_agg(to_jsonb(o.category_id)), '[]'::jsonb)
      into v_text, v_n, v_ids
      from (
          select a.category_id, (coalesce(s.spent, 0) - a.amount) as over
            from public.budgets b
            join public.budget_allocations a on a.budget_id = b.id
            left join (
                select category_id, sum(spend_delta)::bigint as spent
                  from public.budget_month_rows(v_user_id, v_mfrom, v_mto)
                 where category_id is not null group by category_id
            ) s on s.category_id = a.category_id
           where b.user_id = v_user_id and b.month = v_month
             and coalesce(s.spent, 0) > a.amount
      ) o
      join public.categories c on c.id = o.category_id;
    if v_n > 0 then
        v_findings := v_findings || public.weekly_finding('over_budget', 'actual',
            'In ' || to_char(v_month, 'FMMonth') || ', ' || v_text || '.', null, 'categories', v_ids, v_n);
    end if;

    -- ---- Overdue bills (recorded schedules, nothing paid) ----------------------------------------------
    select string_agg(x.label, ', ' order by x.due_date, x.name) filter (where x.rn <= 3),
           count(*)::int, coalesce(sum(x.remaining), 0)::bigint,
           coalesce(jsonb_agg(to_jsonb(x.id)) filter (where x.rn <= 20), '[]'::jsonb)
      into v_text, v_n, v_amount, v_ids
      from (
          select o.id, i.name, o.due_date, (o.expected_amount - paid.amount) as remaining,
                 i.name || ' ' || public.notification_money(o.expected_amount - paid.amount)
                     || ' (due ' || to_char(o.due_date, 'Dy FMDD Mon') || ')' as label,
                 row_number() over (order by o.due_date, i.name) as rn
            from public.recurring_occurrences o
            join public.recurring_items i on i.id = o.item_id and i.user_id = o.user_id
            cross join lateral (select public.recurring_paid_amount(o.id, o.user_id) as amount) paid
           where o.user_id = v_user_id and i.kind = 'bill' and i.status = 'active' and o.state = 'open'
             and o.due_date < v_today and o.due_date >= v_today - 30
             and paid.amount < o.expected_amount
      ) x;
    if v_n > 0 then
        v_findings := v_findings || public.weekly_finding('overdue_bills', 'actual',
            case when v_n = 1 then '1 bill is overdue: ' else v_n || ' bills are overdue: ' end || v_text
                || case when v_n > 3 then ' and ' || (v_n - 3) || ' more' else '' end || '.',
            v_amount, 'occurrences', v_ids, v_n);
    end if;

    -- ---- Coming up in the next 7 days (forecast) -------------------------------------------------------
    select string_agg(x.label, ', ' order by x.due_date, x.name) filter (where x.rn <= 3),
           count(*)::int, coalesce(sum(x.remaining), 0)::bigint,
           coalesce(jsonb_agg(to_jsonb(x.id)) filter (where x.rn <= 20), '[]'::jsonb)
      into v_text, v_n, v_amount, v_ids
      from (
          select o.id, i.name, o.due_date, (o.expected_amount - paid.amount) as remaining,
                 i.name || ' ' || public.notification_money(o.expected_amount - paid.amount)
                     || ' (' || to_char(o.due_date, 'Dy FMDD Mon') || ')' as label,
                 row_number() over (order by o.due_date, i.name) as rn
            from public.recurring_occurrences o
            join public.recurring_items i on i.id = o.item_id and i.user_id = o.user_id
            cross join lateral (select public.recurring_paid_amount(o.id, o.user_id) as amount) paid
           where o.user_id = v_user_id and i.kind = 'bill' and i.status = 'active' and o.state = 'open'
             and o.due_date between v_today and v_today + 7
             and paid.amount < o.expected_amount
      ) x;
    if v_n > 0 then
        v_findings := v_findings || public.weekly_finding('upcoming_bills', 'forecast',
            'Bills due in the next 7 days: ' || v_text
                || case when v_n > 3 then ' and ' || (v_n - 3) || ' more' else '' end
                || '. Total still to pay: ' || public.notification_money(v_amount) || '.',
            v_amount, 'occurrences', v_ids, v_n);
    end if;

    select string_agg(x.label, ', ' order by x.due_date, x.name) filter (where x.rn <= 3),
           count(*)::int, coalesce(sum(x.remaining), 0)::bigint,
           coalesce(jsonb_agg(to_jsonb(x.id)) filter (where x.rn <= 20), '[]'::jsonb)
      into v_text, v_n, v_amount, v_ids
      from (
          select o.id, i.name, o.due_date, (o.expected_amount - paid.amount) as remaining,
                 i.name || ' ' || public.notification_money(o.expected_amount - paid.amount)
                     || ' (' || to_char(o.due_date, 'Dy FMDD Mon') || ')' as label,
                 row_number() over (order by o.due_date, i.name) as rn
            from public.recurring_occurrences o
            join public.recurring_items i on i.id = o.item_id and i.user_id = o.user_id
            cross join lateral (select public.recurring_paid_amount(o.id, o.user_id) as amount) paid
           where o.user_id = v_user_id and i.kind = 'income' and i.status = 'active' and o.state = 'open'
             and o.due_date between v_today and v_today + 7
             and paid.amount < o.expected_amount
      ) x;
    if v_n > 0 then
        v_findings := v_findings || public.weekly_finding('upcoming_income', 'forecast',
            'Income expected in the next 7 days: ' || v_text
                || case when v_n > 3 then ' and ' || (v_n - 3) || ' more' else '' end
                || '. This is a forecast, not money you have received.',
            v_amount, 'occurrences', v_ids, v_n);
    end if;

    select string_agg(x.label, ', ' order by x.next_due, x.name) filter (where x.rn <= 3),
           count(*)::int,
           coalesce(jsonb_agg(to_jsonb(x.id)) filter (where x.rn <= 20), '[]'::jsonb)
      into v_text, v_n, v_ids
      from (
          select d.id, d.name, n.next_due,
                 d.name || case when d.minimum_payment is null then ''
                                else ', minimum ' || public.notification_money(d.minimum_payment) end
                     || ' (' || to_char(n.next_due, 'Dy FMDD Mon') || ')' as label,
                 row_number() over (order by n.next_due, d.name) as rn
            from public.debts d
            cross join lateral (select public.debt_next_due(d.due_day, v_today) as next_due) n
           where d.user_id = v_user_id and not d.is_archived and d.due_day is not null
             and public.debt_balance(d.id, d.user_id) > 0
             and n.next_due between v_today and v_today + 7
             and not exists (
                 select 1 from public.debt_payments p
                  where p.debt_id = d.id and p.user_id = d.user_id
                    and p.paid_on > (n.next_due - interval '1 month')::date
                    and public.debt_payment_counts(p.transaction_id, p.user_id))
      ) x;
    if v_n > 0 then
        v_findings := v_findings || public.weekly_finding('upcoming_debts', 'forecast',
            'Debt payments due in the next 7 days: ' || v_text
                || case when v_n > 3 then ' and ' || (v_n - 3) || ' more' else '' end || '.',
            null, 'debts', v_ids, v_n);
    end if;

    return jsonb_build_object(
        'week_start', v_start,
        'week_end', v_end,
        'title', to_char(v_start, 'FMDD Mon') || ' to ' || to_char(v_end, 'FMDD Mon YYYY'),
        'is_latest', v_start = v_latest,
        'previous_week_start', v_start - 7,
        'next_week_start', case when v_start < v_latest then v_start + 7 else null end,
        'today', v_today,
        'data_through', v_through,
        'entry_count', v_entries,
        'findings', v_findings
    );
end;
$$;

revoke execute on function public.get_weekly_review(date) from public, anon;
grant execute on function public.get_weekly_review(date) to authenticated;
