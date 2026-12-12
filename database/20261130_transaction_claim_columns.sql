-- Add the claim fields required by the transaction triggers on older databases.
ALTER TABLE public.transactions
  ADD COLUMN IF NOT EXISTS claimed_at timestamptz,
  ADD COLUMN IF NOT EXISTS claimed_by_name varchar(160);
