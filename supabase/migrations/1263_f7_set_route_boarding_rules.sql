-- F7, Dec 27 fix order: lets an owner/fleet_manager set the three new
-- per-route boarding-rule fields (1262) from the fleet-wide route
-- library list -- mirrors set_route_service_class's own auth check
-- (can_administer_vehicle) exactly, the existing pattern for this
-- class of small route-level setter.
create or replace function public.set_route_boarding_rules(
  p_route_id uuid, p_luggage_allowance text default null, p_reporting_minutes integer default null, p_cnic_required boolean default false
)
returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_route vehicle_routes%ROWTYPE;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_administer_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  IF p_reporting_minutes IS NOT NULL AND p_reporting_minutes < 0 THEN RAISE EXCEPTION 'Reporting time can''t be negative.' USING ERRCODE = 'P0001'; END IF;
  UPDATE vehicle_routes SET luggage_allowance = nullif(trim(p_luggage_allowance), ''), reporting_minutes = p_reporting_minutes, cnic_required = p_cnic_required
  WHERE id = p_route_id;
END;
$function$;
