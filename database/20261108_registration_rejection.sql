BEGIN;
ALTER TABLE public.users ADD COLUMN IF NOT EXISTS rejection_reason varchar(500);
ALTER TABLE public.users ADD COLUMN IF NOT EXISTS rejected_by bigint REFERENCES public.users(id) ON DELETE SET NULL;
ALTER TABLE public.users ADD COLUMN IF NOT EXISTS rejected_at timestamptz;
CREATE OR REPLACE FUNCTION public.app_registration_decision_guard()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE actor bigint:=public.app_current_user_id();
BEGIN
 IF NEW.verification_status IS DISTINCT FROM OLD.verification_status OR NEW.rejection_reason IS DISTINCT FROM OLD.rejection_reason THEN
  IF actor IS NULL OR NOT public.app_is_admin() THEN RAISE EXCEPTION 'Administrator access required.'; END IF;
  IF NEW.verification_status::text='verified' THEN NEW.verified_at:=now(); NEW.verified_by_user_id:=actor; END IF;
  IF NEW.verification_status::text='rejected' THEN
   IF NULLIF(trim(NEW.rejection_reason),'') IS NULL THEN RAISE EXCEPTION 'A rejection reason is required.'; END IF;
   NEW.rejection_reason:=trim(NEW.rejection_reason); NEW.rejected_by:=actor; NEW.rejected_at:=now();
   INSERT INTO public.system_logs(actor_user_id,actor_name,actor_role,action_code,message,meta_json)
   SELECT id,full_name,role,'REGISTRATION_REJECTED','Registration rejected: '||left(NEW.rejection_reason,470),
    jsonb_build_object('registration_user_id',NEW.id,'reason',NEW.rejection_reason) FROM public.users WHERE id=actor;
  END IF;
 END IF;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS registration_decision_guard ON public.users;
CREATE TRIGGER registration_decision_guard BEFORE UPDATE ON public.users FOR EACH ROW EXECUTE FUNCTION public.app_registration_decision_guard();
REVOKE ALL ON FUNCTION public.app_registration_decision_guard() FROM PUBLIC,anon,authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
