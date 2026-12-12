-- Transaction Management: actual receipt time, soft deletes, and audit history.
-- Run in Supabase SQL Editor after the existing GCORD schema migrations.
-- Safe to rerun.
BEGIN;

ALTER TABLE public.transactions
  ALTER COLUMN txn_time DROP NOT NULL,
  ADD COLUMN IF NOT EXISTS is_deleted boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS deleted_at timestamptz,
  ADD COLUMN IF NOT EXISTS deleted_by_user_id bigint REFERENCES public.users(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS deleted_by_name text,
  ADD COLUMN IF NOT EXISTS deletion_reason text;

-- Keep a name snapshot so audit details remain readable if the user account is removed.
UPDATE public.transactions t
SET deleted_by_name = u.full_name
FROM public.users u
WHERE t.deleted_by_user_id = u.id AND t.deleted_by_name IS NULL;

CREATE INDEX IF NOT EXISTS transactions_active_created_idx
  ON public.transactions(is_deleted, created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS transactions_owner_deleted_created_idx
  ON public.transactions(created_by_user_id, is_deleted, created_at DESC, id DESC);

CREATE TABLE IF NOT EXISTS public.transaction_audit_events (
  id bigserial PRIMARY KEY,
  transaction_id bigint NOT NULL REFERENCES public.transactions(id) ON DELETE RESTRICT,
  event_type text NOT NULL CHECK (event_type IN ('claimant_updated', 'soft_deleted')),
  actor_user_id bigint REFERENCES public.users(id) ON DELETE SET NULL,
  old_claimant_name varchar(160),
  new_claimant_name varchar(160),
  reason text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS transaction_audit_events_txn_idx
  ON public.transaction_audit_events(transaction_id, created_at DESC);
ALTER TABLE public.transaction_audit_events ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS transaction_audit_select ON public.transaction_audit_events;
CREATE POLICY transaction_audit_select ON public.transaction_audit_events
  FOR SELECT TO authenticated
  USING (
    public.app_is_admin()
    OR EXISTS (
      SELECT 1 FROM public.transactions t
      WHERE t.id = transaction_id
        AND t.created_by_user_id = public.app_current_user_id()
    )
  );
REVOKE ALL ON public.transaction_audit_events FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.transaction_audit_events TO authenticated;

-- Keep claimant normalization and enforce ownership for corrections.
CREATE OR REPLACE FUNCTION public.app_protect_customer_claimant()
RETURNS trigger LANGUAGE plpgsql SET search_path = pg_catalog, public AS $$
BEGIN
  NEW.claimant_name := NULLIF(trim(NEW.claimant_name), '');
  IF TG_OP = 'UPDATE' AND NEW.claimant_name IS DISTINCT FROM OLD.claimant_name
     AND NOT public.app_is_admin()
     AND OLD.created_by_user_id IS DISTINCT FROM public.app_current_user_id() THEN
    RAISE EXCEPTION 'You are not authorized to correct this claimant name.';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_protect_customer_claimant ON public.transactions;
CREATE TRIGGER trg_protect_customer_claimant BEFORE INSERT OR UPDATE ON public.transactions
FOR EACH ROW EXECUTE FUNCTION public.app_protect_customer_claimant();
REVOKE ALL ON FUNCTION public.app_protect_customer_claimant() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.app_edit_transaction_claimant(
  p_transaction_id bigint,
  p_claimant_name text
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_actor bigint := public.app_current_user_id();
  v_tx public.transactions%ROWTYPE;
  v_name text := NULLIF(trim(p_claimant_name), '');
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Please sign in to edit transactions.'; END IF;
  IF v_name IS NULL THEN RAISE EXCEPTION 'Claimant name is required.'; END IF;
  IF length(v_name) > 160 THEN RAISE EXCEPTION 'Claimant name must be at most 160 characters.'; END IF;

  SELECT * INTO v_tx FROM public.transactions WHERE id = p_transaction_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Transaction not found.'; END IF;
  IF NOT public.app_is_admin() AND v_tx.created_by_user_id IS DISTINCT FROM v_actor THEN
    RAISE EXCEPTION 'You are not authorized to edit this transaction.';
  END IF;
  IF v_tx.is_deleted AND NOT (
    v_tx.deleted_by_user_id IS NULL
    AND v_tx.deleted_by_name IS NOT DISTINCT FROM 'Scheduled maintenance'
    AND v_tx.deletion_reason IS NOT DISTINCT FROM 'Automatic monthly archive'
  ) THEN RAISE EXCEPTION 'Deleted transactions cannot be edited.'; END IF;

  IF v_tx.claimant_name IS DISTINCT FROM v_name THEN
    UPDATE public.transactions SET claimant_name = v_name, updated_at = now()
    WHERE id = p_transaction_id;
    INSERT INTO public.transaction_audit_events(
      transaction_id, event_type, actor_user_id, old_claimant_name, new_claimant_name
    ) VALUES (p_transaction_id, 'claimant_updated', v_actor, v_tx.claimant_name, v_name);
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.app_edit_transaction_claimant(bigint, text) FROM PUBLIC, anon, authenticated;
-- Custom app sessions use the anon API role and are checked inside the RPC.
GRANT EXECUTE ON FUNCTION public.app_edit_transaction_claimant(bigint, text) TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.app_soft_delete_transaction(
  p_transaction_id bigint,
  p_reason text
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_actor bigint := public.app_current_user_id();
  v_tx public.transactions%ROWTYPE;
  v_reason text := NULLIF(trim(p_reason), '');
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Please sign in to delete transactions.'; END IF;
  IF v_reason IS NULL THEN RAISE EXCEPTION 'A deletion reason is required.'; END IF;
  IF length(v_reason) > 500 THEN RAISE EXCEPTION 'Deletion reason must be at most 500 characters.'; END IF;

  SELECT * INTO v_tx FROM public.transactions WHERE id = p_transaction_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Transaction not found.'; END IF;
  IF NOT public.app_is_admin() AND v_tx.created_by_user_id IS DISTINCT FROM v_actor THEN
    RAISE EXCEPTION 'You are not authorized to delete this transaction.';
  END IF;
  IF v_tx.is_deleted AND NOT (
    v_tx.deleted_by_user_id IS NULL AND v_tx.deleted_by_name IS NOT DISTINCT FROM 'Scheduled maintenance'
    AND v_tx.deletion_reason IS NOT DISTINCT FROM 'Automatic monthly archive'
  ) THEN
    RAISE EXCEPTION 'This transaction is already archived.';
  END IF;

  UPDATE public.transactions
  SET is_deleted = true, deleted_at = now(), deleted_by_user_id = v_actor,
      deleted_by_name = (SELECT u.full_name FROM public.users u WHERE u.id = v_actor),
      deletion_reason = v_reason, updated_at = now()
  WHERE id = p_transaction_id;
  INSERT INTO public.transaction_audit_events(transaction_id, event_type, actor_user_id, reason)
  VALUES (p_transaction_id, 'soft_deleted', v_actor, v_reason);
END $$;
REVOKE ALL ON FUNCTION public.app_soft_delete_transaction(bigint, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.app_soft_delete_transaction(bigint, text) TO anon, authenticated;

-- Application deletion must always use the audited soft-delete RPC.
REVOKE DELETE ON public.transactions FROM PUBLIC, anon, authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
