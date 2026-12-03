-- FinPilot: AI Manager, first step (Phase 6a): category suggestions and the approval centre.
-- Read-only by design. A suggestion is a proposal stored beside the ledger; nothing changes until the person
-- approves it, and the only thing approval can do is the same "set this entry's category" action they can do
-- by hand. Suggestions never touch amounts, balances, transfers or the ledger.
-- This step is deterministic: the evidence is the person's own earlier categorisations, so every suggestion
-- carries a plain explanation and the entries it is based on. A language model can later explain or extend these
-- through a server-side function; it will write into the same table with source = 'model' and the same approval rule.

create table public.ai_suggestions (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    kind text not null check (kind in ('category')),
    transaction_id uuid not null references public.transactions(id) on delete cascade,
    suggested_category_id uuid not null references public.categories(id),
    -- 0 to 100. Deliberately modest: it counts the entries that disagree and assumes one more unseen one.
    confidence smallint not null check (confidence between 0 and 100),
    reason text not null check (length(reason) between 1 and 400),
    -- The earlier entries this is based on (at most five shown).
    evidence_ids uuid[] not null default '{}' check (cardinality(evidence_ids) <= 5),
    source text not null default 'rules' check (source in ('rules', 'model')),
    status text not null default 'pending' check (status in ('pending', 'approved', 'dismissed', 'expired')),
    applied_category_id uuid references public.categories(id),
    created_at timestamptz not null default now(),
    decided_at timestamptz,
    -- One suggestion per entry and kind: asking again never creates a second one, and a dismissed one stays dismissed.
    unique (user_id, kind, transaction_id),
    check ((status = 'pending') = (decided_at is null)),
    check ((status = 'approved') = (applied_category_id is not null))
);

create index ai_suggestions_user_idx on public.ai_suggestions (user_id, status, created_at desc);

alter table public.ai_suggestions enable row level security;
create policy ai_suggestions_select_own on public.ai_suggestions for select to authenticated
using (user_id = (select auth.uid()));
revoke all on public.ai_suggestions from anon, authenticated;
grant select on public.ai_suggestions to authenticated;

create trigger ai_suggestions_block_pending_deletion
before insert or update or delete on public.ai_suggestions
for each row execute function public.block_plan_writes_when_deletion_pending();

-- Descriptions are compared ignoring case and repeated spaces. Internal.
create or replace function public.ai_normalise_text(p_text text)
returns text
language sql
immutable
set search_path = ''
as $$
    select lower(regexp_replace(btrim(coalesce(p_text, '')), '\s+', ' ', 'g'))
$$;

