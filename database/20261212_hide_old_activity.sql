-- Hide pre-reset activity from signed-in screens while retaining the records.
-- Apply once to the intended Supabase project. Reapplying preserves the original cutoff.
BEGIN;

CREATE TABLE IF NOT EXISTS public.workspace_activity_cutoff (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  transaction_id bigint NOT NULL,
  system_log_id bigint NOT NULL
);
REVOKE ALL ON public.workspace_activity_cutoff FROM PUBLIC, anon, authenticated;

-- Wait for outstanding inserts before recording the last IDs in each table.
LOCK TABLE public.transactions, public.system_logs IN SHARE MODE;
INSERT INTO public.workspace_activity_cutoff (id, transaction_id, system_log_id)
VALUES (
  true,
  COALESCE((SELECT max(id) FROM public.transactions), 0),
  COALESCE((SELECT max(id) FROM public.system_logs), 0)
)
ON CONFLICT (id) DO NOTHING;

CREATE OR REPLACE FUNCTION public.app_transaction_visibility_cutoff()
RETURNS bigint LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
  SELECT COALESCE((SELECT transaction_id FROM public.workspace_activity_cutoff WHERE id), 0);
$$;

CREATE OR REPLACE FUNCTION public.app_system_log_visibility_cutoff()
RETURNS bigint LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
  SELECT COALESCE((SELECT system_log_id FROM public.workspace_activity_cutoff WHERE id), 0);
$$;

REVOKE ALL ON FUNCTION public.app_transaction_visibility_cutoff(), public.app_system_log_visibility_cutoff()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.app_transaction_visibility_cutoff(), public.app_system_log_visibility_cutoff()
  TO anon, authenticated;

-- Restrictive policies keep the existing role and ownership checks in force.
DROP POLICY IF EXISTS workspace_current_transactions ON public.transactions;
CREATE POLICY workspace_current_transactions ON public.transactions AS RESTRICTIVE
  FOR SELECT TO anon, authenticated
  USING (id > (SELECT public.app_transaction_visibility_cutoff()));

DROP POLICY IF EXISTS workspace_current_system_logs ON public.system_logs;
CREATE POLICY workspace_current_system_logs ON public.system_logs AS RESTRICTIVE
  FOR SELECT TO anon, authenticated
  USING (id > (SELECT public.app_system_log_visibility_cutoff()));

DROP POLICY IF EXISTS workspace_current_earnings ON public.staff_earnings;
CREATE POLICY workspace_current_earnings ON public.staff_earnings AS RESTRICTIVE
  FOR SELECT TO anon, authenticated
  USING (transaction_id > (SELECT public.app_transaction_visibility_cutoff()));


CREATE OR REPLACE VIEW public.v_transaction_stats AS
SELECT count(*) AS total_transactions, count(*) AS verified_count,
       0::bigint AS duplicate_blocked, coalesce(sum(amount), 0) AS total_cash_out
FROM public.transactions
WHERE id > (SELECT public.app_transaction_visibility_cutoff())
  AND status = 'verified' AND (NOT is_deleted OR (
  deleted_by_user_id IS NULL AND deleted_by_name IS NOT DISTINCT FROM 'Scheduled maintenance'
  AND deletion_reason IS NOT DISTINCT FROM 'Automatic monthly archive'
));

CREATE OR REPLACE VIEW public.v_daily_transaction_trends AS
SELECT txn_date, count(*) AS total_count, count(*) AS verified_count,
       0::bigint AS duplicate_count, coalesce(sum(amount), 0) AS verified_amount
FROM public.transactions
WHERE id > (SELECT public.app_transaction_visibility_cutoff())
  AND status = 'verified' AND (NOT is_deleted OR (
  deleted_by_user_id IS NULL AND deleted_by_name IS NOT DISTINCT FROM 'Scheduled maintenance'
  AND deletion_reason IS NOT DISTINCT FROM 'Automatic monthly archive'
))
GROUP BY txn_date ORDER BY txn_date DESC;

CREATE OR REPLACE VIEW public.v_top_users_by_transactions AS
SELECT u.id AS user_id, u.full_name, u.role, count(t.id) AS transaction_count,
       coalesce(sum(t.amount), 0) AS total_cash_out
FROM public.users u
LEFT JOIN public.transactions t ON t.created_by_user_id = u.id
  AND t.id > (SELECT public.app_transaction_visibility_cutoff()) AND t.status = 'verified'
  AND (NOT t.is_deleted OR (
    t.deleted_by_user_id IS NULL AND t.deleted_by_name IS NOT DISTINCT FROM 'Scheduled maintenance'
    AND t.deletion_reason IS NOT DISTINCT FROM 'Automatic monthly archive'
  ))
WHERE u.role = 'staff'
GROUP BY u.id, u.full_name, u.role
ORDER BY transaction_count DESC, total_cash_out DESC;



