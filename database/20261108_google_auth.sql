BEGIN;
CREATE OR REPLACE FUNCTION public.app_login_verified_identity()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v_email text:=public.app_verified_auth_email(); u public.users%ROWTYPE; v_token text;
BEGIN
  SELECT * INTO u FROM public.users WHERE lower(email)=v_email FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('needs_registration',true,'email',v_email); END IF;
  IF u.verification_status::text='rejected' THEN RAISE EXCEPTION 'Registration rejected: %',COALESCE(u.rejection_reason,'Contact your administrator.'); END IF;
  IF u.status::text<>'active' OR COALESCE(u.verification_status::text,'pending') <> 'verified' THEN
    RAISE EXCEPTION 'Your account must be active and approved by your admin before signing in.';
  END IF;
  v_token:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
  UPDATE public.user_sessions SET is_active=false,ended_at=now() WHERE user_id=u.id AND is_active;
  INSERT INTO public.user_sessions(user_id,session_token,is_active) VALUES(u.id,v_token,true);
  UPDATE public.users SET last_login_at=now() WHERE id=u.id;
  RETURN jsonb_build_object('id',u.id,'username',u.username,'email',u.email,'first_name',u.first_name,
    'last_name',u.last_name,'full_name',u.full_name,'phone',u.phone,'role',u.role,'verification_status',u.verification_status,'session_token',v_token);
END $$;

REVOKE ALL ON FUNCTION public.app_login_verified_identity() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.app_login_verified_identity() TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