revoke execute on function public.ai_normalise_text(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------
-- Finding suggestions. Idempotent. Returns how many new suggestions were created.
-- An uncategorised, unreversed entry gets one only when at least two earlier entries with the same description
-- were categorised, and the most common category has at least 60% confidence (see the column comment).
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.suggest_categories(p_limit integer default 50)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_candidate record;
    v_best record;
    v_norm text;
    v_income boolean;
    v_created integer := 0;
    v_rows integer;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_limit is null or p_limit < 1 or p_limit > 200 then
        raise exception 'INVALID_LIMIT' using errcode = '22023';
    end if;
    if exists (select 1 from public.profiles where id = v_user_id and deletion_requested_at is not null) then
        raise exception 'ACCOUNT_DELETION_PENDING' using errcode = '55000';
    end if;

    for v_candidate in
        select t.id, t.description, t.transaction_type
          from public.transactions t
         where t.user_id = v_user_id
           and t.status = 'posted'
           and t.transaction_type in ('expense', 'fee', 'refund', 'income', 'interest')
           and public.ai_normalise_text(t.description) <> ''
           and public.effective_category_id(t.id, v_user_id) is null
           and not exists (select 1 from public.transactions r where r.reversal_of_id = t.id and r.user_id = v_user_id)
           and not exists (
               select 1 from public.ai_suggestions s
                where s.user_id = v_user_id and s.kind = 'category' and s.transaction_id = t.id)
         order by t.transaction_date desc, t.id
         limit p_limit
    loop
        v_norm := public.ai_normalise_text(v_candidate.description);
        v_income := v_candidate.transaction_type in ('income', 'interest');

        select g.category_id, g.n, sum(g.n) over ()::int as total, g.evidence
          into v_best
          from (
              select h.cat as category_id, count(*)::int as n,
                     (array_agg(h.id order by h.transaction_date desc, h.id))[1:5] as evidence
                from (
                    select x.id, x.transaction_date, public.effective_category_id(x.id, v_user_id) as cat
                      from public.transactions x
                     where x.user_id = v_user_id
                       and x.status = 'posted'
                       and x.id <> v_candidate.id
                       and (x.transaction_type in ('income', 'interest')) = v_income
                       and x.transaction_type in ('expense', 'fee', 'refund', 'income', 'interest')
                       and public.ai_normalise_text(x.description) = v_norm
                ) h
               where h.cat is not null
               group by h.cat
          ) g
         order by g.n desc, g.category_id
         limit 1;

        if v_best.category_id is null then
            continue;
        end if;
        -- A tie for most common can never reach 60% (it needs at least twice the top count), so none is needed.
        if v_best.n < 2 or (100.0 * v_best.n / (v_best.total + 1)) < 60 then
            continue;
        end if;

        insert into public.ai_suggestions
            (user_id, kind, transaction_id, suggested_category_id, confidence, reason, evidence_ids)
        select v_user_id, 'category', v_candidate.id, v_best.category_id,
               round(100.0 * v_best.n / (v_best.total + 1))::int,
               case when v_best.n = v_best.total
                    then format('You put all %s earlier entries described as "%s" in %s.',
                                v_best.n, left(btrim(v_candidate.description), 60), c.name)
                    else format('You put %s of %s earlier entries described as "%s" in %s.',
                                v_best.n, v_best.total, left(btrim(v_candidate.description), 60), c.name)
               end,
               v_best.evidence
          from public.categories c
         where c.id = v_best.category_id and (c.user_id is null or c.user_id = v_user_id)
        on conflict (user_id, kind, transaction_id) do nothing;
        get diagnostics v_rows = row_count;
        v_created := v_created + v_rows;
    end loop;

    if v_created > 0 then
        insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
        values (v_user_id, 'system', 'ai.categories_suggested', 'ai_suggestion', null,
                jsonb_build_object('count', v_created, 'source', 'rules'));
    end if;
    return v_created;
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- The approval centre list. `is_stale` is true for a pending suggestion whose entry has since been categorised
-- by hand or reversed: it no longer applies, and approving it would only mark it expired.
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.get_ai_suggestions(p_status text default 'pending', p_limit integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_result jsonb;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_status is null or p_status not in ('pending', 'approved', 'dismissed', 'expired') then
        raise exception 'INVALID_STATUS' using errcode = '22023';
    end if;
    if p_limit is null or p_limit < 1 or p_limit > 200 then
        raise exception 'INVALID_LIMIT' using errcode = '22023';
    end if;

    select coalesce(jsonb_agg(row order by created desc, sid), '[]'::jsonb)
      into v_result
      from (
          select s.created_at as created, s.id as sid,
                 jsonb_build_object(
                     'id', s.id,
                     'kind', s.kind,
                     'status', s.status,
                     'label', 'suggestion',
                     'source', s.source,
                     'confidence', s.confidence,
                     'reason', s.reason,
                     'evidence_ids', to_jsonb(s.evidence_ids),
                     'transaction', jsonb_build_object(
                         'id', t.id,
                         'description', t.description,
                         'transaction_type', t.transaction_type,
                         'amount', t.amount,
                         'transaction_date', t.transaction_date,
                         'account_name', a.name),
                     'suggested_category_id', s.suggested_category_id,
                     'suggested_category_name', c.name,
                     'applied_category_id', s.applied_category_id,
                     'applied_category_name', ac.name,
                     'is_stale', s.status = 'pending' and (
                         public.effective_category_id(t.id, v_user_id) is not null
                         or exists (select 1 from public.transactions r
                                     where r.reversal_of_id = t.id and r.user_id = v_user_id)),
                     'created_at', s.created_at,
                     'decided_at', s.decided_at
                 ) as row
            from public.ai_suggestions s
            join public.transactions t on t.id = s.transaction_id and t.user_id = v_user_id
            join public.financial_accounts a on a.id = t.account_id
            join public.categories c on c.id = s.suggested_category_id
            left join public.categories ac on ac.id = s.applied_category_id
           where s.user_id = v_user_id and s.status = p_status
           order by s.created_at desc, s.id
           limit p_limit
      ) q;
    return v_result;
end;
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Approving or dismissing. This is the only way a suggestion changes anything.
-- Approving sets the entry's category through the same function the person uses by hand (so the same checks and
-- history apply); the person may pick a different category instead of the suggested one. Returns the new status:
-- 'approved', 'dismissed', or 'expired' when the entry has already been categorised or reversed.
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.decide_ai_suggestion(
    p_suggestion_id uuid,
    p_decision text,
    p_category_id uuid default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user_id uuid := auth.uid();
    v_s public.ai_suggestions%rowtype;
    v_category uuid;
begin
    if v_user_id is null then
        raise exception 'AUTHENTICATION_REQUIRED' using errcode = '28000';
    end if;
    if p_decision is null or p_decision not in ('approve', 'dismiss') then
        raise exception 'INVALID_DECISION' using errcode = '22023';
    end if;

    select * into v_s from public.ai_suggestions
     where id = p_suggestion_id and user_id = v_user_id
       for update;
    if not found then
        raise exception 'SUGGESTION_NOT_FOUND' using errcode = '42501';
    end if;
    if v_s.status <> 'pending' then
        raise exception 'SUGGESTION_ALREADY_DECIDED' using errcode = '55000';
    end if;

    if p_decision = 'dismiss' then
        update public.ai_suggestions set status = 'dismissed', decided_at = now() where id = v_s.id;
        insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
        values (v_user_id, 'user', 'ai.suggestion_dismissed', 'ai_suggestion', v_s.id,
                jsonb_build_object('transaction_id', v_s.transaction_id));
        return 'dismissed';
    end if;

    if public.effective_category_id(v_s.transaction_id, v_user_id) is not null
       or exists (select 1 from public.transactions r
                   where r.reversal_of_id = v_s.transaction_id and r.user_id = v_user_id) then
        update public.ai_suggestions set status = 'expired', decided_at = now() where id = v_s.id;
        return 'expired';
    end if;

    v_category := coalesce(p_category_id, v_s.suggested_category_id);
    perform public.set_transaction_category(v_s.transaction_id, v_category);

    update public.ai_suggestions
       set status = 'approved', applied_category_id = v_category, decided_at = now()
     where id = v_s.id;
    insert into public.audit_logs (user_id, actor_type, action, entity_type, entity_id, details)
    values (v_user_id, 'user', 'ai.suggestion_approved', 'ai_suggestion', v_s.id,
            jsonb_build_object('transaction_id', v_s.transaction_id, 'category_id', v_category,
                               'changed_from_suggestion', v_category <> v_s.suggested_category_id));
    return 'approved';
end;
$$;

revoke execute on function public.suggest_categories(integer) from public, anon;
revoke execute on function public.get_ai_suggestions(text, integer) from public, anon;
revoke execute on function public.decide_ai_suggestion(uuid, text, uuid) from public, anon;
grant execute on function public.suggest_categories(integer) to authenticated;
grant execute on function public.get_ai_suggestions(text, integer) to authenticated;
grant execute on function public.decide_ai_suggestion(uuid, text, uuid) to authenticated;
