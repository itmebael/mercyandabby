-- Fix installed transaction RPCs for x-gcord-session authentication.
-- The anon API role can invoke these functions; each function validates the
-- active app session and enforces admin/owner access before changing a row.
BEGIN;
REVOKE ALL ON FUNCTION public.app_soft_delete_transaction(bigint,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.app_soft_delete_transaction(bigint,text) TO anon, authenticated;
REVOKE ALL ON FUNCTION public.app_edit_transaction_claimant(bigint,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.app_edit_transaction_claimant(bigint,text) TO anon, authenticated;
DO $$
BEGIN
  IF to_regprocedure('public.app_edit_transaction(bigint,text,text,text,text,numeric,date,time,text,text,text)') IS NOT NULL THEN
    REVOKE ALL ON FUNCTION public.app_edit_transaction(bigint,text,text,text,text,numeric,date,time,text,text,text) FROM PUBLIC;
    GRANT EXECUTE ON FUNCTION public.app_edit_transaction(bigint,text,text,text,text,numeric,date,time,text,text,text) TO anon, authenticated;
  END IF;
END $$;
NOTIFY pgrst, 'reload schema';
COMMIT;