CREATE OR REPLACE FUNCTION public.app_staff_earnings_summary(p_staff_user_id bigint DEFAULT NULL)
RETURNS TABLE(staff_user_id bigint, today_earnings numeric, weekly_earnings numeric,
              monthly_earnings numeric, overall_earnings numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE v_uid bigint := public.app_current_user_id();
  v_target bigint := COALESCE(p_staff_user_id, v_uid);
  v_now timestamp := now() AT TIME ZONE 'Asia/Manila';
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF v_target <> v_uid AND NOT public.app_is_admin() THEN RAISE EXCEPTION 'Access denied'; END IF;
  RETURN QUERY SELECT v_target,
    COALESCE(sum(e.earnings) FILTER (WHERE e.earned_at >= (date_trunc('day', v_now) AT TIME ZONE 'Asia/Manila')), 0),
    COALESCE(sum(e.earnings) FILTER (WHERE e.earned_at >= (date_trunc('week', v_now) AT TIME ZONE 'Asia/Manila')), 0),
    COALESCE(sum(e.earnings) FILTER (WHERE e.earned_at >= (date_trunc('month', v_now) AT TIME ZONE 'Asia/Manila')), 0),
    COALESCE(sum(e.earnings), 0)
  FROM public.staff_earnings e WHERE e.staff_user_id = v_target AND NOT e.voided AND e.earned_at <= now()
    AND e.transaction_id > public.app_transaction_visibility_cutoff();
END $$;

CREATE OR REPLACE FUNCTION public.app_transaction_report(
  p_from date DEFAULT NULL, p_to date DEFAULT NULL, p_status text DEFAULT 'all',
  p_reference text DEFAULT NULL, p_transaction_id bigint DEFAULT NULL,
  p_limit integer DEFAULT 100, p_offset integer DEFAULT 0
) RETURNS SETOF public.transactions LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
DECLARE v_uid bigint := public.app_current_user_id(); v_admin boolean := public.app_is_admin();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF p_from > p_to THEN RAISE EXCEPTION 'Start date must not exceed end date'; END IF;
  IF p_status IS NULL OR p_status NOT IN ('all', 'verified', 'duplicate') THEN RAISE EXCEPTION 'Invalid status'; END IF;
  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 1000 OR p_offset IS NULL OR p_offset < 0 THEN
    RAISE EXCEPTION 'Limit must be 1..1000 and offset nonnegative';
  END IF;
  RETURN QUERY SELECT t.* FROM public.transactions t
  WHERE t.id > public.app_transaction_visibility_cutoff()
    AND (v_admin OR t.created_by_user_id = v_uid)
    AND (p_from IS NULL OR t.txn_date >= p_from) AND (p_to IS NULL OR t.txn_date <= p_to)
    AND (p_status = 'all' OR t.status::text = p_status)
    AND (NULLIF(trim(p_reference), '') IS NULL OR
      (regexp_replace(p_reference, '[^0-9]', '', 'g') <> '' AND
       strpos(t.ref_no, regexp_replace(p_reference, '[^0-9]', '', 'g')) > 0))
    AND (p_transaction_id IS NULL OR t.id = p_transaction_id)
  ORDER BY t.txn_date DESC, t.id DESC LIMIT p_limit OFFSET p_offset;
END $$;

CREATE OR REPLACE FUNCTION public.app_duplicate_claim_details(p_ref text)
RETURNS TABLE(transaction_id bigint, ref_no varchar, claimed_by_name varchar, claimed_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
  IF public.app_current_user_id() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  -- Legacy verified records use their saved record time when no claim timestamp exists.
  -- JSON access also supports schemas without the optional earnings claimed_at column.
  RETURN QUERY SELECT t.id, t.ref_no, NULLIF(trim(t.claimant_name), '')::varchar,
    COALESCE((to_jsonb(t)->>'claimed_at')::timestamptz, t.created_at::timestamptz)
  FROM public.transactions t
  WHERE regexp_replace(t.ref_no, '[^0-9]', '', 'g') = regexp_replace(COALESCE(p_ref, ''), '[^0-9]', '', 'g')
    AND t.id > public.app_transaction_visibility_cutoff()
    AND t.status = 'verified' ORDER BY t.id LIMIT 1;
END $$;

CREATE OR REPLACE FUNCTION public.app_find_transaction_by_ref(p_ref TEXT)
RETURNS TABLE (
  id BIGINT,
  ref_no VARCHAR,
  status txn_status,
  created_by_user_id BIGINT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_ref TEXT := regexp_replace(COALESCE(p_ref, ''), '[^0-9]', '', 'g');
BEGIN
  IF app_current_user_id() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  RETURN QUERY
  SELECT t.id, t.ref_no, t.status,
    CASE WHEN t.id > public.app_transaction_visibility_cutoff() THEN t.created_by_user_id END
  FROM transactions t
  WHERE t.ref_no = v_ref
  ORDER BY t.id ASC
  LIMIT 1;
END;
$$;

NOTIFY pgrst, 'reload schema';
COMMIT;
