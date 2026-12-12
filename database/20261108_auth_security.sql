BEGIN;
CREATE OR REPLACE FUNCTION public.app_validate_new_password(p_password text)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
  IF p_password IS NULL OR length(p_password)<8 OR octet_length(p_password)>72
    OR p_password !~ '[A-Z]' OR p_password !~ '[a-z]' OR p_password !~ '[0-9]'
    OR p_password !~ '[^A-Za-z0-9[:space:]]' THEN
    RAISE EXCEPTION 'Use 8 or more characters, uppercase, lowercase, a number and a special character (maximum 72 bytes).';
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.app_validate_new_password(text) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION app_login(p_identifier TEXT, p_password TEXT)
RETURNS TABLE (
  ok BOOLEAN,
  message TEXT,
  session_token TEXT,
  user_id BIGINT,
  username VARCHAR,
  email VARCHAR,
  first_name VARCHAR,
  last_name VARCHAR,
  full_name VARCHAR,
  phone VARCHAR,
  role user_role
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  u users%ROWTYPE;
  v_token TEXT;
  v_id TEXT := lower(trim(BOTH FROM COALESCE(p_identifier, '')));
BEGIN
  IF v_id = '' OR COALESCE(p_password, '') = '' THEN
    RETURN QUERY SELECT FALSE, 'Enter username/email and password.'::TEXT,
      NULL::TEXT, NULL::BIGINT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR,
      NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::user_role;
    RETURN;
  END IF;

  SELECT * INTO u
  FROM users
  WHERE lower(users.email) = v_id OR lower(users.username) = v_id
  LIMIT 1 FOR UPDATE;

  IF NOT FOUND THEN
    RETURN QUERY SELECT FALSE, 'Account not found.'::TEXT,
      NULL::TEXT, NULL::BIGINT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR,
      NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::user_role;
    RETURN;
  END IF;

  IF NOT app_verify_password(p_password, u.password_hash) THEN
    RETURN QUERY SELECT FALSE, 'Incorrect password.'::TEXT,
      NULL::TEXT, NULL::BIGINT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR,
      NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::user_role;
    RETURN;
  END IF;

  IF u.status <> 'active' THEN
    RETURN QUERY SELECT FALSE, 'This account is inactive.'::TEXT,
      NULL::TEXT, NULL::BIGINT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR,
      NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::user_role;
    RETURN;
  END IF;

  IF COALESCE(u.verification_status::text, 'pending') <> 'verified' THEN
    RETURN QUERY SELECT FALSE,
      (CASE WHEN u.verification_status::text='rejected' THEN 'Registration rejected: '||COALESCE(u.rejection_reason,'Contact your administrator.') ELSE 'Account is not verified yet. Wait for Admin approval.' END)::TEXT,
      NULL::TEXT, NULL::BIGINT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR,
      NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::user_role;
    RETURN;
  END IF;

  UPDATE user_sessions
  SET is_active = FALSE, ended_at = NOW()
  WHERE user_sessions.user_id = u.id AND is_active = TRUE;

  v_token := replace(gen_random_uuid()::text, '-', '') || substr(replace(gen_random_uuid()::text, '-', ''), 1, 16);

  INSERT INTO user_sessions (user_id, session_token, is_active)
  VALUES (u.id, v_token, TRUE);

  UPDATE users SET last_login_at = NOW() WHERE users.id = u.id;

  RETURN QUERY SELECT TRUE, 'OK'::TEXT, v_token, u.id, u.username, u.email,
    u.first_name, u.last_name, u.full_name, u.phone, u.role;
END;
$$;


CREATE OR REPLACE FUNCTION public.app_logout() RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE actor bigint:=public.app_current_user_id();
BEGIN
 IF actor IS NULL THEN RETURN false; END IF;
 UPDATE public.user_sessions SET is_active=false,ended_at=now() WHERE user_id=actor AND session_token=public.app_session_token() AND is_active;
 RETURN true;
END $$;
DROP FUNCTION IF EXISTS public.app_change_password(text,text);
CREATE OR REPLACE FUNCTION public.app_change_password(p_current_password text,p_new_password text,p_confirm_password text) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,extensions AS $$
DECLARE actor bigint:=public.app_current_user_id(); u public.users%ROWTYPE;
BEGIN
 IF actor IS NULL THEN RETURN json_build_object('ok',false,'message','Please sign in again.'); END IF;
 SELECT * INTO u FROM public.users WHERE id=actor FOR UPDATE;
 IF NOT public.app_verify_password(p_current_password,u.password_hash) THEN RETURN json_build_object('ok',false,'message','Current password is incorrect.'); END IF;
 IF p_new_password IS NULL OR length(p_new_password)<8 OR octet_length(p_new_password)>72 THEN RETURN json_build_object('ok',false,'message','Use at least 8 characters (maximum 72 bytes).'); END IF;
 IF p_confirm_password IS DISTINCT FROM p_new_password THEN RETURN json_build_object('ok',false,'message','Passwords do not match.'); END IF;
 IF p_new_password=p_current_password THEN RETURN json_build_object('ok',false,'message','New password must be different from the current password.'); END IF;
 UPDATE public.users SET password_hash=extensions.crypt(p_new_password,extensions.gen_salt('bf',12)),updated_at=now() WHERE id=actor;
 UPDATE public.user_sessions SET is_active=false,ended_at=now() WHERE user_id=actor AND session_token IS DISTINCT FROM public.app_session_token() AND is_active;
 RETURN json_build_object('ok',true,'message','Password updated.');
END $$;
REVOKE ALL ON FUNCTION public.app_login(text,text),public.app_logout(),public.app_change_password(text,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.app_login(text,text),public.app_logout(),public.app_change_password(text,text,text) TO anon,authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
