-- Run in the Supabase SQL Editor on the existing database.
-- Count both admin roles supported by the application, without changing roles.
BEGIN;
CREATE OR REPLACE VIEW public.v_admin_account_stats AS
SELECT
  COALESCE(SUM(CASE WHEN role::text IN ('admin', 'super_admin') THEN 1 ELSE 0 END), 0)::BIGINT AS total_admins,
  COALESCE(SUM(CASE WHEN role::text = 'staff' THEN 1 ELSE 0 END), 0)::BIGINT AS total_staff,
  COALESCE(SUM(CASE WHEN status::text = 'active' THEN 1 ELSE 0 END), 0)::BIGINT AS active_accounts,
  COALESCE(SUM(CASE WHEN status::text = 'inactive' THEN 1 ELSE 0 END), 0)::BIGINT AS inactive_accounts,
  COALESCE(SUM(CASE WHEN role::text = 'super_admin' THEN 1 ELSE 0 END), 0)::BIGINT AS super_admin_count
FROM public.users;
NOTIFY pgrst, 'reload schema';
COMMIT;

-- Verify the counts after applying the correction.
SELECT * FROM public.v_admin_account_stats;
