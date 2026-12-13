-- First migration deployed from GitHub by the Supabase integration (push to main). It changes no data:
-- it only describes two tables, and is safe to run again.
comment on table public.payments is 'Payments made to players: marks from the club pay sheet and payments recorded by a person (read through payments_table)';
comment on table public.contract_drafts is 'Contracts written in the system from the club templates, before and after issue';
