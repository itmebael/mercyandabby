BEGIN;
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
COMMIT;
