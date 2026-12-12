-- Apply after rls_privacy.sql. Covers duplicate scans and status corrections.
BEGIN;
-- Acquire both tables before changing triggers/policies. NOWAIT aborts if an
-- app request holds either table, rather than waiting while holding the other.
SET LOCAL lock_timeout = '5s';
LOCK TABLE public.transactions, public.notifications IN ACCESS EXCLUSIVE MODE NOWAIT;
CREATE OR REPLACE FUNCTION public.app_duplicate_alert_notification()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
DECLARE v_actor_name text;
BEGIN
  IF NEW.status <> 'duplicate' OR NEW.created_by_user_id IS NULL THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND OLD.status = 'duplicate' THEN RETURN NEW; END IF;
  SELECT full_name INTO v_actor_name FROM public.users WHERE id = NEW.created_by_user_id;
  INSERT INTO public.notifications
    (user_id, category, title, body, ref_no, transaction_id, severity, is_read)
  VALUES (NEW.created_by_user_id, 'alerts', 'Duplicate transaction detected',
    left(COALESCE(NULLIF(v_actor_name, ''), 'Staff') || ' recorded a blocked duplicate — Ref #' || NEW.ref_no, 500),
    NEW.ref_no, NEW.id, 'warning', false);
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.app_duplicate_alert_notification() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS trg_duplicate_alert_notification ON public.transactions;
CREATE TRIGGER trg_duplicate_alert_notification AFTER INSERT OR UPDATE OF status ON public.transactions
FOR EACH ROW EXECUTE FUNCTION public.app_duplicate_alert_notification();

-- Staff see their own inbox; admins can monitor alerts for every staff member.
DROP POLICY IF EXISTS notif_select ON public.notifications;
CREATE POLICY notif_select ON public.notifications FOR SELECT TO anon, authenticated
USING (public.app_is_admin() OR user_id = public.app_current_user_id());

-- Fill missing alerts for earlier duplicate attempts, without creating copies.
INSERT INTO public.notifications
  (user_id, category, title, body, ref_no, transaction_id, severity, is_read, created_at)
SELECT t.created_by_user_id, 'alerts', 'Duplicate transaction detected',
  left(COALESCE(NULLIF(u.full_name, ''), 'Staff') || ' recorded a blocked duplicate — Ref #' || t.ref_no, 500),
  t.ref_no, t.id, 'warning', false, t.created_at
FROM public.transactions t JOIN public.users u ON u.id = t.created_by_user_id
WHERE t.status = 'duplicate' AND NOT EXISTS (
  SELECT 1 FROM public.notifications n
  WHERE n.transaction_id = t.id AND n.user_id = t.created_by_user_id AND n.category = 'alerts'
);
NOTIFY pgrst, 'reload schema';
COMMIT;
