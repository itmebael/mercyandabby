-- GCORD: all November 8 revisions for the EXISTING database.
-- Run this file once in the Supabase SQL Editor as postgres; safe to rerun.
-- No base schema, table recreation, transaction deletion or historical cleanup.
-- All changes commit together. A failure rolls back the whole bundle.
BEGIN;
DO $preflight$
BEGIN
 IF to_regclass('public.transactions') IS NULL OR to_regclass('public.users') IS NULL
 OR to_regclass('public.scan_sessions') IS NULL OR to_regclass('public.user_sessions') IS NULL THEN
  RAISE EXCEPTION 'Existing GCORD schema is required. Do not run the destructive base schema on a live database.';
 END IF;
 IF to_regprocedure('public.app_current_user_id()') IS NULL
 OR to_regprocedure('public.app_is_admin()') IS NULL
 OR to_regprocedure('public.app_verify_password(text,text)') IS NULL
 OR to_regprocedure('public.app_verified_auth_email()') IS NULL THEN
  RAISE EXCEPTION 'Apply the existing session, verified-auth and earnings migrations first; see database/APPLY_REVISIONS.md.';
 END IF;
 IF to_regprocedure('extensions.crypt(text,text)') IS NULL THEN
  RAISE EXCEPTION 'Enable pgcrypto in the extensions schema using the existing verified-auth setup before applying this bundle.';
 END IF;
END $preflight$;

-- Source: 20261130_transaction_claim_columns.sql
-- Add the claim fields required by the transaction triggers on older databases.
ALTER TABLE public.transactions
  ADD COLUMN IF NOT EXISTS claimed_at timestamptz,
  ADD COLUMN IF NOT EXISTS claimed_by_name varchar(160);


-- Source: transaction_management_enhancements.sql
-- Transaction Management: actual receipt time, soft deletes, and audit history.
-- Run in Supabase SQL Editor after the existing GCORD schema migrations.
-- Safe to rerun.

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


-- Source: edit_transaction_details.sql
-- Apply after transaction_management_enhancements.sql and admin_staff_earnings.sql.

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


-- Source: 20261108_transaction_safeguards.sql
-- Apply AFTER edit_transaction_details.sql and 20260920_system_update.sql.
-- Existing claimed_at is Date Claimed; is_deleted/deleted_* are archive metadata.

ALTER TABLE public.transactions ADD COLUMN IF NOT EXISTS sender_name varchar(160);
ALTER TABLE public.transactions ADD COLUMN IF NOT EXISTS sender_number varchar(20);
ALTER TABLE public.transactions ADD COLUMN IF NOT EXISTS receipt_verification_status text NOT NULL DEFAULT 'requires_verification' CHECK (receipt_verification_status IN ('requires_verification','verified','not_applicable'));
ALTER TABLE public.transactions ADD COLUMN IF NOT EXISTS edit_count smallint NOT NULL DEFAULT 0;
ALTER TABLE public.transactions ADD COLUMN IF NOT EXISTS last_edited_at timestamptz;
ALTER TABLE public.transactions ADD COLUMN IF NOT EXISTS last_edited_by bigint REFERENCES public.users(id) ON DELETE SET NULL;
CREATE OR REPLACE FUNCTION public.app_transaction_revision_guard()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE actor bigint:=public.app_current_user_id(); changed boolean; other_details_changed boolean;
BEGIN
 IF TG_OP='UPDATE' AND COALESCE(current_setting('gcord.history_backfill',true),'')='on' THEN RETURN NEW; END IF;
 IF TG_OP='INSERT' THEN
  NEW.receipt_verification_status:=CASE WHEN NEW.source::text IN ('scan','upload') THEN 'requires_verification' ELSE 'not_applicable' END;
  IF NEW.txn_date IS NULL OR NEW.txn_date>(now() AT TIME ZONE 'Asia/Manila')::date THEN
   RAISE EXCEPTION 'Please select a valid transaction date; future dates are not allowed.';
  END IF;
  NEW.created_at:=now() AT TIME ZONE 'UTC'; NEW.updated_at:=NEW.created_at;
  NEW.is_deleted:=false; NEW.deleted_at:=NULL; NEW.deleted_by_user_id:=NULL; NEW.deleted_by_name:=NULL; NEW.deletion_reason:=NULL;
  NEW.edit_count:=0; NEW.last_edited_at:=NULL; NEW.last_edited_by:=NULL;
  RETURN NEW;
 END IF;
 IF NEW.source IS DISTINCT FROM OLD.source THEN RAISE EXCEPTION 'The saved entry source cannot be changed.'; END IF;
 IF ROW(NEW.ref_no,NEW.txn_date) IS DISTINCT FROM ROW(OLD.ref_no,OLD.txn_date) THEN
  RAISE EXCEPTION 'Reference Number, Transaction Date and Transaction Month cannot be changed after saving.';
 END IF;
 other_details_changed:=ROW(NEW.recipient_name,NEW.recipient_number,NEW.amount,NEW.txn_time,NEW.status,NEW.notes,NEW.sender_name,NEW.sender_number,NEW.claimed_at,NEW.claimed_by_name)
  IS DISTINCT FROM ROW(OLD.recipient_name,OLD.recipient_number,OLD.amount,OLD.txn_time,OLD.status,OLD.notes,OLD.sender_name,OLD.sender_number,OLD.claimed_at,OLD.claimed_by_name);
 changed:=other_details_changed OR NEW.claimant_name IS DISTINCT FROM OLD.claimant_name;
 IF NEW.created_by_user_id IS DISTINCT FROM OLD.created_by_user_id THEN RAISE EXCEPTION 'Transaction attribution cannot be changed.'; END IF;
 IF changed OR ROW(NEW.is_deleted,NEW.deleted_at,NEW.deleted_by_user_id,NEW.deleted_by_name,NEW.deletion_reason)
    IS DISTINCT FROM ROW(OLD.is_deleted,OLD.deleted_at,OLD.deleted_by_user_id,OLD.deleted_by_name,OLD.deletion_reason) THEN
  IF COALESCE(current_setting('gcord.maintenance',true),'')<>'on' AND (actor IS NULL OR (NOT public.app_is_admin() AND OLD.created_by_user_id IS DISTINCT FROM actor)) THEN
   RAISE EXCEPTION 'You are not authorized to modify this transaction.';
  END IF;
 END IF;
 IF NEW.receipt_verification_status IS DISTINCT FROM OLD.receipt_verification_status THEN
  RAISE EXCEPTION 'Receipt verification requires a trusted payment reconciliation process.';
 END IF;
 NEW.edit_count:=OLD.edit_count; NEW.last_edited_at:=OLD.last_edited_at; NEW.last_edited_by:=OLD.last_edited_by;
 IF changed THEN
  IF OLD.is_deleted AND (
   other_details_changed OR OLD.deleted_by_user_id IS NOT NULL
   OR OLD.deleted_by_name IS DISTINCT FROM 'Scheduled maintenance'
   OR OLD.deletion_reason IS DISTINCT FROM 'Automatic monthly archive'
  ) THEN RAISE EXCEPTION 'Archived transactions cannot be edited.'; END IF;
  IF OLD.edit_count>=1 AND other_details_changed THEN RAISE EXCEPTION 'This transaction has already been edited and cannot be edited again.'; END IF;
  NEW.edit_count:=GREATEST(1,OLD.edit_count); NEW.last_edited_at:=now(); NEW.last_edited_by:=actor;
 END IF;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS z_transaction_revision_guard ON public.transactions;
CREATE TRIGGER z_transaction_revision_guard BEFORE INSERT OR UPDATE ON public.transactions
 FOR EACH ROW EXECUTE FUNCTION public.app_transaction_revision_guard();
