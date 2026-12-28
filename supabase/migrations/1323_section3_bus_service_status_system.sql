-- Retest fix order, Section 3 (Rizwan's Dec 28 ask): a real bus
-- status system -- in service / in workshop (from-to) / retired --
-- one rule used everywhere, a "move sold seats or refund" flow when
-- taking a bus out of service with existing bookings, a "swap bus
-- for this trip" action, and the admin block button routed through
-- the exact same path.
--
-- Checked first, per standing practice (search before building):
-- vehicle_maintenance_orders (892) already exists -- workshop name,
-- due_date, an issue description, a status lifecycle (scheduled/
-- in_progress/hold/completed) -- and fleet/vehicles/page.tsx already
-- shows a "Maintenance" availability pill driven by it. Building a
-- second, parallel in_workshop/from/until concept on vehicles would
-- have duplicated this table outright. The real gap this item is
-- actually about: that existing work-order system is purely
-- cosmetic -- an open order never actually touches is_active, so the
-- bus stays fully bookable online/at the counter the whole time it's
-- supposedly in the shop. vehicles.is_active is already "the one rule
-- used everywhere" (every booking RPC, public search, admin counts
-- already gate on it) -- the fix rides on top of it instead of
-- introducing a second rule:
--   * retired_at/retired_reason/retired_by (new, on vehicles): the
--     one genuinely new, permanent concept -- distinguishes "gone for
--     good" from "temporarily in the shop," which the existing table
--     has no way to express at all.
--   * "in workshop" stays fully derived from vehicle_maintenance_
--     orders -- no new vehicles columns for it. A 'scheduled' order
--     (a planned future visit) does NOT block today's bookings, only
--     'in_progress'/'hold' (the bus is actually in the shop right
--     now) does -- vehicle_is_in_workshop() below encodes that. The
--     "from" side of "in workshop from-to" is the new started_at
--     column on the existing table (set the moment a status actually
--     becomes in_progress), "to" is its own pre-existing due_date.
-- is_active is recomputed from both signals (retired_at, open
-- workshop order) at every one of the handful of places either can
-- change -- that recompute, not a stored flag, is the one rule.
ALTER TABLE vehicles ADD COLUMN IF NOT EXISTS retired_at timestamptz;
ALTER TABLE vehicles ADD COLUMN IF NOT EXISTS retired_reason text;
ALTER TABLE vehicles ADD COLUMN IF NOT EXISTS retired_by uuid REFERENCES portal_users(id);
ALTER TABLE vehicle_maintenance_orders ADD COLUMN IF NOT EXISTS started_at timestamptz;

CREATE OR REPLACE FUNCTION public.vehicle_is_in_workshop(p_vehicle_id uuid)
 RETURNS boolean
 LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT EXISTS (SELECT 1 FROM vehicle_maintenance_orders WHERE vehicle_id = p_vehicle_id AND status IN ('in_progress', 'hold'));
$function$;

-- Single read function the frontend can use instead of re-deriving
-- the same three-way label itself.
CREATE OR REPLACE FUNCTION public.vehicle_service_status(p_vehicle_id uuid)
 RETURNS varchar
 LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT CASE
    WHEN v.retired_at IS NOT NULL THEN 'retired'
    WHEN vehicle_is_in_workshop(p_vehicle_id) THEN 'in_workshop'
    ELSE 'in_service'
  END
  FROM vehicles v WHERE v.id = p_vehicle_id;
$function$;

