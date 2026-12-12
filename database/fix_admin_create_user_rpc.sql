-- Run in the Supabase SQL Editor if admin staff creation reports that
-- public.app_admin_create_user(p_details) is missing from the schema cache.
-- First apply signup_demographics.sql if this function has not been installed.
BEGIN;

DO $$
BEGIN
  IF to_regprocedure('public.app_admin_create_user(jsonb)') IS NULL THEN
    RAISE EXCEPTION 'Missing public.app_admin_create_user(jsonb). Apply database/signup_demographics.sql first.';
  END IF;
END $$;

-- Custom app sessions are validated by the function itself; Supabase RPC uses anon.
GRANT EXECUTE ON FUNCTION public.app_admin_create_user(jsonb) TO anon, authenticated;
NOTIFY pgrst, 'reload schema';

COMMIT;