REVOKE ALL ON FUNCTION public.app_transaction_revision_guard() FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION public.app_log_transaction_revision()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE actor bigint:=public.app_current_user_id(); code text; description text; event_status public.system_logs.status%TYPE:='success';
BEGIN
 IF TG_OP='INSERT' THEN
  actor:=COALESCE(actor,NEW.created_by_user_id);
  IF NEW.status::text='duplicate' THEN
   code:='DUPLICATE_BLOCKED'; description:='Duplicate transaction blocked'; event_status:='warning';
  ELSE
   code:='TRANSACTION_CREATED';
   description:=CASE NEW.source::text
    WHEN 'manual' THEN 'Manual transaction saved'
    WHEN 'scan' THEN 'Transaction saved from a scanned receipt'
    WHEN 'upload' THEN 'Transaction saved from an uploaded receipt'
    ELSE 'Transaction created' END;
  END IF;
 ELSIF NEW.is_deleted AND (NOT OLD.is_deleted OR
    (OLD.deleted_by_user_id IS NULL AND NEW.deleted_by_user_id IS NOT NULL)) THEN
  IF COALESCE(current_setting('gcord.maintenance',true),'')='on' THEN
   code:='TRANSACTION_AUTOMATICALLY_ARCHIVED'; description:='Transaction archived by scheduled maintenance'; actor:=NULL;
  ELSE code:='TRANSACTION_ARCHIVED'; description:='Transaction archived'; END IF;
 ELSIF NEW.edit_count>OLD.edit_count OR NEW.claimant_name IS DISTINCT FROM OLD.claimant_name THEN code:='TRANSACTION_UPDATED'; description:='Transaction details updated';
 ELSE RETURN NEW; END IF;
 INSERT INTO public.system_logs(actor_user_id,actor_name,actor_role,action_code,message,status,transaction_id,meta_json)
 VALUES(actor,COALESCE((SELECT full_name FROM public.users WHERE id=actor),CASE WHEN code='TRANSACTION_AUTOMATICALLY_ARCHIVED' THEN 'Scheduled maintenance' END),(SELECT role FROM public.users WHERE id=actor),code,description,event_status,NEW.id,
 jsonb_build_object('reference',NEW.ref_no,'source',NEW.source,'archive_reason',CASE WHEN NEW.is_deleted THEN NEW.deletion_reason END,
 'before',CASE WHEN TG_OP='UPDATE' THEN to_jsonb(OLD)-'receipt_proof' ELSE NULL END,'after',to_jsonb(NEW)-'receipt_proof'));
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS transaction_revision_log ON public.transactions;
CREATE TRIGGER transaction_revision_log AFTER INSERT OR UPDATE ON public.transactions
 FOR EACH ROW EXECUTE FUNCTION public.app_log_transaction_revision();
REVOKE ALL ON FUNCTION public.app_log_transaction_revision() FROM PUBLIC,anon,authenticated;
REVOKE DELETE ON public.transactions FROM PUBLIC,anon,authenticated;
NOTIFY pgrst,'reload schema';


-- Source: 20261108_registration_age.sql
-- Add signup demographics and address fields to an existing GCORD database.
-- Run this after database/20260920_system_update.sql in Supabase SQL Editor.
-- Safe to rerun. Existing users keep NULL for fields they never provided.

ALTER TABLE public.users
  ADD COLUMN IF NOT EXISTS sex varchar(20),
  ADD COLUMN IF NOT EXISTS civil_status varchar(20),
  ADD COLUMN IF NOT EXISTS address_region_code varchar(10),
  ADD COLUMN IF NOT EXISTS address_region varchar(120),
  ADD COLUMN IF NOT EXISTS address_province_code varchar(10),
  ADD COLUMN IF NOT EXISTS address_province varchar(120),
  ADD COLUMN IF NOT EXISTS address_city_code varchar(10),
  ADD COLUMN IF NOT EXISTS address_city varchar(120),
  ADD COLUMN IF NOT EXISTS address_barangay_code varchar(10),
  ADD COLUMN IF NOT EXISTS address_barangay varchar(120),
  ADD COLUMN IF NOT EXISTS address_street varchar(160);

ALTER TABLE public.users DROP CONSTRAINT IF EXISTS users_sex_check;
ALTER TABLE public.users ADD CONSTRAINT users_sex_check
  CHECK (sex IS NULL OR sex IN ('Female', 'Male'));
ALTER TABLE public.users DROP CONSTRAINT IF EXISTS users_civil_status_check;
ALTER TABLE public.users ADD CONSTRAINT users_civil_status_check
  CHECK (civil_status IS NULL OR civil_status IN ('Single', 'Married', 'Widowed', 'Separated', 'Divorced'));

