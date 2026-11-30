-- FinPilot: read model for the activity list.
-- The app must not re-derive money signs (TDS 4: no subtly different balance calculations across screens).
-- This view gives every posted entry its signed effect on the account balance, computed in the database with
-- the same rules as get_account_balance / account_balances, plus whether it has been reversed and, for
-- transfers, the other side. security_invoker keeps RLS in force for the caller.

create or replace view public.ledger_entries
with (security_invoker = true)
as
select
    t.id,
    t.account_id,
    t.category_id,
    t.transaction_type,
    t.amount,
    t.currency,
    t.description,
    t.transaction_date,
    t.source,
    t.source_reference,
    t.reversal_of_id,
    t.reconciliation_run_id,
    t.created_at,
    (case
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
    end)::bigint as signed_amount,
    exists (
        select 1 from public.transactions r
         where r.reversal_of_id = t.id and r.user_id = t.user_id
    ) as is_reversed,
    tt.id as transfer_id,
    c.account_id as counterpart_account_id
from public.transactions t
left join public.transactions o
  on o.id = t.reversal_of_id
 and o.user_id = t.user_id
left join public.transaction_transfers tt
  on (tt.outgoing_transaction_id = t.id or tt.incoming_transaction_id = t.id)
 and tt.user_id = t.user_id
left join public.transactions c
  on c.id = case when tt.outgoing_transaction_id = t.id
                 then tt.incoming_transaction_id
                 else tt.outgoing_transaction_id end
 and c.user_id = t.user_id
where t.status = 'posted';

grant select on public.ledger_entries to authenticated;
