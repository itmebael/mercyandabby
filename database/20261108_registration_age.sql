-- Add signup demographics and address fields to an existing GCORD database.
-- Run this after database/20260920_system_update.sql in Supabase SQL Editor.
-- Safe to rerun. Existing users keep NULL for fields they never provided.
BEGIN;

ALTER TABLE public.users
  ADD COLUMN IF NOT EXISTS sex varchar(20),
  ADD COLUMN IF NOT EXISTS civil_status varchar(20),
  ADD COLUMN IF NOT EXISTS address_region_code varchar(10),
  ADD COLUMN IF NOT EXISTS address_region varchar(120),
  ADD COLUMN IF NOT EXISTS address_province_code varchar(10),
  ADD COLUMN IF NOT EXISTS address_province varchar(120),
  ADD COLUMN IF NOT EXISTS address_city_code varchar(10),
  ADD COLUMN IF NOT EXISTS address_city varchar(120),
  ADD COLUMN IF NOT EXISTS address_barangay_code varchar(10),
  ADD COLUMN IF NOT EXISTS address_barangay varchar(120),
  ADD COLUMN IF NOT EXISTS address_street varchar(160);

ALTER TABLE public.users DROP CONSTRAINT IF EXISTS users_sex_check;
ALTER TABLE public.users ADD CONSTRAINT users_sex_check
  CHECK (sex IS NULL OR sex IN ('Female', 'Male'));
ALTER TABLE public.users DROP CONSTRAINT IF EXISTS users_civil_status_check;
ALTER TABLE public.users ADD CONSTRAINT users_civil_status_check
  CHECK (civil_status IS NULL OR civil_status IN ('Single', 'Married', 'Widowed', 'Separated', 'Divorced'));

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
  IF p_details->>'password_confirmation' IS DISTINCT FROM p_password THEN RAISE EXCEPTION 'Passwords do not match.'; END IF;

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
  IF v_birthday > ((now() AT TIME ZONE 'Asia/Manila')::date - interval '18 years')::date THEN
    RAISE EXCEPTION 'You must be at least 18 years old to register.';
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
NOTIFY pgrst, 'reload schema';
COMMIT;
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
NOTIFY pgrst,'reload schema';