CREATE OR REPLACE FUNCTION public.app_complete_verified_signup(p_details jsonb, p_password text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,extensions AS $$
DECLARE
  v_email text := public.app_verified_auth_email();
  v_id bigint;
  v_birthday date;
  v_field text;
  v_address jsonb := p_details->'address';
BEGIN
  -- Normalize N/A before validating or storing signup details.
  FOREACH v_field IN ARRAY ARRAY['first_name', 'middle_name', 'last_name', 'extension_name'] LOOP
    IF lower(trim(p_details->>v_field)) = 'n/a' THEN
      p_details := jsonb_set(p_details, ARRAY[v_field], 'null'::jsonb);
    END IF;
  END LOOP;
  IF lower(trim(v_address->>'street')) = 'n/a' THEN
    v_address := jsonb_set(v_address, '{street}', 'null'::jsonb);
  END IF;
  IF COALESCE(p_details->>'phone', '') !~ '^[0-9]{11}$' THEN
    RAISE EXCEPTION 'Mobile number must contain exactly 11 digits.';
  END IF;
  PERFORM public.app_validate_new_password(p_password);
  IF p_details->>'password_confirmation' IS DISTINCT FROM p_password THEN RAISE EXCEPTION 'Passwords do not match.'; END IF;

  IF NULLIF(trim(p_details->>'first_name'), '') IS NULL
     OR NULLIF(trim(p_details->>'last_name'), '') IS NULL THEN
    RAISE EXCEPTION 'First name and last name are required.';
  END IF;
  IF length(concat_ws(' ', trim(p_details->>'first_name'), NULLIF(trim(p_details->>'middle_name'), ''),
       trim(p_details->>'last_name'), NULLIF(trim(p_details->>'extension_name'), ''))) > 160 THEN
    RAISE EXCEPTION 'Combined name must be at most 160 characters.';
  END IF;
  IF COALESCE(p_details->>'birthday', '') !~ '^\d{4}-\d{2}-\d{2}$' THEN
    RAISE EXCEPTION 'A valid date of birth is required.';
  END IF;
  v_birthday := (p_details->>'birthday')::date;
  IF v_birthday > ((now() AT TIME ZONE 'Asia/Manila')::date - interval '18 years')::date THEN
    RAISE EXCEPTION 'You must be at least 18 years old to register.';
  END IF;
  IF COALESCE(p_details->>'sex', '') NOT IN ('Female', 'Male') THEN
    RAISE EXCEPTION 'Select a valid sex.';
  END IF;
  IF COALESCE(p_details->>'civil_status', '') NOT IN ('Single', 'Married', 'Widowed', 'Separated', 'Divorced') THEN
    RAISE EXCEPTION 'Select a valid civil status.';
  END IF;
  IF COALESCE(v_address->'region'->>'code', '') !~ '^\d{10}$'
     OR NULLIF(trim(v_address->'region'->>'name'), '') IS NULL
     OR COALESCE(v_address->'city'->>'code', '') !~ '^\d{10}$'
     OR NULLIF(trim(v_address->'city'->>'name'), '') IS NULL
     OR COALESCE(v_address->'barangay'->>'code', '') !~ '^\d{10}$'
     OR NULLIF(trim(v_address->'barangay'->>'name'), '') IS NULL THEN
    RAISE EXCEPTION 'Select a valid region, city/municipality, and barangay.';
  END IF;
  IF (v_address->'province' IS NOT NULL AND v_address->'province' <> 'null'::jsonb)
     AND (COALESCE(v_address->'province'->>'code', '') !~ '^\d{10}$'
       OR NULLIF(trim(v_address->'province'->>'name'), '') IS NULL) THEN
    RAISE EXCEPTION 'Select a valid province.';
  END IF;
  IF length(COALESCE(v_address->>'street', '')) > 160 THEN
    RAISE EXCEPTION 'Street, sitio, or purok must be at most 160 characters.';
  END IF;
  IF EXISTS (SELECT 1 FROM public.users WHERE lower(email) = v_email) THEN
    RAISE EXCEPTION 'Account already exists. Please sign in or reset your password.';
  END IF;

  INSERT INTO public.users(
    username,email,password_hash,first_name,last_name,middle_name,extension_name,
    birthday,sex,civil_status,address_region_code,address_region,address_province_code,
    address_province,address_city_code,address_city,address_barangay_code,address_barangay,
    address_street,phone,role,status,verification_status,verified_at
  ) VALUES (
    'staff_' || replace(gen_random_uuid()::text, '-', ''), v_email,
    crypt(p_password, gen_salt('bf', 12)), trim(p_details->>'first_name'),
    trim(p_details->>'last_name'), NULLIF(trim(p_details->>'middle_name'), ''),
    NULLIF(trim(p_details->>'extension_name'), ''), v_birthday,
    p_details->>'sex', p_details->>'civil_status',
    v_address->'region'->>'code', v_address->'region'->>'name',
    v_address->'province'->>'code', v_address->'province'->>'name',
    v_address->'city'->>'code', v_address->'city'->>'name',
    v_address->'barangay'->>'code', v_address->'barangay'->>'name',
    NULLIF(trim(v_address->>'street'), ''), p_details->>'phone',
    'staff', 'active', 'pending', NULL
  ) RETURNING id INTO v_id;

  INSERT INTO public.user_security_settings(user_id,login_alerts,duplicate_alerts,require_reauth)
  VALUES(v_id,true,true,false) ON CONFLICT(user_id) DO NOTHING;
  RETURN v_id;
END $$;

REVOKE ALL ON FUNCTION public.app_complete_verified_signup(jsonb,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.app_complete_verified_signup(jsonb,text) TO authenticated;
NOTIFY pgrst, 'reload schema';

CREATE OR REPLACE FUNCTION public.app_admin_create_user(p_details jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,public,extensions
AS $$
DECLARE
  v_actor_id bigint := public.app_current_user_id();
  v_actor_role text := public.app_current_user_role()::text;
  v_id bigint;
  v_username text;
  v_email text := lower(trim(COALESCE(p_details->>'email','')));
  v_role text := COALESCE(p_details->>'role', 'staff');
  v_status text := COALESCE(p_details->>'status', 'active');
  v_address jsonb := p_details->'address';
  v_birthday date;
  v_field text;
BEGIN
  IF v_actor_id IS NULL OR v_actor_role NOT IN ('admin','super_admin') THEN
    RAISE EXCEPTION 'Admin access required.';
  END IF;
  FOREACH v_field IN ARRAY ARRAY['first_name', 'middle_name', 'last_name', 'extension_name', 'phone'] LOOP
    IF lower(trim(p_details->>v_field)) = 'n/a' THEN
      p_details := jsonb_set(p_details, ARRAY[v_field], 'null'::jsonb);
    END IF;
  END LOOP;
  IF lower(trim(v_address->>'street')) = 'n/a' THEN
    v_address := jsonb_set(v_address, '{street}', 'null'::jsonb);
  END IF;
  IF NULLIF(trim(p_details->>'first_name'), '') IS NULL
     OR NULLIF(trim(p_details->>'last_name'), '') IS NULL
     OR v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' THEN
    RAISE EXCEPTION 'Enter the required name and a valid email address.';
  END IF;
  IF v_role NOT IN ('admin','staff') OR v_status NOT IN ('active','inactive') THEN
    RAISE EXCEPTION 'Invalid role or account status.';
  END IF;
  IF COALESCE(p_details->>'password','') = '' OR length(p_details->>'password') < 8
     OR p_details->>'password' !~ '[A-Z]' OR p_details->>'password' !~ '[a-z]'
     OR p_details->>'password' !~ '[0-9]' OR p_details->>'password' !~ '[^A-Za-z0-9[:space:]]' THEN
    RAISE EXCEPTION 'Use at least 8 characters with uppercase, lowercase, a number, and a special character.';
  END IF;
  IF COALESCE(p_details->>'birthday','') !~ '^\d{4}-\d{2}-\d{2}$' THEN
    RAISE EXCEPTION 'A valid date of birth is required.';
  END IF;
  v_birthday := (p_details->>'birthday')::date;
  IF v_birthday > CURRENT_DATE THEN RAISE EXCEPTION 'Date of birth cannot be in the future.'; END IF;
  IF COALESCE(p_details->>'sex','') NOT IN ('Female','Male') THEN RAISE EXCEPTION 'Select a valid sex.'; END IF;
  IF COALESCE(p_details->>'civil_status','') NOT IN ('Single','Married','Widowed','Separated','Divorced') THEN RAISE EXCEPTION 'Select a valid civil status.'; END IF;
  IF COALESCE(v_address->'region'->>'code','') !~ '^\d{10}$'
     OR NULLIF(trim(v_address->'region'->>'name'),'') IS NULL
     OR COALESCE(v_address->'city'->>'code','') !~ '^\d{10}$'
     OR NULLIF(trim(v_address->'city'->>'name'),'') IS NULL
     OR COALESCE(v_address->'barangay'->>'code','') !~ '^\d{10}$'
     OR NULLIF(trim(v_address->'barangay'->>'name'),'') IS NULL THEN
    RAISE EXCEPTION 'Select a valid region, city/municipality, and barangay.';
  END IF;
  IF v_address->'region'->>'code' <> '1300000000'
     AND (COALESCE(v_address->'province'->>'code','') !~ '^\d{10}$'
       OR NULLIF(trim(v_address->'province'->>'name'),'') IS NULL) THEN
    RAISE EXCEPTION 'Select a valid province.';
  END IF;
  IF length(COALESCE(v_address->>'street','')) > 160 THEN RAISE EXCEPTION 'Street, sitio, or purok must be at most 160 characters.'; END IF;
  IF EXISTS (SELECT 1 FROM public.users WHERE lower(email)=v_email) THEN RAISE EXCEPTION 'An account with this email already exists.'; END IF;

  v_username := 'staff_' || replace(gen_random_uuid()::text,'-','');
  INSERT INTO public.users(
    username,email,password_hash,first_name,last_name,middle_name,extension_name,phone,role,status,
    birthday,sex,civil_status,address_region_code,address_region,address_province_code,address_province,
    address_city_code,address_city,address_barangay_code,address_barangay,address_street,
    verification_status,verified_at,verified_by_user_id
  ) VALUES (
    v_username,v_email,crypt(p_details->>'password',gen_salt('bf',12)),
    trim(p_details->>'first_name'),trim(p_details->>'last_name'),NULLIF(trim(p_details->>'middle_name'),''),
    NULLIF(trim(p_details->>'extension_name'),''),NULLIF(trim(p_details->>'phone'),''),v_role::public.user_role,v_status::public.user_status,
    v_birthday,p_details->>'sex',p_details->>'civil_status',
    v_address->'region'->>'code',v_address->'region'->>'name',
    v_address->'province'->>'code',v_address->'province'->>'name',
    v_address->'city'->>'code',v_address->'city'->>'name',
    v_address->'barangay'->>'code',v_address->'barangay'->>'name',
    NULLIF(trim(v_address->>'street'),''),'verified',now(),v_actor_id
  ) RETURNING id INTO v_id;

  INSERT INTO public.user_security_settings(user_id,login_alerts,duplicate_alerts,require_reauth)
  VALUES(v_id,true,true,false) ON CONFLICT(user_id) DO NOTHING;
  INSERT INTO public.system_logs(actor_user_id,actor_name,actor_role,action_code,message,status,icon)
  SELECT v_actor_id,full_name,role,'create_admin','Account created: '||v_email,'success','update'
  FROM public.users WHERE id=v_actor_id;
  RETURN (SELECT to_jsonb(u) - 'password_hash' FROM public.users u WHERE u.id=v_id);
END
$$;

REVOKE ALL ON FUNCTION public.app_admin_create_user(jsonb) FROM PUBLIC,anon,authenticated;
-- The app calls this RPC through Supabase's anon key and validates the
-- application session and admin role inside the SECURITY DEFINER function.
GRANT EXECUTE ON FUNCTION public.app_admin_create_user(jsonb) TO anon,authenticated;
NOTIFY pgrst,'reload schema';


-- Source: 20261108_registration_rejection.sql

ALTER TABLE public.users ADD COLUMN IF NOT EXISTS rejection_reason varchar(500);
ALTER TABLE public.users ADD COLUMN IF NOT EXISTS rejected_by bigint REFERENCES public.users(id) ON DELETE SET NULL;
ALTER TABLE public.users ADD COLUMN IF NOT EXISTS rejected_at timestamptz;
CREATE OR REPLACE FUNCTION public.app_registration_decision_guard()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE actor bigint:=public.app_current_user_id();
BEGIN
 IF NEW.verification_status IS DISTINCT FROM OLD.verification_status OR NEW.rejection_reason IS DISTINCT FROM OLD.rejection_reason THEN
  IF actor IS NULL OR NOT public.app_is_admin() THEN RAISE EXCEPTION 'Administrator access required.'; END IF;
  IF NEW.verification_status::text='verified' THEN NEW.verified_at:=now(); NEW.verified_by_user_id:=actor; END IF;
  IF NEW.verification_status::text='rejected' THEN
   IF NULLIF(trim(NEW.rejection_reason),'') IS NULL THEN RAISE EXCEPTION 'A rejection reason is required.'; END IF;
   NEW.rejection_reason:=trim(NEW.rejection_reason); NEW.rejected_by:=actor; NEW.rejected_at:=now();
   INSERT INTO public.system_logs(actor_user_id,actor_name,actor_role,action_code,message,meta_json)
   SELECT id,full_name,role,'REGISTRATION_REJECTED','Registration rejected: '||left(NEW.rejection_reason,470),
    jsonb_build_object('registration_user_id',NEW.id,'reason',NEW.rejection_reason) FROM public.users WHERE id=actor;
  END IF;
 END IF;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS registration_decision_guard ON public.users;
CREATE TRIGGER registration_decision_guard BEFORE UPDATE ON public.users FOR EACH ROW EXECUTE FUNCTION public.app_registration_decision_guard();
REVOKE ALL ON FUNCTION public.app_registration_decision_guard() FROM PUBLIC,anon,authenticated;
NOTIFY pgrst,'reload schema';


-- Source: 20261108_operations.sql
-- Run after the other November 8 migrations. Existing data is retained.

ALTER TABLE public.transactions ADD COLUMN IF NOT EXISTS sender_name varchar(160);
ALTER TABLE public.transactions ADD COLUMN IF NOT EXISTS sender_number varchar(20);
ALTER TABLE public.system_logs ADD COLUMN IF NOT EXISTS is_archived boolean NOT NULL DEFAULT false;
ALTER TABLE public.system_logs ADD COLUMN IF NOT EXISTS is_protected boolean NOT NULL DEFAULT true;
CREATE INDEX IF NOT EXISTS logs_archive_date_id_idx ON public.system_logs(is_archived,created_at DESC,id DESC);
CREATE INDEX IF NOT EXISTS transactions_active_date_staff_idx ON public.transactions(is_deleted,txn_date,created_by_user_id);

CREATE TABLE IF NOT EXISTS public.operational_policy (
 id boolean PRIMARY KEY DEFAULT true CHECK(id),
 monthly_archive boolean NOT NULL DEFAULT true,
 retention_schedule text NOT NULL DEFAULT 'monthly' CHECK(retention_schedule IN ('monthly','yearly')),
 retention_months integer NOT NULL DEFAULT 12 CHECK(retention_months BETWEEN 1 AND 120),
 retention_action text NOT NULL DEFAULT 'archive' CHECK(retention_action IN ('archive','delete')),
 last_cleanup_at timestamptz,
 updated_by bigint REFERENCES public.users(id) ON DELETE SET NULL,
 updated_at timestamptz NOT NULL DEFAULT now()
);
-- Enable monthly archiving for new installations; retain an administrator's saved policy.
ALTER TABLE public.operational_policy ALTER COLUMN monthly_archive SET DEFAULT true;
INSERT INTO public.operational_policy(id) VALUES(true) ON CONFLICT DO NOTHING;
ALTER TABLE public.operational_policy ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.operational_policy FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.app_get_operational_policy() RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
BEGIN
 IF NOT public.app_is_admin() THEN RAISE EXCEPTION 'Administrator access required.'; END IF;
 RETURN (SELECT to_jsonb(p) FROM public.operational_policy p WHERE id);
END $$;
CREATE OR REPLACE FUNCTION public.app_set_operational_policy(p_monthly_archive boolean,p_schedule text,p_months integer,p_action text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE actor bigint:=public.app_current_user_id();
BEGIN
 IF actor IS NULL OR NOT public.app_is_admin() THEN RAISE EXCEPTION 'Administrator access required.'; END IF;
 IF p_monthly_archive IS NULL OR p_schedule IS NULL OR p_schedule NOT IN ('monthly','yearly') OR p_months IS NULL OR p_months NOT BETWEEN 1 AND 120 OR p_action IS NULL OR p_action NOT IN ('archive','delete') THEN RAISE EXCEPTION 'Invalid retention policy.'; END IF;
 UPDATE public.operational_policy SET monthly_archive=p_monthly_archive,retention_schedule=p_schedule,retention_months=p_months,retention_action=p_action,updated_by=actor,updated_at=now() WHERE id;
 INSERT INTO public.system_logs(actor_user_id,actor_name,actor_role,action_code,message,meta_json)
 SELECT id,full_name,role,'RETENTION_POLICY_UPDATED','Archive and operational log policy updated',jsonb_build_object('months',p_months,'action',p_action,'schedule',p_schedule,'monthly_archive',p_monthly_archive) FROM public.users WHERE id=actor;
END $$;

-- Normalize new log names at the database boundary. Historical records remain intact.
CREATE OR REPLACE FUNCTION public.app_log_action_name(p_code text) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT CASE lower(p_code) WHEN 'login' THEN 'USER_LOGIN' WHEN 'logout' THEN 'USER_LOGOUT'
 WHEN 'create_transaction' THEN 'TRANSACTION_CREATED' WHEN 'duplicate_detected' THEN 'DUPLICATE_BLOCKED'
 WHEN 'change_password' THEN 'PASSWORD_CHANGED' WHEN 'verify_account' THEN 'REGISTRATION_REVIEWED'
 ELSE upper(regexp_replace(p_code,'[^a-zA-Z0-9]+','_','g')) END
$$;
CREATE OR REPLACE FUNCTION public.app_normalize_log() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
BEGIN
 NEW.action_code:=public.app_log_action_name(NEW.action_code);
 NEW.is_protected:=NEW.action_code NOT IN ('RECEIPT_SCANNED','RECEIPT_UPLOADED','RECEIPT_REJECTED');
 NEW.created_at:=now() AT TIME ZONE 'UTC';
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS normalize_log ON public.system_logs;
CREATE TRIGGER normalize_log BEFORE INSERT ON public.system_logs FOR EACH ROW EXECUTE FUNCTION public.app_normalize_log();
UPDATE public.system_logs SET meta_json=COALESCE(meta_json,'{}'::jsonb)||jsonb_build_object('legacy_action_code',action_code),action_code=public.app_log_action_name(action_code)
WHERE action_code IS DISTINCT FROM public.app_log_action_name(action_code);
REVOKE ALL ON FUNCTION public.app_log_action_name(text) FROM PUBLIC,anon,authenticated;
REVOKE INSERT,UPDATE,DELETE ON public.system_logs FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.app_session_audit() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE code text;
BEGIN
 IF TG_OP='INSERT' AND NEW.is_active THEN code:='USER_LOGIN';
 ELSIF TG_OP='UPDATE' AND OLD.is_active AND NOT NEW.is_active THEN code:='USER_LOGOUT';
 ELSE RETURN NEW; END IF;
 -- Older login RPCs also write a log; remove duplicate writes in the bundle below.
 INSERT INTO public.system_logs(actor_user_id,actor_name,actor_role,action_code,message)
 SELECT id,full_name,role,code,replace(code,'_',' ') FROM public.users WHERE id=NEW.user_id;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS session_activity_audit ON public.user_sessions;
CREATE TRIGGER session_activity_audit AFTER INSERT OR UPDATE ON public.user_sessions FOR EACH ROW EXECUTE FUNCTION public.app_session_audit();

CREATE OR REPLACE FUNCTION public.app_user_change_audit() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE actor bigint:=public.app_current_user_id(); code text;
BEGIN
 IF TG_OP='INSERT' THEN code:='USER_REGISTERED';
 ELSIF NEW.password_hash IS DISTINCT FROM OLD.password_hash THEN code:='PASSWORD_CHANGED';
 ELSIF NEW.verification_status IS DISTINCT FROM OLD.verification_status AND NEW.verification_status::text='verified' THEN code:='REGISTRATION_APPROVED';
 ELSIF ROW(NEW.role,NEW.status) IS DISTINCT FROM ROW(OLD.role,OLD.status) THEN code:='USER_ACCESS_UPDATED';
 ELSE RETURN NEW; END IF;
 INSERT INTO public.system_logs(actor_user_id,actor_name,actor_role,action_code,message,meta_json)
 SELECT id,full_name,role,code,replace(code,'_',' '),jsonb_build_object('user_id',NEW.id) FROM public.users WHERE id=COALESCE(actor,NEW.id);
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS user_change_audit ON public.users;
CREATE TRIGGER user_change_audit AFTER INSERT OR UPDATE ON public.users FOR EACH ROW EXECUTE FUNCTION public.app_user_change_audit();

-- Monthly transaction archives are reversible metadata updates. Never delete transactions.
CREATE OR REPLACE FUNCTION public.app_maintenance_internal() RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE p public.operational_policy%ROWTYPE; archive_count integer:=0; cleanup_count integer:=0; boundary timestamp; cutoff timestamp;
BEGIN

 PERFORM pg_advisory_xact_lock(827433,1);
 SELECT * INTO p FROM public.operational_policy WHERE id FOR UPDATE;
 boundary:=date_trunc('month',now() AT TIME ZONE 'Asia/Manila');
 IF p.monthly_archive THEN
  PERFORM set_config('gcord.maintenance','on',true);
  UPDATE public.transactions SET is_deleted=true,deleted_at=now(),deleted_by_user_id=NULL,deleted_by_name='Scheduled maintenance',deletion_reason='Automatic monthly archive',updated_at=now()
  WHERE NOT is_deleted AND created_at < (boundary AT TIME ZONE 'Asia/Manila') AT TIME ZONE 'UTC';
  GET DIAGNOSTICS archive_count=ROW_COUNT;
  PERFORM set_config('gcord.maintenance','off',true);
 END IF;
 IF p.last_cleanup_at IS NULL OR date_trunc(CASE WHEN p.retention_schedule='yearly' THEN 'year' ELSE 'month' END,p.last_cleanup_at AT TIME ZONE 'Asia/Manila') < date_trunc(CASE WHEN p.retention_schedule='yearly' THEN 'year' ELSE 'month' END,now() AT TIME ZONE 'Asia/Manila') THEN
  cutoff:=(now() - make_interval(months=>p.retention_months)) AT TIME ZONE 'UTC';
  IF p.retention_action='delete' THEN DELETE FROM public.system_logs WHERE NOT is_protected AND created_at<cutoff;
  ELSE UPDATE public.system_logs SET is_archived=true WHERE NOT is_protected AND NOT is_archived AND created_at<cutoff; END IF;
  GET DIAGNOSTICS cleanup_count=ROW_COUNT;
  UPDATE public.operational_policy SET last_cleanup_at=now() WHERE id;
 END IF;
 IF archive_count>0 OR cleanup_count>0 THEN
  INSERT INTO public.system_logs(action_code,message,meta_json) VALUES('MAINTENANCE_COMPLETED','Scheduled transaction archiving and operational log retention completed',jsonb_build_object('archived_transactions',archive_count,'cleaned_logs',cleanup_count));
 END IF;
 RETURN jsonb_build_object('archived_transactions',archive_count,'cleaned_logs',cleanup_count);
END $$;

CREATE OR REPLACE FUNCTION public.app_run_maintenance() RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
BEGIN
 IF NOT public.app_is_admin() THEN RAISE EXCEPTION 'Administrator access required.'; END IF;
 RETURN public.app_maintenance_internal();
END $$;
REVOKE ALL ON FUNCTION public.app_maintenance_internal() FROM PUBLIC,anon,authenticated;
-- Safe sender update: row lock, existing authorization/validation and the same edit budget.
CREATE OR REPLACE FUNCTION public.app_edit_transaction_parties(p_transaction_id bigint,p_details jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE oldrow public.transactions%ROWTYPE; result jsonb; sender text:=NULLIF(trim(p_details->>'sender'),''); phone text:=NULLIF(trim(p_details->>'sender_number'),'');
BEGIN
 SELECT * INTO oldrow FROM public.transactions WHERE id=p_transaction_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Transaction not found.'; END IF;
 IF public.app_current_user_id() IS NULL OR (NOT public.app_is_admin() AND oldrow.created_by_user_id IS DISTINCT FROM public.app_current_user_id()) THEN RAISE EXCEPTION 'Access denied.'; END IF;
 IF length(sender)>160 OR (phone IS NOT NULL AND phone !~ '^09[0-9]{9}$') THEN RAISE EXCEPTION 'Enter a valid sender name and mobile number.'; END IF;
 IF oldrow.source::text='manual' AND sender IS NULL THEN RAISE EXCEPTION 'Sender name is required.'; END IF;
 -- This one UPDATE consumes exactly one edit, even when multiple parties change.
 IF (p_details->>'ref') IS DISTINCT FROM oldrow.ref_no OR (p_details->>'date')::date IS DISTINCT FROM oldrow.txn_date THEN RAISE EXCEPTION 'Reference and transaction date cannot be changed.'; END IF;
 IF NULLIF(trim(p_details->>'recipient'),'') IS NULL OR length(trim(p_details->>'recipient'))>160 OR NULLIF(trim(p_details->>'claimant'),'') IS NULL OR length(trim(p_details->>'claimant'))>160 THEN RAISE EXCEPTION 'Recipient and claimant names are required (maximum 160 characters).'; END IF;
 IF p_details->>'number' !~ '^09[0-9]{9}$' OR p_details->>'number' IS NULL THEN RAISE EXCEPTION 'A valid recipient mobile number is required.'; END IF;
 IF (p_details->>'amount')::numeric IS NULL OR (p_details->>'amount')::numeric<=0 OR (p_details->>'amount')::numeric<>round((p_details->>'amount')::numeric,2) THEN RAISE EXCEPTION 'Enter a positive amount with at most two decimal places.'; END IF;
 IF NOT public.app_is_admin() AND ROW((p_details->>'amount')::numeric,p_details->>'status') IS DISTINCT FROM ROW(oldrow.amount,oldrow.status::text) THEN RAISE EXCEPTION 'Amount and status corrections require an administrator.'; END IF;
 IF length(p_details->>'notes')>500 THEN RAISE EXCEPTION 'Notes must be at most 500 characters.'; END IF;
 UPDATE public.transactions SET sender_name=sender,sender_number=phone,recipient_name=trim(p_details->>'recipient'),recipient_number=p_details->>'number',claimant_name=trim(p_details->>'claimant'),amount=(p_details->>'amount')::numeric,txn_time=(p_details->>'time')::time,status=(p_details->>'status')::public.txn_status,notes=NULLIF(trim(p_details->>'notes'),''),updated_at=now() WHERE id=p_transaction_id;
 RETURN jsonb_build_object('id',p_transaction_id);
END $$;

CREATE OR REPLACE FUNCTION public.app_prepare_claim()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
DECLARE v_original bigint;
BEGIN
  IF TG_OP='INSERT' THEN NEW.status:='verified'; NEW.matched_transaction_id:=NULL; END IF;
  IF TG_OP = 'UPDATE' THEN
    IF ROW(NEW.ref_no, NEW.amount, NEW.created_by_user_id, NEW.status,
           NEW.matched_transaction_id, NEW.claimed_at, NEW.claimed_by_name)
       IS DISTINCT FROM
       ROW(OLD.ref_no, OLD.amount, OLD.created_by_user_id, OLD.status,
           OLD.matched_transaction_id, OLD.claimed_at, OLD.claimed_by_name) THEN
      IF COALESCE(current_setting('gcord.claim_update',true),'')<>'on' AND NOT public.app_is_admin() THEN RAISE EXCEPTION 'Admin access required to modify a claim'; END IF;
      IF NEW.created_by_user_id IS DISTINCT FROM OLD.created_by_user_id
         OR (COALESCE(current_setting('gcord.claim_update',true),'')<>'on' AND (NEW.claimed_at IS DISTINCT FROM OLD.claimed_at OR NEW.claimed_by_name IS DISTINCT FROM OLD.claimed_by_name)) THEN
        RAISE EXCEPTION 'Claim staff and claim timestamp are immutable';
      END IF;
    END IF;
  END IF;
  IF TG_OP='UPDATE' AND NEW.ref_no IS NOT DISTINCT FROM OLD.ref_no AND NEW.status IS NOT DISTINCT FROM OLD.status THEN RETURN NEW; END IF;
  IF NEW.status <> 'verified' THEN RAISE EXCEPTION 'Transaction status must be Verified.'; END IF;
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


-- Timestamp is the existing Date Claimed storage; no second date column.
CREATE OR REPLACE FUNCTION public.app_set_claim_date(p_transaction_id bigint,p_date date) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE t public.transactions%ROWTYPE; actor bigint:=public.app_current_user_id();
BEGIN
 SELECT * INTO t FROM public.transactions WHERE id=p_transaction_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Transaction not found.'; END IF;
 IF actor IS NULL OR (NOT public.app_is_admin() AND t.created_by_user_id IS DISTINCT FROM actor) THEN RAISE EXCEPTION 'Access denied.'; END IF;
 IF t.edit_count>=1 THEN RAISE EXCEPTION 'This transaction has already been edited and cannot be edited again.'; END IF;
 IF t.is_deleted OR t.status::text<>'verified' THEN RAISE EXCEPTION 'Only active verified transactions may be claimed.'; END IF;
 IF p_date IS NULL OR p_date<t.txn_date OR p_date>(now() AT TIME ZONE 'Asia/Manila')::date THEN RAISE EXCEPTION 'Claim date must be between the transaction date and today.'; END IF;
 IF t.claimed_at IS NOT NULL AND (t.claimed_at AT TIME ZONE 'Asia/Manila')::date=p_date THEN RETURN; END IF;
 PERFORM set_config('gcord.claim_update','on',true);
 UPDATE public.transactions SET claimed_at=p_date::timestamp AT TIME ZONE 'Asia/Manila',claimed_by_name=(SELECT full_name FROM public.users WHERE id=actor),updated_at=now() WHERE id=t.id;
 PERFORM set_config('gcord.claim_update','off',true);
 INSERT INTO public.system_logs(actor_user_id,actor_name,actor_role,action_code,message,transaction_id,meta_json)
 SELECT id,full_name,role,'CLAIM_STATUS_CHANGED','Date Claimed recorded',t.id,jsonb_build_object('old_claimed_at',t.claimed_at,'date_claimed',p_date) FROM public.users WHERE id=actor;
END $$;

REVOKE ALL ON FUNCTION public.app_get_operational_policy(),public.app_set_operational_policy(boolean,text,integer,text),public.app_run_maintenance(),public.app_edit_transaction_parties(bigint,jsonb),public.app_set_claim_date(bigint,date) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.app_get_operational_policy(),public.app_set_operational_policy(boolean,text,integer,text),public.app_run_maintenance(),public.app_edit_transaction_parties(bigint,jsonb),public.app_set_claim_date(bigint,date) TO anon,authenticated;
REVOKE ALL ON FUNCTION public.app_normalize_log(),public.app_session_audit(),public.app_user_change_audit() FROM PUBLIC,anon,authenticated;
-- Keep claimant corrections available to the owner, using the same one-edit guard.
CREATE OR REPLACE FUNCTION public.app_protect_customer_claimant() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$
BEGIN
 NEW.claimant_name:=NULLIF(trim(NEW.claimant_name),'');
 IF TG_OP='UPDATE' AND NEW.claimant_name IS DISTINCT FROM OLD.claimant_name AND NOT public.app_is_admin() AND OLD.created_by_user_id IS DISTINCT FROM public.app_current_user_id() THEN RAISE EXCEPTION 'Access denied.'; END IF;
 RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION public.app_protect_user_access() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
BEGIN
 IF ROW(NEW.role,NEW.status) IS DISTINCT FROM ROW(OLD.role,OLD.status) THEN
  IF NOT public.app_is_admin() THEN RAISE EXCEPTION 'Administrator access required to change account access.'; END IF;
  IF NEW.id=public.app_current_user_id() AND (NEW.role IS DISTINCT FROM OLD.role OR NEW.status<>'active') THEN RAISE EXCEPTION 'You cannot remove your own administrator access.'; END IF;
 END IF;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS protect_user_access ON public.users;
CREATE TRIGGER protect_user_access BEFORE UPDATE ON public.users FOR EACH ROW EXECUTE FUNCTION public.app_protect_user_access();
REVOKE ALL ON FUNCTION public.app_protect_user_access() FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION public.app_validate_user_profile() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$
BEGIN
 IF TG_OP='INSERT' OR ROW(NEW.first_name,NEW.last_name,NEW.email,NEW.phone) IS DISTINCT FROM ROW(OLD.first_name,OLD.last_name,OLD.email,OLD.phone) THEN
  IF NULLIF(trim(NEW.first_name),'') IS NULL OR NULLIF(trim(NEW.last_name),'') IS NULL OR length(NEW.first_name)>80 OR length(NEW.last_name)>80 THEN RAISE EXCEPTION 'First name and last name are required (maximum 80 characters each).'; END IF;
  IF NEW.email IS NULL OR NEW.email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' THEN RAISE EXCEPTION 'A valid email address is required.'; END IF;
  IF NEW.phone IS NOT NULL AND NEW.phone !~ '^[+0-9 ()-]{7,20}$' THEN RAISE EXCEPTION 'Enter a valid mobile number.'; END IF;
 END IF;
 IF TG_OP='INSERT' AND (NEW.birthday IS NULL OR NEW.birthday>((now() AT TIME ZONE 'Asia/Manila')::date-interval '18 years')::date) THEN RAISE EXCEPTION 'You must be at least 18 years old to register.'; END IF;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS validate_user_profile ON public.users;
CREATE TRIGGER validate_user_profile BEFORE INSERT OR UPDATE ON public.users FOR EACH ROW EXECUTE FUNCTION public.app_validate_user_profile();
REVOKE ALL ON FUNCTION public.app_validate_user_profile() FROM PUBLIC,anon,authenticated;
-- Backfill existing edit history only after the claim trigger stops reclassifying unchanged references.
SELECT set_config('gcord.history_backfill','on',true);
UPDATE public.transactions t SET edit_count=1,last_edited_at=a.created_at,last_edited_by=a.actor_user_id
FROM (SELECT DISTINCT ON (transaction_id) transaction_id,created_at,actor_user_id FROM public.transaction_audit_events WHERE event_type IN ('transaction_updated','claimant_updated') ORDER BY transaction_id,created_at DESC,id DESC) a
WHERE t.id=a.transaction_id AND t.edit_count=0;
SELECT set_config('gcord.history_backfill','off',true);
-- Credential and approval metadata are writable only by their trusted RPCs/triggers.
REVOKE DELETE ON public.users FROM PUBLIC,anon,authenticated;
REVOKE UPDATE ON public.users FROM PUBLIC,anon,authenticated;
GRANT UPDATE(first_name,last_name,middle_initial,middle_name,extension_name,email,phone,role,status,verification_status,rejection_reason) ON public.users TO anon,authenticated;
DROP TRIGGER IF EXISTS trg_duplicate_alert_notification ON public.transactions;
REVOKE INSERT,UPDATE,DELETE ON public.notifications FROM PUBLIC,anon,authenticated;
NOTIFY pgrst,'reload schema';


-- Source: 20261108_receipt_provenance.sql

ALTER TABLE public.scan_sessions ADD COLUMN IF NOT EXISTS proof_token uuid UNIQUE;
ALTER TABLE public.scan_sessions ADD COLUMN IF NOT EXISTS proof_expires_at timestamptz;
ALTER TABLE public.scan_sessions ADD COLUMN IF NOT EXISTS proof_consumed_at timestamptz;
ALTER TABLE public.transactions ADD COLUMN IF NOT EXISTS receipt_proof uuid;
CREATE UNIQUE INDEX IF NOT EXISTS transaction_receipt_proof_unique ON public.transactions(receipt_proof) WHERE receipt_proof IS NOT NULL;
REVOKE INSERT,UPDATE,DELETE ON public.scan_sessions FROM PUBLIC,anon,authenticated;

-- Only the backend OCR route can attest what it extracted; it cannot attest payment authenticity.
CREATE OR REPLACE FUNCTION public.app_issue_receipt_proof(p_receipt jsonb,p_mode text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE actor bigint:=public.app_current_user_id(); token uuid:=gen_random_uuid(); d date; amt numeric; scan_id bigint;
BEGIN
 IF actor IS NULL THEN RAISE EXCEPTION 'Please sign in again.'; END IF;
 IF p_mode IS NULL OR p_mode NOT IN ('camera','upload') THEN RAISE EXCEPTION 'Invalid receipt mode.'; END IF;
 IF COALESCE(p_receipt->>'reference_number','') !~ '^[0-9]{13}$' OR NULLIF(trim(p_receipt->>'name'),'') IS NULL OR length(p_receipt->>'name')>160 OR COALESCE(p_receipt->>'raw_extraction','') !~* 'gcash' THEN RAISE EXCEPTION 'No recognizable GCash transaction receipt was found.'; END IF;
 d:=(p_receipt->>'date')::date; amt:=(p_receipt->>'amount')::numeric;
 IF d IS NULL OR d>(now() AT TIME ZONE 'Asia/Manila')::date OR amt IS NULL OR amt<=0 OR amt<>round(amt,2) THEN RAISE EXCEPTION 'Receipt date or amount is unreadable or invalid.'; END IF;
 INSERT INTO public.scan_sessions(user_id,mode,ocr_raw_text,parsed_recipient_name,parsed_recipient_number,parsed_ref_no,parsed_amount,parsed_txn_date,status,proof_token,proof_expires_at)
 VALUES(actor,p_mode::public.scan_mode,left(p_receipt->>'raw_extraction',20000),trim(p_receipt->>'name'),NULLIF(p_receipt->>'number',''),p_receipt->>'reference_number',amt,d,'parsed',token,now()+interval '20 minutes') RETURNING id INTO scan_id;
 INSERT INTO public.system_logs(actor_user_id,actor_name,actor_role,action_code,message,meta_json)
 SELECT id,full_name,role,CASE WHEN p_mode='upload' THEN 'RECEIPT_UPLOADED' ELSE 'RECEIPT_SCANNED' END,'GCash receipt information extracted; payment verification required',jsonb_build_object('scan_session_id',scan_id,'reference',p_receipt->>'reference_number') FROM public.users WHERE id=actor;
 RETURN token;
END $$;
REVOKE ALL ON FUNCTION public.app_issue_receipt_proof(jsonb,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.app_issue_receipt_proof(jsonb,text) TO service_role;

CREATE OR REPLACE FUNCTION public.app_log_receipt_failure(p_mode text,p_reason text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE actor bigint:=public.app_current_user_id(); description text;
BEGIN
 IF actor IS NULL THEN RAISE EXCEPTION 'Please sign in again.'; END IF;
 IF p_mode IS NULL OR p_mode NOT IN ('camera','upload') THEN RAISE EXCEPTION 'Invalid receipt mode.'; END IF;
 description:=CASE p_reason
  WHEN 'extraction_unavailable' THEN 'Receipt extraction service failed'
  WHEN 'unreadable_receipt' THEN 'Receipt could not be read or validated'
  WHEN 'proof_failed' THEN 'Extracted receipt could not be prepared for saving'
 END;
 IF description IS NULL THEN RAISE EXCEPTION 'Invalid receipt failure reason.'; END IF;
 INSERT INTO public.system_logs(actor_user_id,actor_name,actor_role,action_code,message,status,meta_json)
 SELECT id,full_name,role,'RECEIPT_REJECTED',description,'warning',jsonb_build_object('mode',p_mode,'reason',p_reason)
 FROM public.users WHERE id=actor;
END $$;
REVOKE ALL ON FUNCTION public.app_log_receipt_failure(text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.app_log_receipt_failure(text,text) TO service_role;

CREATE OR REPLACE FUNCTION public.app_validate_transaction_insert() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE proof public.scan_sessions%ROWTYPE; actor bigint:=public.app_current_user_id();
BEGIN
 IF actor IS NULL THEN RAISE EXCEPTION 'Please sign in again.'; END IF;
 IF NOT public.app_is_admin() AND NEW.created_by_user_id IS DISTINCT FROM actor THEN RAISE EXCEPTION 'Cannot create transactions for another staff member.'; END IF;
 IF NEW.ref_no !~ '^[0-9]{13}$' THEN RAISE EXCEPTION 'A valid 13-digit reference number is required.'; END IF;
 IF NEW.status <> 'verified' THEN RAISE EXCEPTION 'Transaction status must be Verified.'; END IF;
 IF NULLIF(trim(NEW.recipient_name),'') IS NULL OR NEW.recipient_number !~ '^09[0-9]{9}$' OR NULLIF(trim(NEW.claimant_name),'') IS NULL THEN RAISE EXCEPTION 'Recipient, valid mobile number and claimant are required.'; END IF;
 IF NEW.source::text IN ('scan','upload') THEN
  SELECT * INTO proof FROM public.scan_sessions WHERE proof_token=NEW.receipt_proof FOR UPDATE;
  IF NOT FOUND OR proof.user_id IS DISTINCT FROM actor OR proof.proof_expires_at<now() OR proof.proof_consumed_at IS NOT NULL THEN RAISE EXCEPTION 'Scan verification expired or missing. Please scan the receipt again.'; END IF;
  IF ROW(NEW.ref_no,NEW.txn_date,NEW.amount) IS DISTINCT FROM ROW(proof.parsed_ref_no,proof.parsed_txn_date,proof.parsed_amount) THEN RAISE EXCEPTION 'Extracted reference, date and amount cannot be changed. Scan the receipt again.'; END IF;
  IF (NEW.source::text='upload') IS DISTINCT FROM (proof.mode::text='upload') THEN RAISE EXCEPTION 'Receipt capture mode does not match.'; END IF;
  UPDATE public.scan_sessions SET proof_consumed_at=now(),status='saved' WHERE id=proof.id;
 ELSIF NEW.source::text='manual' THEN
  IF NULLIF(trim(NEW.sender_name),'') IS NULL THEN RAISE EXCEPTION 'Sender name is required.'; END IF;
  NEW.receipt_proof:=NULL;
 ELSE RAISE EXCEPTION 'Unsupported transaction entry workflow.';
 END IF;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS zy_validate_transaction_insert ON public.transactions;
CREATE TRIGGER zy_validate_transaction_insert BEFORE INSERT ON public.transactions FOR EACH ROW EXECUTE FUNCTION public.app_validate_transaction_insert();
REVOKE ALL ON FUNCTION public.app_validate_transaction_insert() FROM PUBLIC,anon,authenticated;
NOTIFY pgrst,'reload schema';


-- Source: 20261108_google_auth.sql

CREATE OR REPLACE FUNCTION public.app_login_verified_identity()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v_email text:=public.app_verified_auth_email(); u public.users%ROWTYPE; v_token text;
BEGIN
  SELECT * INTO u FROM public.users WHERE lower(email)=v_email FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('needs_registration',true,'email',v_email); END IF;
  IF u.verification_status::text='rejected' THEN RAISE EXCEPTION 'Registration rejected: %',COALESCE(u.rejection_reason,'Contact your administrator.'); END IF;
  IF u.status::text<>'active' OR COALESCE(u.verification_status::text,'pending') <> 'verified' THEN
    RAISE EXCEPTION 'Your account must be active and approved by your admin before signing in.';
  END IF;
  v_token:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
  UPDATE public.user_sessions SET is_active=false,ended_at=now() WHERE user_id=u.id AND is_active;
  INSERT INTO public.user_sessions(user_id,session_token,is_active) VALUES(u.id,v_token,true);
  UPDATE public.users SET last_login_at=now() WHERE id=u.id;
  RETURN jsonb_build_object('id',u.id,'username',u.username,'email',u.email,'first_name',u.first_name,
    'last_name',u.last_name,'full_name',u.full_name,'phone',u.phone,'role',u.role,'verification_status',u.verification_status,'session_token',v_token);
END $$;

REVOKE ALL ON FUNCTION public.app_login_verified_identity() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.app_login_verified_identity() TO authenticated;
NOTIFY pgrst,'reload schema';


-- Source: 20261108_auth_security.sql

CREATE OR REPLACE FUNCTION public.app_validate_new_password(p_password text)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
  IF p_password IS NULL OR length(p_password)<8 OR octet_length(p_password)>72
    OR p_password !~ '[A-Z]' OR p_password !~ '[a-z]' OR p_password !~ '[0-9]'
    OR p_password !~ '[^A-Za-z0-9[:space:]]' THEN
    RAISE EXCEPTION 'Use 8 or more characters, uppercase, lowercase, a number and a special character (maximum 72 bytes).';
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.app_validate_new_password(text) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION app_login(p_identifier TEXT, p_password TEXT)
RETURNS TABLE (
  ok BOOLEAN,
  message TEXT,
  session_token TEXT,
  user_id BIGINT,
  username VARCHAR,
  email VARCHAR,
  first_name VARCHAR,
  last_name VARCHAR,
  full_name VARCHAR,
  phone VARCHAR,
  role user_role
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  u users%ROWTYPE;
  v_token TEXT;
  v_id TEXT := lower(trim(BOTH FROM COALESCE(p_identifier, '')));
BEGIN
  IF v_id = '' OR COALESCE(p_password, '') = '' THEN
    RETURN QUERY SELECT FALSE, 'Enter username/email and password.'::TEXT,
      NULL::TEXT, NULL::BIGINT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR,
      NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::user_role;
    RETURN;
  END IF;

  SELECT * INTO u
  FROM users
  WHERE lower(users.email) = v_id OR lower(users.username) = v_id
  LIMIT 1 FOR UPDATE;

  IF NOT FOUND THEN
    RETURN QUERY SELECT FALSE, 'Account not found.'::TEXT,
      NULL::TEXT, NULL::BIGINT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR,
      NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::user_role;
    RETURN;
  END IF;

  IF NOT app_verify_password(p_password, u.password_hash) THEN
    RETURN QUERY SELECT FALSE, 'Incorrect password.'::TEXT,
      NULL::TEXT, NULL::BIGINT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR,
      NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::user_role;
    RETURN;
  END IF;

  IF u.status <> 'active' THEN
    RETURN QUERY SELECT FALSE, 'This account is inactive.'::TEXT,
      NULL::TEXT, NULL::BIGINT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR,
      NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::user_role;
    RETURN;
  END IF;

  IF COALESCE(u.verification_status::text, 'pending') <> 'verified' THEN
    RETURN QUERY SELECT FALSE,
      (CASE WHEN u.verification_status::text='rejected' THEN 'Registration rejected: '||COALESCE(u.rejection_reason,'Contact your administrator.') ELSE 'Account is not verified yet. Wait for Admin approval.' END)::TEXT,
      NULL::TEXT, NULL::BIGINT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR,
      NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::user_role;
    RETURN;
  END IF;

  UPDATE user_sessions
  SET is_active = FALSE, ended_at = NOW()
  WHERE user_sessions.user_id = u.id AND is_active = TRUE;

  v_token := replace(gen_random_uuid()::text, '-', '') || substr(replace(gen_random_uuid()::text, '-', ''), 1, 16);

  INSERT INTO user_sessions (user_id, session_token, is_active)
  VALUES (u.id, v_token, TRUE);

  UPDATE users SET last_login_at = NOW() WHERE users.id = u.id;

  RETURN QUERY SELECT TRUE, 'OK'::TEXT, v_token, u.id, u.username, u.email,
    u.first_name, u.last_name, u.full_name, u.phone, u.role;
END;
$$;


CREATE OR REPLACE FUNCTION public.app_logout() RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE actor bigint:=public.app_current_user_id();
BEGIN
 IF actor IS NULL THEN RETURN false; END IF;
 UPDATE public.user_sessions SET is_active=false,ended_at=now() WHERE user_id=actor AND session_token=public.app_session_token() AND is_active;
 RETURN true;
END $$;
DROP FUNCTION IF EXISTS public.app_change_password(text,text);
CREATE OR REPLACE FUNCTION public.app_change_password(p_current_password text,p_new_password text,p_confirm_password text) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,extensions AS $$
DECLARE actor bigint:=public.app_current_user_id(); u public.users%ROWTYPE;
BEGIN
 IF actor IS NULL THEN RETURN json_build_object('ok',false,'message','Please sign in again.'); END IF;
 SELECT * INTO u FROM public.users WHERE id=actor FOR UPDATE;
 IF NOT public.app_verify_password(p_current_password,u.password_hash) THEN RETURN json_build_object('ok',false,'message','Current password is incorrect.'); END IF;
 IF p_new_password IS NULL OR length(p_new_password)<8 OR octet_length(p_new_password)>72 THEN RETURN json_build_object('ok',false,'message','Use at least 8 characters (maximum 72 bytes).'); END IF;
 IF p_confirm_password IS DISTINCT FROM p_new_password THEN RETURN json_build_object('ok',false,'message','Passwords do not match.'); END IF;
 IF p_new_password=p_current_password THEN RETURN json_build_object('ok',false,'message','New password must be different from the current password.'); END IF;
 UPDATE public.users SET password_hash=extensions.crypt(p_new_password,extensions.gen_salt('bf',12)),updated_at=now() WHERE id=actor;
 UPDATE public.user_sessions SET is_active=false,ended_at=now() WHERE user_id=actor AND session_token IS DISTINCT FROM public.app_session_token() AND is_active;
 RETURN json_build_object('ok',true,'message','Password updated.');
END $$;
REVOKE ALL ON FUNCTION public.app_login(text,text),public.app_logout(),public.app_change_password(text,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.app_login(text,text),public.app_logout(),public.app_change_password(text,text,text) TO anon,authenticated;
NOTIFY pgrst,'reload schema';


-- Source: 20261108_transaction_api.sql

CREATE OR REPLACE FUNCTION public.app_create_transaction(p_details jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE actor bigint:=public.app_current_user_id(); owner_id bigint; saved public.transactions%ROWTYPE;
BEGIN
 IF actor IS NULL THEN RAISE EXCEPTION 'Please sign in again.'; END IF;
 owner_id:=COALESCE((p_details->>'created_by_user_id')::bigint,actor);
 IF owner_id<>actor AND NOT public.app_is_admin() THEN RAISE EXCEPTION 'Cannot create transactions for another staff member.'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.users WHERE id=owner_id AND status::text='active' AND verification_status::text='verified') THEN RAISE EXCEPTION 'Select an active approved staff member.'; END IF;
 IF p_details->>'source'='manual' AND NULLIF(p_details->>'txn_time','') IS NULL THEN RAISE EXCEPTION 'Transaction time is required.'; END IF;
 IF NULLIF(p_details->>'txn_date','') IS NULL THEN RAISE EXCEPTION 'Transaction date is required.'; END IF;
 IF (p_details->>'amount')::numeric IS NULL OR (p_details->>'amount')::numeric<=0 OR (p_details->>'amount')::numeric>9999999999.99 OR (p_details->>'amount')::numeric<>round((p_details->>'amount')::numeric,2) THEN RAISE EXCEPTION 'Enter a positive amount with at most two decimal places.'; END IF;
 IF NULLIF(p_details->>'sender_number','') IS NOT NULL AND p_details->>'sender_number' !~ '^09[0-9]{9}$' THEN RAISE EXCEPTION 'A valid sender mobile number is required.'; END IF;
 INSERT INTO public.transactions(ref_no,sender_name,sender_number,recipient_name,recipient_number,claimant_name,amount,txn_date,txn_time,source,created_by_user_id,receipt_proof)
 VALUES(p_details->>'ref_no',NULLIF(trim(p_details->>'sender_name'),''),NULLIF(trim(p_details->>'sender_number'),''),trim(p_details->>'recipient_name'),p_details->>'recipient_number',trim(p_details->>'claimant_name'),(p_details->>'amount')::numeric,(p_details->>'txn_date')::date,NULLIF(p_details->>'txn_time','')::time,(p_details->>'source')::public.txn_source,owner_id,NULLIF(p_details->>'receipt_proof','')::uuid)
 RETURNING * INTO saved;
 RETURN to_jsonb(saved);
END $$;
REVOKE ALL ON FUNCTION public.app_create_transaction(jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.app_create_transaction(jsonb) TO anon,authenticated;
-- Writes use locked RPCs. Direct REST calls cannot forge archive/edit metadata.
REVOKE INSERT,UPDATE,DELETE ON public.transactions FROM PUBLIC,anon,authenticated;
DROP FUNCTION IF EXISTS public.app_record_duplicate_scan(text);

CREATE OR REPLACE VIEW public.v_transaction_stats AS
SELECT count(*) AS total_transactions, count(*) AS verified_count,
       0::bigint AS duplicate_blocked, coalesce(sum(amount), 0) AS total_cash_out
FROM public.transactions
WHERE status = 'verified' AND (NOT is_deleted OR (
  deleted_by_user_id IS NULL AND deleted_by_name IS NOT DISTINCT FROM 'Scheduled maintenance'
  AND deletion_reason IS NOT DISTINCT FROM 'Automatic monthly archive'
));

CREATE OR REPLACE VIEW public.v_daily_transaction_trends AS
SELECT txn_date, count(*) AS total_count, count(*) AS verified_count,
       0::bigint AS duplicate_count, coalesce(sum(amount), 0) AS verified_amount
FROM public.transactions
WHERE status = 'verified' AND (NOT is_deleted OR (
  deleted_by_user_id IS NULL AND deleted_by_name IS NOT DISTINCT FROM 'Scheduled maintenance'
  AND deletion_reason IS NOT DISTINCT FROM 'Automatic monthly archive'
))
GROUP BY txn_date ORDER BY txn_date DESC;

CREATE OR REPLACE VIEW public.v_top_users_by_transactions AS
SELECT u.id AS user_id, u.full_name, u.role, count(t.id) AS transaction_count,
       coalesce(sum(t.amount), 0) AS total_cash_out
FROM public.users u
LEFT JOIN public.transactions t ON t.created_by_user_id = u.id AND t.status = 'verified'
  AND (NOT t.is_deleted OR (
    t.deleted_by_user_id IS NULL AND t.deleted_by_name IS NOT DISTINCT FROM 'Scheduled maintenance'
    AND t.deletion_reason IS NOT DISTINCT FROM 'Automatic monthly archive'
  ))
WHERE u.role = 'staff'
GROUP BY u.id, u.full_name, u.role
ORDER BY transaction_count DESC, total_cash_out DESC;

NOTIFY pgrst,'reload schema';


-- Source: 20261108_scheduler.sql
-- Supabase Cron runs even when no browser or local application server is open.

CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA pg_catalog;
SELECT cron.schedule('gcord-daily-maintenance','5 16 * * *','SELECT public.app_maintenance_internal();');

COMMIT;
