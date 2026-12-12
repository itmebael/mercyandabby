-- Apply after 20261212_cash_out_commission.sql.
BEGIN;

-- Initialize the new editable policy once, preserving subsequent admin changes.
DO $$
BEGIN
  IF to_regprocedure('public.app_get_cash_out_commission_rate()') IS NULL THEN
    INSERT INTO public.staff_earning_settings (id, earning_rate, transaction_basis)
    VALUES (true, 20, 1000)
    ON CONFLICT (id) DO UPDATE SET earning_rate = 20, transaction_basis = 1000,
      updated_by = NULL, updated_at = now();
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.app_get_cash_out_commission_rate()
RETURNS TABLE (earning_rate numeric, transaction_basis numeric)
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = pg_catalog, public AS $$
  SELECT s.earning_rate, s.transaction_basis
  FROM public.staff_earning_settings AS s
  WHERE s.id;
$$;

REVOKE ALL ON FUNCTION public.app_get_cash_out_commission_rate() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.app_get_cash_out_commission_rate() TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.app_set_earning_rate(p_rate numeric, p_basis numeric)
RETURNS public.staff_earning_settings LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
DECLARE v_result public.staff_earning_settings;
BEGIN
  IF NOT public.app_is_admin() THEN RAISE EXCEPTION 'Admin access required'; END IF;
  IF p_rate IS NULL OR p_basis IS NULL OR p_rate < 0 OR p_basis <= 0
     OR p_rate >= 10000000000 OR p_basis >= 10000000000
     OR p_rate <> round(p_rate, 2) OR p_basis <> round(p_basis, 2) THEN
    RAISE EXCEPTION 'Rate must be nonnegative and basis must be positive, within numeric(12,2) limits';
  END IF;
  UPDATE public.staff_earning_settings SET earning_rate = p_rate,
    transaction_basis = p_basis, updated_by = public.app_current_user_id(), updated_at = now()
  WHERE id RETURNING * INTO v_result;
  IF NOT FOUND THEN RAISE EXCEPTION 'Commission settings are missing'; END IF;
  RETURN v_result;
END $$;
REVOKE ALL ON FUNCTION public.app_set_earning_rate(numeric, numeric) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.app_set_earning_rate(numeric, numeric) TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.app_record_staff_earnings()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
DECLARE
  v_previous public.staff_earnings%ROWTYPE;
  v_rate numeric;
  v_basis numeric;
BEGIN
  IF NEW.status = 'duplicate' THEN
    UPDATE public.staff_earnings SET voided = true WHERE transaction_id = NEW.id;
    IF NEW.matched_transaction_id IS NOT NULL THEN
      INSERT INTO public.duplicate_events(ref_no, original_transaction_id, duplicate_transaction_id, amount)
      VALUES (NEW.ref_no, NEW.matched_transaction_id, NEW.id, NEW.amount)
      ON CONFLICT (original_transaction_id, duplicate_transaction_id) DO NOTHING;
    END IF;
    RETURN NEW;
  END IF;
  IF NEW.claimed_at IS NULL THEN RETURN NEW; END IF;
  SELECT * INTO v_previous FROM public.staff_earnings WHERE transaction_id = NEW.id FOR UPDATE;
  IF FOUND AND v_previous.transaction_amount = NEW.amount THEN
    -- Keep the original commission when the transaction amount is unchanged.
    UPDATE public.staff_earnings SET voided = false WHERE transaction_id = NEW.id;
    RETURN NEW;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.users WHERE id = NEW.created_by_user_id AND role = 'staff') THEN
    RETURN NEW;
  END IF;
  SELECT earning_rate, transaction_basis INTO STRICT v_rate, v_basis
    FROM public.staff_earning_settings WHERE id;
  INSERT INTO public.staff_earnings
    (transaction_id, staff_user_id, transaction_amount, earning_rate, transaction_basis,
     earnings, earned_at, commission_tier_id, tier_min_amount, tier_max_amount, commission_method)
  VALUES (NEW.id, NEW.created_by_user_id, NEW.amount, v_rate,
    v_basis, round(NEW.amount * v_rate / v_basis, 2), NEW.claimed_at,
    NULL, NULL, NULL, 'proportional')
  ON CONFLICT (transaction_id) DO UPDATE SET
    transaction_amount = EXCLUDED.transaction_amount, earnings = EXCLUDED.earnings,
    earning_rate = EXCLUDED.earning_rate, transaction_basis = EXCLUDED.transaction_basis,
    commission_tier_id = EXCLUDED.commission_tier_id, tier_min_amount = EXCLUDED.tier_min_amount,
    tier_max_amount = EXCLUDED.tier_max_amount, commission_method = EXCLUDED.commission_method,
    voided = false;
  -- An amount correction uses the current rate and retains the original claim time.
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.app_record_staff_earnings() FROM PUBLIC, anon, authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
