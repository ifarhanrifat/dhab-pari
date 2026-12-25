-- Dec 24 review, Plan 3, item 3.3: "JazzCash in owner payment
-- details + approvals; move details editor to a fleet settings page."
--
-- Migration 950 added bank + Easypaisa fields for "pay the driver
-- directly" but never JazzCash, despite JazzCash being the other
-- half of Pakistan's two-wallet duopoly -- a fleet that only banks
-- with JazzCash had no way to tell a rider where to actually send
-- money. Mirrors the easypaisa_number/easypaisa_account_title columns
-- exactly, on both fleets (shared company account) and vehicles
-- (standalone owner-driver fallback, same as 950's own split).

ALTER TABLE fleets ADD COLUMN IF NOT EXISTS jazzcash_number varchar;
ALTER TABLE fleets ADD COLUMN IF NOT EXISTS jazzcash_account_title varchar;
ALTER TABLE vehicles ADD COLUMN IF NOT EXISTS jazzcash_number varchar;
ALTER TABLE vehicles ADD COLUMN IF NOT EXISTS jazzcash_account_title varchar;

-- Adding two new params changes the signature, so the old 7-arg
-- overload has to be dropped first or it sits alongside this one as a
-- dead duplicate (DROP old function signature in same migration rule).
DROP FUNCTION IF EXISTS set_fleet_payment_info(uuid, varchar, varchar, varchar, varchar, varchar, text);
CREATE FUNCTION set_fleet_payment_info(
  p_fleet_id uuid, p_bank_account_title varchar DEFAULT NULL, p_bank_name varchar DEFAULT NULL, p_bank_account_number varchar DEFAULT NULL,
  p_easypaisa_number varchar DEFAULT NULL, p_easypaisa_account_title varchar DEFAULT NULL, p_logo_url text DEFAULT NULL,
  p_jazzcash_number varchar DEFAULT NULL, p_jazzcash_account_title varchar DEFAULT NULL
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM fleets WHERE id = p_fleet_id AND owning_portal_user_id = current_portal_user_id()) THEN
    RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001';
  END IF;
  UPDATE fleets SET
    bank_account_title = nullif(trim(coalesce(p_bank_account_title, '')), ''),
    bank_name = nullif(trim(coalesce(p_bank_name, '')), ''),
    bank_account_number = nullif(trim(coalesce(p_bank_account_number, '')), ''),
    easypaisa_number = nullif(trim(coalesce(p_easypaisa_number, '')), ''),
    easypaisa_account_title = nullif(trim(coalesce(p_easypaisa_account_title, '')), ''),
    logo_url = nullif(trim(coalesce(p_logo_url, '')), ''),
    jazzcash_number = nullif(trim(coalesce(p_jazzcash_number, '')), ''),
    jazzcash_account_title = nullif(trim(coalesce(p_jazzcash_account_title, '')), '')
  WHERE id = p_fleet_id;
  PERFORM log_fleet_action(p_fleet_id, 'payment_info_updated', NULL);
END;
$$;
REVOKE ALL ON FUNCTION set_fleet_payment_info(uuid, varchar, varchar, varchar, varchar, varchar, text, varchar, varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION set_fleet_payment_info(uuid, varchar, varchar, varchar, varchar, varchar, text, varchar, varchar) TO authenticated;

DROP FUNCTION IF EXISTS set_vehicle_payment_info(uuid, varchar, varchar, varchar, varchar, varchar, text);
CREATE FUNCTION set_vehicle_payment_info(
  p_vehicle_id uuid, p_bank_account_title varchar DEFAULT NULL, p_bank_name varchar DEFAULT NULL, p_bank_account_number varchar DEFAULT NULL,
  p_easypaisa_number varchar DEFAULT NULL, p_easypaisa_account_title varchar DEFAULT NULL, p_logo_url text DEFAULT NULL,
  p_jazzcash_number varchar DEFAULT NULL, p_jazzcash_account_title varchar DEFAULT NULL
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_fleet_id uuid; v_portal_user_id uuid := current_portal_user_id();
BEGIN
  SELECT fleet_id INTO v_fleet_id FROM vehicles WHERE id = p_vehicle_id AND portal_user_id = v_portal_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'You do not own this vehicle.' USING ERRCODE = 'P0001'; END IF;
  IF v_fleet_id IS NOT NULL THEN RAISE EXCEPTION 'This vehicle belongs to a fleet — set payment details from the fleet''s Settings page instead.' USING ERRCODE = 'P0001'; END IF;
  UPDATE vehicles SET
    bank_account_title = nullif(trim(coalesce(p_bank_account_title, '')), ''),
    bank_name = nullif(trim(coalesce(p_bank_name, '')), ''),
    bank_account_number = nullif(trim(coalesce(p_bank_account_number, '')), ''),
    easypaisa_number = nullif(trim(coalesce(p_easypaisa_number, '')), ''),
    easypaisa_account_title = nullif(trim(coalesce(p_easypaisa_account_title, '')), ''),
    logo_url = nullif(trim(coalesce(p_logo_url, '')), ''),
    jazzcash_number = nullif(trim(coalesce(p_jazzcash_number, '')), ''),
    jazzcash_account_title = nullif(trim(coalesce(p_jazzcash_account_title, '')), '')
  WHERE id = p_vehicle_id;
END;
$$;
REVOKE ALL ON FUNCTION set_vehicle_payment_info(uuid, varchar, varchar, varchar, varchar, varchar, text, varchar, varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION set_vehicle_payment_info(uuid, varchar, varchar, varchar, varchar, varchar, text, varchar, varchar) TO authenticated;

-- Same signature as before (p_fleet_id uuid) -- CREATE OR REPLACE in place, no DROP needed.
CREATE OR REPLACE FUNCTION public.fleet_payment_info(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_role varchar; v_result jsonb;
BEGIN
  SELECT fs.role INTO v_role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
  IF NOT (
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
    OR v_role = 'accountant'
    OR current_admin_permission('manage_parties')
  ) THEN
    RAISE EXCEPTION 'You do not have payment-details access on this fleet.' USING ERRCODE = 'P0001';
  END IF;
  SELECT jsonb_build_object(
    'name', f.name, 'logo_url', f.logo_url, 'bank_account_title', f.bank_account_title, 'bank_name', f.bank_name,
    'bank_account_number', f.bank_account_number, 'easypaisa_number', f.easypaisa_number, 'easypaisa_account_title', f.easypaisa_account_title,
    'jazzcash_number', f.jazzcash_number, 'jazzcash_account_title', f.jazzcash_account_title
  ) INTO v_result FROM fleets f WHERE f.id = p_fleet_id;
  RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.vehicle_payment_info(p_vehicle_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT jsonb_build_object(
    'service_name', COALESCE(f.name, v.owner_name),
    'logo_url', COALESCE(f.logo_url, v.logo_url),
    'bank_account_title', COALESCE(f.bank_account_title, v.bank_account_title),
    'bank_name', COALESCE(f.bank_name, v.bank_name),
    'bank_account_number', COALESCE(f.bank_account_number, v.bank_account_number),
    'easypaisa_number', COALESCE(f.easypaisa_number, v.easypaisa_number),
    'easypaisa_account_title', COALESCE(f.easypaisa_account_title, v.easypaisa_account_title),
    'jazzcash_number', COALESCE(f.jazzcash_number, v.jazzcash_number),
    'jazzcash_account_title', COALESCE(f.jazzcash_account_title, v.jazzcash_account_title),
    'has_payment_info', COALESCE(f.bank_account_number, v.bank_account_number, f.easypaisa_number, v.easypaisa_number, f.jazzcash_number, v.jazzcash_number) IS NOT NULL
  )
  FROM vehicles v LEFT JOIN fleets f ON f.id = v.fleet_id
  WHERE v.id = p_vehicle_id
    AND (can_manage_vehicle(v.id) OR is_admin_of_tenant(v.tenant_id) OR has_active_vehicle_booking(v.id));
$function$;
