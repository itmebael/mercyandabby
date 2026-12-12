-- Normalize N/A (any letter case) in signup and admin account creation.
-- Run in Supabase SQL Editor after signup_admin_approval.sql.
BEGIN;
CREATE OR REPLACE FUNCTION public.app_complete_verified_signup(p_details jsonb, p_password text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,extensions AS $$
DECLARE
  v_email text := public.app_verified_auth_email();
  v_id bigint;
  v_birthday date;
  v_field text;
  v_address jsonb := p_details->'address';
BEGIN
  -- Normalize N/A before validating or storing signup details.
  FOREACH v_field IN ARRAY ARRAY['first_name', 'middle_name', 'last_name', 'extension_name'] LOOP
    IF lower(trim(p_details->>v_field)) = 'n/a' THEN
      p_details := jsonb_set(p_details, ARRAY[v_field], 'null'::jsonb);
    END IF;
  END LOOP;
  IF lower(trim(v_address->>'street')) = 'n/a' THEN
    v_address := jsonb_set(v_address, '{street}', 'null'::jsonb);
  END IF;
  IF COALESCE(p_details->>'phone', '') !~ '^[0-9]{11}$' THEN
    RAISE EXCEPTION 'Mobile number must contain exactly 11 digits.';
  END IF;
  PERFORM public.app_validate_new_password(p_password);

  IF NULLIF(trim(p_details->>'first_name'), '') IS NULL
     OR NULLIF(trim(p_details->>'last_name'), '') IS NULL THEN
    RAISE EXCEPTION 'First name and last name are required.';
  END IF;
  IF length(concat_ws(' ', trim(p_details->>'first_name'), NULLIF(trim(p_details->>'middle_name'), ''),
       trim(p_details->>'last_name'), NULLIF(trim(p_details->>'extension_name'), ''))) > 160 THEN
    RAISE EXCEPTION 'Combined name must be at most 160 characters.';
  END IF;
  IF COALESCE(p_details->>'birthday', '') !~ '^\d{4}-\d{2}-\d{2}$' THEN
    RAISE EXCEPTION 'A valid date of birth is required.';
  END IF;
  v_birthday := (p_details->>'birthday')::date;
  IF v_birthday > CURRENT_DATE THEN
    RAISE EXCEPTION 'Date of birth cannot be in the future.';
  END IF;
  IF COALESCE(p_details->>'sex', '') NOT IN ('Female', 'Male') THEN
    RAISE EXCEPTION 'Select a valid sex.';
  END IF;
  IF COALESCE(p_details->>'civil_status', '') NOT IN ('Single', 'Married', 'Widowed', 'Separated', 'Divorced') THEN
    RAISE EXCEPTION 'Select a valid civil status.';
  END IF;
  IF COALESCE(v_address->'region'->>'code', '') !~ '^\d{10}$'
     OR NULLIF(trim(v_address->'region'->>'name'), '') IS NULL
     OR COALESCE(v_address->'city'->>'code', '') !~ '^\d{10}$'
     OR NULLIF(trim(v_address->'city'->>'name'), '') IS NULL
     OR COALESCE(v_address->'barangay'->>'code', '') !~ '^\d{10}$'
     OR NULLIF(trim(v_address->'barangay'->>'name'), '') IS NULL THEN
    RAISE EXCEPTION 'Select a valid region, city/municipality, and barangay.';
  END IF;
  IF (v_address->'province' IS NOT NULL AND v_address->'province' <> 'null'::jsonb)
     AND (COALESCE(v_address->'province'->>'code', '') !~ '^\d{10}$'
       OR NULLIF(trim(v_address->'province'->>'name'), '') IS NULL) THEN
    RAISE EXCEPTION 'Select a valid province.';
  END IF;
  IF length(COALESCE(v_address->>'street', '')) > 160 THEN
    RAISE EXCEPTION 'Street, sitio, or purok must be at most 160 characters.';
  END IF;
  IF EXISTS (SELECT 1 FROM public.users WHERE lower(email) = v_email) THEN
    RAISE EXCEPTION 'Account already exists. Please sign in or reset your password.';
  END IF;

  INSERT INTO public.users(
    username,email,password_hash,first_name,last_name,middle_name,extension_name,
    birthday,sex,civil_status,address_region_code,address_region,address_province_code,
    address_province,address_city_code,address_city,address_barangay_code,address_barangay,
    address_street,phone,role,status,verification_status,verified_at
  ) VALUES (
    'staff_' || replace(gen_random_uuid()::text, '-', ''), v_email,
    crypt(p_password, gen_salt('bf', 12)), trim(p_details->>'first_name'),
    trim(p_details->>'last_name'), NULLIF(trim(p_details->>'middle_name'), ''),
    NULLIF(trim(p_details->>'extension_name'), ''), v_birthday,
    p_details->>'sex', p_details->>'civil_status',
    v_address->'region'->>'code', v_address->'region'->>'name',
    v_address->'province'->>'code', v_address->'province'->>'name',
    v_address->'city'->>'code', v_address->'city'->>'name',
    v_address->'barangay'->>'code', v_address->'barangay'->>'name',
    NULLIF(trim(v_address->>'street'), ''), p_details->>'phone',
    'staff', 'active', 'pending', NULL
  ) RETURNING id INTO v_id;

  INSERT INTO public.user_security_settings(user_id,login_alerts,duplicate_alerts,require_reauth)
  VALUES(v_id,true,true,false) ON CONFLICT(user_id) DO NOTHING;
  RETURN v_id;
END $$;

REVOKE ALL ON FUNCTION public.app_complete_verified_signup(jsonb,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.app_complete_verified_signup(jsonb,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.app_admin_create_user(p_details jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,public,extensions
AS $$
DECLARE
  v_actor_id bigint := public.app_current_user_id();
  v_actor_role text := public.app_current_user_role()::text;
  v_id bigint;
  v_username text;
  v_email text := lower(trim(COALESCE(p_details->>'email','')));
  v_role text := COALESCE(p_details->>'role', 'staff');
  v_status text := COALESCE(p_details->>'status', 'active');
  v_address jsonb := p_details->'address';
  v_birthday date;
  v_field text;
BEGIN
  IF v_actor_id IS NULL OR v_actor_role NOT IN ('admin','super_admin') THEN
    RAISE EXCEPTION 'Admin access required.';
  END IF;
  FOREACH v_field IN ARRAY ARRAY['first_name', 'middle_name', 'last_name', 'extension_name', 'phone'] LOOP
    IF lower(trim(p_details->>v_field)) = 'n/a' THEN
      p_details := jsonb_set(p_details, ARRAY[v_field], 'null'::jsonb);
    END IF;
  END LOOP;
  IF lower(trim(v_address->>'street')) = 'n/a' THEN
    v_address := jsonb_set(v_address, '{street}', 'null'::jsonb);
  END IF;
  IF NULLIF(trim(p_details->>'first_name'), '') IS NULL
     OR NULLIF(trim(p_details->>'last_name'), '') IS NULL
     OR v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' THEN
    RAISE EXCEPTION 'Enter the required name and a valid email address.';
  END IF;
  IF v_role NOT IN ('admin','staff') OR v_status NOT IN ('active','inactive') THEN
    RAISE EXCEPTION 'Invalid role or account status.';
  END IF;
  IF COALESCE(p_details->>'password','') = '' OR length(p_details->>'password') < 8
     OR p_details->>'password' !~ '[A-Z]' OR p_details->>'password' !~ '[a-z]'
     OR p_details->>'password' !~ '[0-9]' OR p_details->>'password' !~ '[^A-Za-z0-9[:space:]]' THEN
    RAISE EXCEPTION 'Use at least 8 characters with uppercase, lowercase, a number, and a special character.';
  END IF;
  IF COALESCE(p_details->>'birthday','') !~ '^\d{4}-\d{2}-\d{2}$' THEN
    RAISE EXCEPTION 'A valid date of birth is required.';
  END IF;
  v_birthday := (p_details->>'birthday')::date;
  IF v_birthday > CURRENT_DATE THEN RAISE EXCEPTION 'Date of birth cannot be in the future.'; END IF;
  IF COALESCE(p_details->>'sex','') NOT IN ('Female','Male') THEN RAISE EXCEPTION 'Select a valid sex.'; END IF;
  IF COALESCE(p_details->>'civil_status','') NOT IN ('Single','Married','Widowed','Separated','Divorced') THEN RAISE EXCEPTION 'Select a valid civil status.'; END IF;
  IF COALESCE(v_address->'region'->>'code','') !~ '^\d{10}$'
     OR NULLIF(trim(v_address->'region'->>'name'),'') IS NULL
     OR COALESCE(v_address->'city'->>'code','') !~ '^\d{10}$'
     OR NULLIF(trim(v_address->'city'->>'name'),'') IS NULL
     OR COALESCE(v_address->'barangay'->>'code','') !~ '^\d{10}$'
     OR NULLIF(trim(v_address->'barangay'->>'name'),'') IS NULL THEN
    RAISE EXCEPTION 'Select a valid region, city/municipality, and barangay.';
  END IF;
  IF v_address->'region'->>'code' <> '1300000000'
     AND (COALESCE(v_address->'province'->>'code','') !~ '^\d{10}$'
       OR NULLIF(trim(v_address->'province'->>'name'),'') IS NULL) THEN
    RAISE EXCEPTION 'Select a valid province.';
  END IF;
  IF length(COALESCE(v_address->>'street','')) > 160 THEN RAISE EXCEPTION 'Street, sitio, or purok must be at most 160 characters.'; END IF;
  IF EXISTS (SELECT 1 FROM public.users WHERE lower(email)=v_email) THEN RAISE EXCEPTION 'An account with this email already exists.'; END IF;

  v_username := 'staff_' || replace(gen_random_uuid()::text,'-','');
  INSERT INTO public.users(
    username,email,password_hash,first_name,last_name,middle_name,extension_name,phone,role,status,
    birthday,sex,civil_status,address_region_code,address_region,address_province_code,address_province,
    address_city_code,address_city,address_barangay_code,address_barangay,address_street,
    verification_status,verified_at,verified_by_user_id
  ) VALUES (
    v_username,v_email,crypt(p_details->>'password',gen_salt('bf',12)),
    trim(p_details->>'first_name'),trim(p_details->>'last_name'),NULLIF(trim(p_details->>'middle_name'),''),
    NULLIF(trim(p_details->>'extension_name'),''),NULLIF(trim(p_details->>'phone'),''),v_role::public.user_role,v_status::public.user_status,
    v_birthday,p_details->>'sex',p_details->>'civil_status',
    v_address->'region'->>'code',v_address->'region'->>'name',
    v_address->'province'->>'code',v_address->'province'->>'name',
    v_address->'city'->>'code',v_address->'city'->>'name',
    v_address->'barangay'->>'code',v_address->'barangay'->>'name',
    NULLIF(trim(v_address->>'street'),''),'verified',now(),v_actor_id
  ) RETURNING id INTO v_id;

  INSERT INTO public.user_security_settings(user_id,login_alerts,duplicate_alerts,require_reauth)
  VALUES(v_id,true,true,false) ON CONFLICT(user_id) DO NOTHING;
  INSERT INTO public.system_logs(actor_user_id,actor_name,actor_role,action_code,message,status,icon)
  SELECT v_actor_id,full_name,role,'create_admin','Account created: '||v_email,'success','update'
  FROM public.users WHERE id=v_actor_id;
  RETURN (SELECT to_jsonb(u) - 'password_hash' FROM public.users u WHERE u.id=v_id);
END
$$;

REVOKE ALL ON FUNCTION public.app_admin_create_user(jsonb) FROM PUBLIC,anon,authenticated;
-- The app calls this RPC through Supabase's anon key and validates the
-- application session and admin role inside the SECURITY DEFINER function.
GRANT EXECUTE ON FUNCTION public.app_admin_create_user(jsonb) TO anon,authenticated;
-- Enforce approval for username/email and password login as well.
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
  LIMIT 1;

  IF NOT FOUND THEN
    RETURN QUERY SELECT FALSE, 'Account not found.'::TEXT,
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
      'Account is not verified yet. Wait for Admin approval.'::TEXT,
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

  UPDATE user_sessions
  SET is_active = FALSE, ended_at = NOW()
  WHERE user_sessions.user_id = u.id AND is_active = TRUE;

  v_token := replace(gen_random_uuid()::text, '-', '') || substr(replace(gen_random_uuid()::text, '-', ''), 1, 16);

  INSERT INTO user_sessions (user_id, session_token, is_active)
  VALUES (u.id, v_token, TRUE);

  UPDATE users SET last_login_at = NOW() WHERE users.id = u.id;

  INSERT INTO system_logs (actor_user_id, actor_name, actor_role, action_code, message, status, icon)
  VALUES (
    u.id, u.full_name, u.role, 'login',
    CASE WHEN u.role = 'staff' THEN 'Staff ' ELSE 'Super Admin ' END || u.full_name || ' logged in',
    'success', 'login'
  );

  RETURN QUERY SELECT TRUE, 'OK'::TEXT, v_token, u.id, u.username, u.email,
    u.first_name, u.last_name, u.full_name, u.phone, u.role;
END;
$$;

CREATE OR REPLACE FUNCTION public.app_login_verified_identity()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v_email text:=public.app_verified_auth_email(); u public.users%ROWTYPE; v_token text;
BEGIN
  SELECT * INTO u FROM public.users WHERE lower(email)=v_email FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Complete staff signup first using this email address.'; END IF;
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

CREATE OR REPLACE FUNCTION app_current_user_id()
RETURNS BIGINT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT s.user_id
  FROM user_sessions s
  JOIN users u ON u.id = s.user_id
  WHERE s.session_token = app_session_token()
    AND s.is_active = TRUE
    AND u.status = 'active'
    AND u.verification_status::text = 'verified'
  LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION app_current_user_role()
RETURNS user_role
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT u.role
  FROM user_sessions s
  JOIN users u ON u.id = s.user_id
  WHERE s.session_token = app_session_token()
    AND s.is_active = TRUE
    AND u.status = 'active'
    AND u.verification_status::text = 'verified'
  LIMIT 1;
$$;


CREATE OR REPLACE FUNCTION public.app_approval_status()
RETURNS text LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
  SELECT CASE WHEN u.status::text <> 'active' THEN 'rejected'
              ELSE COALESCE(u.verification_status::text, 'pending') END
  FROM public.user_sessions s JOIN public.users u ON u.id=s.user_id
  WHERE s.session_token=public.app_session_token() AND s.is_active=true LIMIT 1;
$$;
REVOKE ALL ON FUNCTION public.app_approval_status() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.app_approval_status() TO anon,authenticated;
NOTIFY pgrst, 'reload schema';
COMMIT;

