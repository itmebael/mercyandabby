-- Supabase Cron runs even when no browser or local application server is open.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA pg_catalog;
SELECT cron.schedule('gcord-daily-maintenance','5 16 * * *','SELECT public.app_maintenance_internal();');
COMMIT;
