BEGIN;
DROP FUNCTION IF EXISTS public.app_record_duplicate_scan(text);
NOTIFY pgrst, 'reload schema';
COMMIT;
