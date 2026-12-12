-- Apply after transaction_management_enhancements.sql and admin_staff_earnings.sql.
BEGIN;

ALTER TABLE public.transaction_audit_events
  ADD COLUMN IF NOT EXISTS old_details jsonb,
  ADD COLUMN IF NOT EXISTS new_details jsonb;
ALTER TABLE public.transaction_audit_events
  DROP CONSTRAINT IF EXISTS transaction_audit_events_event_type_check;
ALTER TABLE public.transaction_audit_events
  ADD CONSTRAINT transaction_audit_events_event_type_check
  CHECK (event_type IN ('claimant_updated', 'transaction_updated', 'soft_deleted'));

-- Permit admin reference corrections while preserving attribution, duplicate
-- serialization, and the existing earnings triggers.
CREATE OR REPLACE FUNCTION public.app_prepare_claim()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
DECLARE v_original bigint;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF ROW(NEW.ref_no, NEW.amount, NEW.created_by_user_id, NEW.status,
           NEW.matched_transaction_id, NEW.claimed_at, NEW.claimed_by_name)
       IS DISTINCT FROM
       ROW(OLD.ref_no, OLD.amount, OLD.created_by_user_id, OLD.status,
           OLD.matched_transaction_id, OLD.claimed_at, OLD.claimed_by_name) THEN
      IF NOT public.app_is_admin() THEN RAISE EXCEPTION 'Admin access required to modify a claim'; END IF;
      IF NEW.created_by_user_id IS DISTINCT FROM OLD.created_by_user_id
         OR NEW.claimed_at IS DISTINCT FROM OLD.claimed_at
         OR NEW.claimed_by_name IS DISTINCT FROM OLD.claimed_by_name THEN
        RAISE EXCEPTION 'Claim staff and claim timestamp are immutable';
      END IF;
    END IF;
  END IF;
  NEW.ref_no := regexp_replace(COALESCE(NEW.ref_no, ''), '[^0-9]', '', 'g');
  IF NEW.ref_no = '' THEN RAISE EXCEPTION 'Reference number is required'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(NEW.ref_no, 0));
  SELECT t.id INTO v_original FROM public.transactions t
  WHERE regexp_replace(t.ref_no, '[^0-9]', '', 'g') = NEW.ref_no
    AND t.status = 'verified' AND t.id <> NEW.id ORDER BY t.id LIMIT 1;
  IF v_original IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'GC001', MESSAGE = 'This reference has already been claimed.';
  ELSIF NEW.status = 'verified' OR (TG_OP = 'UPDATE' AND NEW.ref_no IS DISTINCT FROM OLD.ref_no) THEN
    NEW.matched_transaction_id := NULL;
  END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.claimed_at := NULL; NEW.claimed_by_name := NULL;
  END IF;
  IF NEW.status = 'verified' AND NEW.claimed_at IS NULL
     AND (TG_OP = 'INSERT' OR OLD.status IS DISTINCT FROM NEW.status) THEN
    NEW.claimed_at := clock_timestamp();
    SELECT full_name INTO NEW.claimed_by_name FROM public.users WHERE id = NEW.created_by_user_id;
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.app_edit_transaction(
  p_transaction_id bigint, p_ref_no text, p_recipient_name text,
  p_claimant_name text, p_recipient_number text, p_amount numeric,
  p_txn_date date, p_txn_time time, p_status text, p_source text, p_notes text
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_actor bigint := public.app_current_user_id();
  v_old public.transactions%ROWTYPE;
  v_new public.transactions%ROWTYPE;
  v_ref text := trim(p_ref_no);
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Please sign in to edit transactions.'; END IF;
  SELECT * INTO v_old FROM public.transactions WHERE id = p_transaction_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Transaction not found.'; END IF;
  IF NOT public.app_is_admin() AND v_old.created_by_user_id IS DISTINCT FROM v_actor THEN
    RAISE EXCEPTION 'You are not authorized to edit this transaction.';
  END IF;
  IF v_old.is_deleted THEN RAISE EXCEPTION 'Deleted transactions cannot be edited.'; END IF;
  IF v_ref IS NULL OR v_ref !~ '^[0-9]{1,32}$' THEN RAISE EXCEPTION 'Enter a valid reference number (up to 32 digits).'; END IF;
  IF NULLIF(trim(p_recipient_name), '') IS NULL OR length(trim(p_recipient_name)) > 160 THEN
    RAISE EXCEPTION 'Recipient name is required and must be at most 160 characters.';
  END IF;
  IF length(trim(p_claimant_name)) > 160 THEN RAISE EXCEPTION 'Claimant name must be at most 160 characters.'; END IF;
  IF NULLIF(trim(p_recipient_number), '') IS NULL OR length(trim(p_recipient_number)) > 20 THEN
    RAISE EXCEPTION 'Recipient phone number is required and must be at most 20 characters.';
  END IF;
  IF p_amount IS NULL OR p_amount <= 0 OR p_amount > 9999999999.99
     OR p_amount <> round(p_amount, 2) THEN RAISE EXCEPTION 'Enter a positive amount with at most two decimal places.'; END IF;
  IF p_txn_date IS NULL THEN RAISE EXCEPTION 'Transaction date is required.'; END IF;
  IF p_status IS NULL OR p_status <> 'verified' THEN RAISE EXCEPTION 'Invalid transaction status.'; END IF;
  IF p_source IS NULL OR p_source NOT IN ('scan', 'manual', 'upload', 'seed') THEN RAISE EXCEPTION 'Invalid transaction source.'; END IF;
  IF length(trim(p_notes)) > 500 THEN RAISE EXCEPTION 'Notes must be at most 500 characters.'; END IF;
  IF NOT public.app_is_admin() AND
     ROW(v_ref, p_amount, p_status) IS DISTINCT FROM ROW(v_old.ref_no::text, v_old.amount, v_old.status::text) THEN
    RAISE EXCEPTION 'Reference, amount, and status corrections require an admin.';
  END IF;

  UPDATE public.transactions SET
    ref_no = v_ref, recipient_name = trim(p_recipient_name),
    claimant_name = NULLIF(trim(p_claimant_name), ''),
    recipient_number = trim(p_recipient_number), amount = p_amount,
    txn_date = p_txn_date, txn_time = p_txn_time,
    status = p_status::public.txn_status, source = p_source::public.txn_source,
    notes = NULLIF(trim(p_notes), ''), updated_at = now()
  WHERE id = p_transaction_id RETURNING * INTO v_new;

  INSERT INTO public.transaction_audit_events
    (transaction_id, event_type, actor_user_id, old_claimant_name, new_claimant_name, old_details, new_details)
  VALUES (p_transaction_id, 'transaction_updated', v_actor,
    v_old.claimant_name, v_new.claimant_name, to_jsonb(v_old), to_jsonb(v_new));
  RETURN jsonb_build_object('id', v_new.id, 'status', v_new.status);
END $$;
REVOKE ALL ON FUNCTION public.app_edit_transaction(bigint,text,text,text,text,numeric,date,time,text,text,text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.app_edit_transaction(bigint,text,text,text,text,numeric,date,time,text,text,text)
  TO anon, authenticated;
-- Also repair delete/claimant permissions for existing custom app sessions.
GRANT EXECUTE ON FUNCTION public.app_soft_delete_transaction(bigint,text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.app_edit_transaction_claimant(bigint,text) TO anon, authenticated;
NOTIFY pgrst, 'reload schema';
COMMIT;
