-- 4.9 follow-up: the trip-correction form (both the owner's Trips page
-- and admin's trip-history) needs a vehicle/driver picker scoped to
-- this run's own fleet. my_fleet_vehicles() only ever returns the
-- CALLER's own fleet, and my_fleet_staff() is gated to the fleet owner
-- specifically (confirmed live) — neither works for an admin correcting
-- someone else's trip. One lookup, same permission gate as
-- correct_route_run, so both callers get the same options.

CREATE OR REPLACE FUNCTION public.route_run_correction_options(p_route_run_id uuid) RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE v_route vehicle_routes%ROWTYPE; v_fleet_id uuid; v_result jsonb;
BEGIN
  SELECT vr.* INTO v_route FROM route_runs rr JOIN vehicle_routes vr ON vr.id = rr.route_id WHERE rr.id = p_route_run_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Trip not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT (can_administer_vehicle(v_route.vehicle_id) OR COALESCE(current_admin_permission('manage_parties'), false)) THEN
    RAISE EXCEPTION 'Only a fleet manager, the owner or an admin can correct a trip.' USING ERRCODE = 'P0001';
  END IF;
  SELECT fleet_id INTO v_fleet_id FROM vehicles WHERE id = v_route.vehicle_id;

  SELECT jsonb_build_object(
    'vehicles', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('id', v.id, 'owner_name', v.owner_name, 'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type) ORDER BY v.owner_name), '[]'::jsonb)
      FROM vehicles v WHERE v.fleet_id = v_fleet_id AND v.is_active
    ),
    'drivers', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('portal_user_id', fs.portal_user_id, 'full_name', pu.full_name, 'role', fs.role) ORDER BY pu.full_name), '[]'::jsonb)
      FROM fleet_staff fs JOIN portal_users pu ON pu.id = fs.portal_user_id WHERE fs.fleet_id = v_fleet_id
    )
  ) INTO v_result;
  RETURN v_result;
END;
$function$;