-- Shared "move sold seats or refund" engine -- scoped to this
-- vehicle's own active bus routes (ride_bookings/manual_ride_
-- bookings), the concrete thing Section 3's own wording names.
-- Raises asking for a p_handling choice the first time it's called
-- with none and real future bookings exist; otherwise executes the
-- chosen one and returns how many bookings were affected.
CREATE OR REPLACE FUNCTION public.handle_vehicle_future_bookings(p_vehicle_id uuid, p_handling varchar, p_new_vehicle_id uuid, p_reason text)
 RETURNS int
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_route_ids uuid[]; v_future_count int := 0; v_booking record;
BEGIN
  SELECT array_agg(id) INTO v_route_ids FROM vehicle_routes WHERE vehicle_id = p_vehicle_id AND is_active;
  IF v_route_ids IS NULL THEN RETURN 0; END IF;

  SELECT count(*) INTO v_future_count FROM (
    SELECT id FROM ride_bookings WHERE route_id = ANY(v_route_ids) AND travel_date >= (now() AT TIME ZONE 'Asia/Karachi')::date
      AND status IN ('announced', 'confirmed', 'reserved_unpaid')
    UNION ALL
    SELECT id FROM manual_ride_bookings WHERE route_id = ANY(v_route_ids) AND travel_date >= (now() AT TIME ZONE 'Asia/Karachi')::date
      AND status = 'confirmed'
  ) x;
  IF v_future_count = 0 THEN RETURN 0; END IF;

  -- Only once there's actually something to cancel/move does this
  -- demand the stricter owner/fleet_manager/admin authorization --
  -- set_maintenance_order_status's own is_vehicle_operator check
  -- (drivers included) already covers the no-conflict case, and a
  -- driver's routine, conflict-free status update must keep working
  -- unchanged. This function is SECURITY DEFINER and PostgREST exposes
  -- every public function as its own callable RPC regardless of
  -- caller intent, so the check still has to live here, not only in
  -- retire_vehicle/set_maintenance_order_status -- otherwise any
  -- signed-in rider could call it directly to cancel or move any
  -- vehicle's real bookings.
  IF NOT (can_administer_vehicle(p_vehicle_id) OR is_admin_of_vehicle_village(p_vehicle_id, 'manage_parties')) THEN
    RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001';
  END IF;

  IF p_handling IS NULL THEN
    RAISE EXCEPTION 'This bus has % upcoming booked seat(s) — pass p_handling: "refund" to cancel and refund them, or "move" with p_new_vehicle_id to carry them over to a replacement bus.', v_future_count USING ERRCODE = 'P0001';
  ELSIF p_handling = 'refund' THEN
    FOR v_booking IN SELECT id FROM ride_bookings WHERE route_id = ANY(v_route_ids) AND travel_date >= (now() AT TIME ZONE 'Asia/Karachi')::date AND status IN ('announced', 'confirmed', 'reserved_unpaid') LOOP
      PERFORM cancel_ride_booking(v_booking.id, COALESCE(p_reason, 'Bus taken out of service'));
    END LOOP;
    FOR v_booking IN SELECT id FROM manual_ride_bookings WHERE route_id = ANY(v_route_ids) AND travel_date >= (now() AT TIME ZONE 'Asia/Karachi')::date AND status = 'confirmed' LOOP
      PERFORM cancel_manual_booking(v_booking.id, COALESCE(p_reason, 'Bus taken out of service'));
    END LOOP;
  ELSIF p_handling = 'move' THEN
    IF p_new_vehicle_id IS NULL THEN RAISE EXCEPTION 'Pick a replacement bus to move these bookings to.' USING ERRCODE = 'P0001'; END IF;
    PERFORM swap_route_vehicle(rid, p_new_vehicle_id) FROM unnest(v_route_ids) rid;
  ELSE
    RAISE EXCEPTION 'p_handling must be "refund" or "move".' USING ERRCODE = 'P0001';
  END IF;
  RETURN v_future_count;
END;
$function$;

