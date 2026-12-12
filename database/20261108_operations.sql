-- Run after the other November 8 migrations. Existing data is retained.
BEGIN;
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
COMMIT;
