-- Fix list, 2026-12-22, section 9: admin's Buses list should show
-- "paper/permit/fitness validity+expiry warnings." fleet_vehicle_documents
-- already computes exactly this (expired/expiring_soon/valid per
-- document), but only a fleet's own owner/staff can call it — same
-- current_admin_permission('manage_parties') escape hatch
-- fleet_counter_cash_positions already uses for the same reason (an
-- admin isn't fleet staff, but does need to see this).
CREATE OR REPLACE FUNCTION public.fleet_vehicle_documents(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT (EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id())
      OR current_admin_permission('manage_parties')) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'vehicle_id', vd.vehicle_id, 'document_type', vd.document_type, 'expiry_date', vd.expiry_date,
      'status', CASE
        WHEN vd.expiry_date < (now() AT TIME ZONE 'Asia/Karachi')::date THEN 'expired'
        WHEN vd.expiry_date <= (now() AT TIME ZONE 'Asia/Karachi')::date + 30 THEN 'expiring_soon'
        ELSE 'valid' END
    ))
    FROM vehicle_documents vd JOIN vehicles v ON v.id = vd.vehicle_id
    WHERE v.fleet_id = p_fleet_id
  ), '[]'::jsonb);
END;
$function$;

-- A vehicle with no fleet_id at all (independent owner-operator) has no
-- fleet to call fleet_vehicle_documents with — admin needs a
-- tenant-wide equivalent to see expiry warnings across every vehicle,
-- fleet or independent, in one place. Same status computation, scoped
-- by tenant instead of by fleet.
CREATE OR REPLACE FUNCTION public.admin_vehicle_documents()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_tenant_id uuid;
BEGIN
  IF NOT current_admin_permission('manage_parties') THEN
    RAISE EXCEPTION 'You do not have permission to view this.' USING ERRCODE = 'P0001';
  END IF;
  SELECT tenant_id INTO v_tenant_id FROM admin_users WHERE id = current_admin_user_id();

  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'vehicle_id', vd.vehicle_id, 'document_type', vd.document_type, 'expiry_date', vd.expiry_date,
      'status', CASE
        WHEN vd.expiry_date < (now() AT TIME ZONE 'Asia/Karachi')::date THEN 'expired'
        WHEN vd.expiry_date <= (now() AT TIME ZONE 'Asia/Karachi')::date + 30 THEN 'expiring_soon'
        ELSE 'valid' END
    ))
    FROM vehicle_documents vd JOIN vehicles v ON v.id = vd.vehicle_id
    WHERE v.tenant_id = v_tenant_id
  ), '[]'::jsonb);
END;
$function$;

REVOKE ALL ON FUNCTION public.admin_vehicle_documents() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_vehicle_documents() TO authenticated;
