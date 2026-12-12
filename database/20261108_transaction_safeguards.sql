-- Apply AFTER edit_transaction_details.sql and 20260920_system_update.sql.
-- Existing claimed_at is Date Claimed; is_deleted/deleted_* are archive metadata.
BEGIN;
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
COMMIT;