-- swap_route_vehicle: the "swap bus for this trip" primitive --
-- reassigns a route to a different, currently-in-service vehicle in
-- the same fleet. Existing bookings reference the route, not the
-- vehicle directly, so repointing vehicle_routes.vehicle_id carries
-- them over with no separate booking-row rewrite -- this is also
-- what the "move" handling option above calls.
CREATE OR REPLACE FUNCTION public.swap_route_vehicle(p_route_id uuid, p_new_vehicle_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_route vehicle_routes%ROWTYPE;
  v_old_vehicle vehicles%ROWTYPE;
  v_new_vehicle vehicles%ROWTYPE;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_old_vehicle FROM vehicles WHERE id = v_route.vehicle_id;
  SELECT * INTO v_new_vehicle FROM vehicles WHERE id = p_new_vehicle_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Replacement vehicle not found.' USING ERRCODE = 'P0001'; END IF;

  IF NOT (can_administer_vehicle(v_route.vehicle_id) OR is_admin_of_vehicle_village(v_route.vehicle_id, 'manage_parties')) THEN
    RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001';
  END IF;
  IF v_old_vehicle.fleet_id IS DISTINCT FROM v_new_vehicle.fleet_id OR v_old_vehicle.fleet_id IS NULL THEN
    RAISE EXCEPTION 'The replacement bus must be in the same fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF NOT v_new_vehicle.is_active OR v_new_vehicle.retired_at IS NOT NULL OR vehicle_is_in_workshop(p_new_vehicle_id) THEN
    RAISE EXCEPTION 'The replacement bus must be in service.' USING ERRCODE = 'P0001';
  END IF;
  IF v_new_vehicle.total_seats < v_old_vehicle.total_seats THEN
    RAISE EXCEPTION 'The replacement bus has fewer seats (%) than this route needs (%) -- pick a bus with at least as many.', v_new_vehicle.total_seats, v_old_vehicle.total_seats USING ERRCODE = 'P0001';
  END IF;

  UPDATE vehicle_routes SET vehicle_id = p_new_vehicle_id WHERE id = p_route_id;

  IF v_old_vehicle.fleet_id IS NOT NULL THEN
    PERFORM log_fleet_action(v_old_vehicle.fleet_id, 'route_vehicle_swapped', jsonb_build_object(
      'route_id', p_route_id, 'origin', v_route.origin, 'destination', v_route.destination,
      'old_vehicle_number', v_old_vehicle.vehicle_number, 'new_vehicle_number', v_new_vehicle.vehicle_number
    ));
  END IF;
END;
$function$;

-- retire_vehicle / unretire_vehicle: the new permanent half of the
-- status system. Retiring always forces is_active = false regardless
-- of any workshop order; unretiring restores it only if no open
-- workshop order is still blocking it (recomputed, not assumed).
CREATE OR REPLACE FUNCTION public.retire_vehicle(p_vehicle_id uuid, p_reason text DEFAULT NULL, p_handling varchar DEFAULT NULL, p_new_vehicle_id uuid DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_portal_user_id uuid := current_portal_user_id(); v_vehicle vehicles%ROWTYPE; v_affected int;
BEGIN
  SELECT * INTO v_vehicle FROM vehicles WHERE id = p_vehicle_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT (can_administer_vehicle(p_vehicle_id) OR is_admin_of_vehicle_village(p_vehicle_id, 'manage_parties')) THEN
    RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001';
  END IF;

  v_affected := handle_vehicle_future_bookings(p_vehicle_id, p_handling, p_new_vehicle_id, p_reason);

  UPDATE vehicles SET retired_at = now(), retired_reason = NULLIF(trim(COALESCE(p_reason, '')), ''),
    retired_by = v_portal_user_id, is_active = false
  WHERE id = p_vehicle_id;

  IF v_vehicle.fleet_id IS NOT NULL THEN
    PERFORM log_fleet_action(v_vehicle.fleet_id, 'vehicle_retired', jsonb_build_object(
      'vehicle_id', p_vehicle_id, 'vehicle_number', v_vehicle.vehicle_number, 'reason', p_reason, 'handling', p_handling, 'affected_bookings', v_affected
    ));
  END IF;
  RETURN jsonb_build_object('status', 'retired', 'affected_bookings', v_affected);
END;
$function$;

CREATE OR REPLACE FUNCTION public.unretire_vehicle(p_vehicle_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_vehicle vehicles%ROWTYPE; v_new_active boolean;
BEGIN
  SELECT * INTO v_vehicle FROM vehicles WHERE id = p_vehicle_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT (can_administer_vehicle(p_vehicle_id) OR is_admin_of_vehicle_village(p_vehicle_id, 'manage_parties')) THEN
    RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001';
  END IF;

  v_new_active := NOT vehicle_is_in_workshop(p_vehicle_id);
  UPDATE vehicles SET retired_at = NULL, retired_reason = NULL, retired_by = NULL, is_active = v_new_active WHERE id = p_vehicle_id;

  IF v_vehicle.fleet_id IS NOT NULL THEN
    PERFORM log_fleet_action(v_vehicle.fleet_id, 'vehicle_unretired', jsonb_build_object('vehicle_id', p_vehicle_id, 'vehicle_number', v_vehicle.vehicle_number, 'is_active', v_new_active));
  END IF;
  RETURN jsonb_build_object('status', vehicle_service_status(p_vehicle_id), 'is_active', v_new_active);
END;
$function$;

-- set_maintenance_order_status, extended: true-latest body (1215)
-- reproduced verbatim, with the one real gap closed -- entering
-- in_progress/hold now actually takes the bus out of service (after
-- the same move/refund decision retiring requires), and leaving it
-- (completed, or any other status) restores is_active only if nothing
-- else -- another open order, or a retirement -- is still blocking it.
CREATE OR REPLACE FUNCTION public.set_maintenance_order_status(p_id uuid, p_status character varying, p_handling varchar DEFAULT NULL, p_new_vehicle_id uuid DEFAULT NULL)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_vehicle_id uuid; v_was_in_workshop boolean; v_retired_at timestamptz;
BEGIN
  SELECT vehicle_id INTO v_vehicle_id FROM vehicle_maintenance_orders WHERE id = p_id;
  IF v_vehicle_id IS NULL THEN RAISE EXCEPTION 'Work order not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT is_vehicle_operator(v_vehicle_id) THEN RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001'; END IF;
  IF p_status NOT IN ('scheduled', 'in_progress', 'hold', 'completed') THEN RAISE EXCEPTION 'Unknown status.' USING ERRCODE = 'P0001'; END IF;

  v_was_in_workshop := vehicle_is_in_workshop(v_vehicle_id);
  IF p_status IN ('in_progress', 'hold') AND NOT v_was_in_workshop THEN
    PERFORM handle_vehicle_future_bookings(v_vehicle_id, p_handling, p_new_vehicle_id, 'Bus went into the workshop');
  END IF;

  UPDATE vehicle_maintenance_orders SET status = p_status, completed_at = CASE WHEN p_status = 'completed' THEN now() ELSE NULL END,
    started_at = CASE WHEN p_status IN ('in_progress', 'hold') AND started_at IS NULL THEN now() ELSE started_at END
  WHERE id = p_id;

  SELECT retired_at INTO v_retired_at FROM vehicles WHERE id = v_vehicle_id;
  UPDATE vehicles SET is_active = (v_retired_at IS NULL AND NOT vehicle_is_in_workshop(v_vehicle_id)) WHERE id = v_vehicle_id;
END;
$function$;

-- admin_toggle_vehicle_active, re-pointed at the same path: block now
-- calls retire_vehicle (same future-bookings handling an owner gets),
-- unblock calls unretire_vehicle -- one mechanism, not a second,
-- separate is_active toggle with no awareness of a workshop order or
-- a reason at all. Gained two optional trailing params (same bare
-- p_vehicle_id-led name) -- DROP the old one-arg overload first so
-- both don't stay live as separate, ambiguous functions (CREATE OR
-- REPLACE alone would add a second overload here, not replace the
-- first, since the parameter count differs). This schema's
-- convention is no explicit REVOKE on this function, so there is
-- nothing to re-apply beyond the default PUBLIC EXECUTE a brand-new
-- signature already gets.
DROP FUNCTION IF EXISTS public.admin_toggle_vehicle_active(uuid);
CREATE OR REPLACE FUNCTION public.admin_toggle_vehicle_active(p_vehicle_id uuid, p_handling varchar DEFAULT NULL, p_new_vehicle_id uuid DEFAULT NULL)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_vehicle vehicles%ROWTYPE; v_new_state boolean;
BEGIN
  IF NOT is_admin_of_vehicle_village(p_vehicle_id, 'manage_parties') THEN RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = p_vehicle_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found.' USING ERRCODE = 'P0001'; END IF;
  v_new_state := NOT v_vehicle.is_active;

  IF v_new_state THEN
    PERFORM unretire_vehicle(p_vehicle_id);
  ELSE
    PERFORM retire_vehicle(p_vehicle_id, 'Blocked by admin', p_handling, p_new_vehicle_id);
  END IF;
  -- unretire_vehicle recomputes is_active rather than forcing it --
  -- an open workshop order can keep it false even after "unblocking."
  -- Return what the row actually ended up as, not the pre-call guess.
  SELECT is_active INTO v_new_state FROM vehicles WHERE id = p_vehicle_id;

  INSERT INTO audit_log (table_name, record_id, action, record_data, old_data, system, summary, actor_id, actor_name, tenant_id)
  VALUES ('vehicles', p_vehicle_id, CASE WHEN v_new_state THEN 'unblock' ELSE 'block' END,
    jsonb_build_object('is_active', v_new_state), jsonb_build_object('is_active', v_vehicle.is_active), 'donors_projects',
    (CASE WHEN v_new_state THEN 'Unblocked vehicle ' ELSE 'Blocked vehicle ' END) || COALESCE(v_vehicle.vehicle_number, v_vehicle.vehicle_type) || ' — ' || v_vehicle.owner_name,
    current_admin_user_id(), current_admin_name(), v_vehicle.tenant_id);
  IF v_vehicle.fleet_id IS NOT NULL THEN
    PERFORM log_fleet_action(v_vehicle.fleet_id, CASE WHEN v_new_state THEN 'vehicle_unblocked_by_admin' ELSE 'vehicle_blocked_by_admin' END,
      jsonb_build_object('vehicle_id', p_vehicle_id, 'admin_name', current_admin_name()));
  END IF;
  RETURN v_new_state;
END;
$function$;

-- is_admin_of_vehicle_village/can_administer_vehicle both run as the
-- signed-in admin/portal user, and retire_vehicle/unretire_vehicle
-- each separately re-check authorization on p_vehicle_id -- calling
-- them from inside admin_toggle_vehicle_active (itself already gated
-- on is_admin_of_vehicle_village above) re-runs that same check
-- redundantly rather than bypassing it; current_admin_user_id()/
-- current_portal_user_id() still resolve to the real caller through
-- the nested SECURITY DEFINER call, same as every other RPC-calling-
-- RPC pattern already used elsewhere in this schema (e.g. vehicle_
-- dashboard_summary -> vehicle_earnings_summary).

-- Read-only checks after applying:
-- SELECT id, vehicle_number, is_active, retired_at, retired_reason, vehicle_service_status(id) FROM vehicles WHERE id = '<a vehicle>';
-- SELECT id, vehicle_id, status, started_at, due_date FROM vehicle_maintenance_orders WHERE vehicle_id = '<a vehicle>';
