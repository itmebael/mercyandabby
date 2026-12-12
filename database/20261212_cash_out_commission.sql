-- Apply after commission_tiers_earnings.sql. Existing ledger amounts are preserved.
BEGIN;

ALTER TABLE public.staff_earnings
  DROP CONSTRAINT IF EXISTS staff_earnings_commission_method_check;
ALTER TABLE public.staff_earnings
  ADD CONSTRAINT staff_earnings_commission_method_check
  CHECK (commission_method IN ('legacy', 'fixed_tier', 'no_matching_tier', 'proportional'));

CREATE OR REPLACE FUNCTION public.app_record_staff_earnings()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public AS $$
DECLARE
  v_previous public.staff_earnings%ROWTYPE;
  v_rate CONSTANT numeric := 20;
  v_basis CONSTANT numeric := 1000;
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

COMMIT;
