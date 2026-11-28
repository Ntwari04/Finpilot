-- FinPilot: initial system categories.
-- Safe to re-run because of the partial unique index.

insert into public.categories (user_id, name, category_type, is_system)
values
    (null, 'Salary', 'income', true),
    (null, 'Business Income', 'income', true),
    (null, 'Freelance', 'income', true),
    (null, 'Interest', 'income', true),
    (null, 'Other Income', 'income', true),

    (null, 'Housing', 'expense', true),
    (null, 'Food', 'expense', true),
    (null, 'Transport', 'expense', true),
    (null, 'Utilities', 'expense', true),
    (null, 'Communication', 'expense', true),
    (null, 'Education', 'expense', true),
    (null, 'Healthcare', 'expense', true),
    (null, 'Debt Repayment', 'expense', true),
    (null, 'Subscriptions', 'expense', true),
    (null, 'Shopping', 'expense', true),
    (null, 'Entertainment', 'expense', true),
    (null, 'Fees', 'expense', true),
    (null, 'Other Expense', 'expense', true)
on conflict do nothing;
