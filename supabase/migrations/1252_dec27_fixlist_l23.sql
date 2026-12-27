-- L23, Dec 27 fix order: the driver's cash-handover form let
-- p_received_by_counter_id go through as NULL -- a driver could record
-- "handed over ₨5000" with no receiving counter at all, leaving real
-- cash unreconcilable against any terminal's own books. A handover
-- only means something once someone on the other end can be checked
-- against it, so the receiving counter is now required.
create or replace function public.submit_route_driver_handover(p_route_id uuid, p_travel_date date, p_direction character varying, p_amount_pkr numeric, p_received_by_counter_id uuid default null::uuid, p_note text default null::text)
 returns uuid language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE; v_id uuid;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_manage_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;
  IF p_received_by_counter_id IS NULL THEN
    RAISE EXCEPTION 'Pick who received this cash before submitting.' USING ERRCODE = 'P0001';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM fleet_counters WHERE id = p_received_by_counter_id AND fleet_id = v_vehicle.fleet_id) THEN
    RAISE EXCEPTION 'That counter is not part of this vehicle''s fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF p_direction NOT IN ('outbound', 'return') THEN RAISE EXCEPTION 'Invalid direction.' USING ERRCODE = 'P0001'; END IF;
  IF p_amount_pkr IS NULL OR p_amount_pkr <= 0 THEN RAISE EXCEPTION 'Enter a real amount.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO route_driver_cash_handovers (route_id, travel_date, direction, amount_pkr, received_by_counter_id, note, recorded_by, status)
  VALUES (p_route_id, p_travel_date, p_direction, p_amount_pkr, p_received_by_counter_id, nullif(trim(coalesce(p_note, '')), ''), current_portal_user_id(), 'pending')
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;
