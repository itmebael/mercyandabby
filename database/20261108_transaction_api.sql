BEGIN;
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
COMMIT;
