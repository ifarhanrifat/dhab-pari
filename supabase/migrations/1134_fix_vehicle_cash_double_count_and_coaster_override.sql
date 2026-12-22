-- Retest found (2026-12-22): fleet_vehicle_cash_positions summed a
-- vehicle's manual cash bookings with no counter_id filter, so a
-- counter-sold ticket for that vehicle's route was counted once as the
-- counter's own cash (fleet_counter_cash_positions, correctly filtered
-- to that counter_id) AND again as the driver's cash here -- the same
-- rupee in two "cash in hand" totals. fleet_collection_channels already
-- draws this same counter-vs-driver line correctly (mb.counter_id IS
-- NULL for the driver bucket); this just brings this function in line
-- with it.
CREATE OR REPLACE FUNCTION public.fleet_vehicle_cash_positions(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_result jsonb;
BEGIN
  IF NOT (EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id())) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'vehicle_id', v.id, 'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type, 'vehicle_number', v.vehicle_number,
    'total_collected_pkr', COALESCE(collected.amt, 0), 'total_remitted_pkr', COALESCE(remitted.amt, 0),
    'cash_in_hand_pkr', COALESCE(collected.amt, 0) - COALESCE(remitted.amt, 0)
  ) ORDER BY v.owner_name), '[]'::jsonb) INTO v_result
  FROM vehicles v
  LEFT JOIN LATERAL (
    SELECT
      COALESCE((SELECT SUM(rb.total_amount_pkr) FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id
        WHERE vr.vehicle_id = v.id AND rb.announced_method = 'cash' AND rb.status = 'confirmed'), 0)
      + COALESCE((SELECT SUM(mb.total_amount_pkr) FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id
        WHERE vr.vehicle_id = v.id AND mb.payment_method = 'cash' AND mb.status IN ('confirmed', 'no_show') AND mb.counter_id IS NULL), 0)
    AS amt
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r.amount_pkr) AS amt FROM vehicle_cash_remittances r WHERE r.vehicle_id = v.id) remitted ON true
  WHERE v.fleet_id = p_fleet_id AND v.is_active;
  RETURN v_result;
END;
$function$;

-- Retest found (2026-12-22): a QA Coaster (22 real seats) showed "42
-- seats left" on its Peshawar-Karachi route. Not a code bug --
-- seat_override is a real, working per-route capacity override
-- (route_effective_seats: COALESCE(seat_override, vehicle.total_seats))
-- and this route had 42 left over from an earlier QA pass. Clearing it
-- so the route falls back to the vehicle's real capacity.
UPDATE vehicle_routes SET seat_override = NULL
  WHERE id = '6ffbb14e-ff87-4087-b9ad-d97928c3a8a4' AND seat_override = 42;
