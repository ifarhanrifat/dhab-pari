-- Applied live and verified 2026-12-23.
--
-- Job 5: rider live bus tracking during their own trip. "A rider with
-- a confirmed seat sees the bus on a map during their own trip only,
-- with the next stop and rough arrival. Nothing visible after the
-- trip ends or to anyone without a seat."
--
-- There's an existing, deliberately different feature this must not
-- be confused with or touch: the permanent Route Group (route_group_
-- detail/RouteGroupPanel.tsx) shares live location with every rider
-- who's EVER booked a route, forever, via is_route_member/route_
-- participants.is_active — a real, explicit prior ask for regular
-- commuters who want one ongoing place. That's intentionally NOT
-- scoped to "my own trip only," so it can't be reused here without
-- reversing that decision. This is a new, narrower, stricter-privacy
-- RPC instead: only the rider's own confirmed booking, only while a
-- run for that exact trip (route + direction + travel_date) is
-- currently active, nothing before it starts or after it ends.
--
-- Reuses route_live_locations exactly as fleet_vehicle_locations'
-- 'route' branch already does (driver or co-driver, updated within
-- the last 5 minutes = the same "fresh" convention used there and in
-- fleet_counter/vehicle_cash_positions), and returns route_path/
-- route_duration_min/stops in the same shape route_group_detail
-- already does, so the frontend's "next stop" math can reuse
-- RouteGroupPanel's already-working computeLiveEtas rather than
-- re-deriving the outbound/return path-direction subtlety it had to
-- get right the first time.

CREATE OR REPLACE FUNCTION public.rider_live_bus_location(p_booking_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_booking ride_bookings%ROWTYPE;
  v_route vehicle_routes%ROWTYPE;
  v_run route_runs%ROWTYPE;
  v_roster_driver_portal_user_id uuid;
  v_driver_lat double precision;
  v_driver_lng double precision;
  v_driver_updated_at timestamptz;
  v_stops jsonb;
BEGIN
  SELECT * INTO v_booking FROM ride_bookings WHERE id = p_booking_id AND portal_user_id = current_portal_user_id();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001';
  END IF;
  IF v_booking.seat_accepted_at IS NULL OR v_booking.status NOT IN ('announced', 'confirmed') THEN
    RETURN jsonb_build_object('active', false, 'reason', 'not_confirmed');
  END IF;
  -- Fixed in review: a dropped-off rider used to keep seeing the bus
  -- for as long as the run stayed open for everyone else still on it.
  -- Their own trip is over the moment they're dropped off, regardless
  -- of the run's state.
  IF v_booking.dropped_off_at IS NOT NULL THEN
    RETURN jsonb_build_object('active', false, 'reason', 'ended');
  END IF;

  SELECT * INTO v_route FROM vehicle_routes WHERE id = v_booking.route_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('active', false, 'reason', 'no_route');
  END IF;

  SELECT * INTO v_run FROM route_runs
  WHERE route_id = v_booking.route_id AND direction = COALESCE(v_booking.direction, 'outbound')
    AND ended_at IS NULL AND (started_at AT TIME ZONE 'Asia/Karachi')::date = v_booking.travel_date
  ORDER BY started_at DESC LIMIT 1;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('active', false, 'reason', 'not_started');
  END IF;

  -- Fixed in review: this used to only look for a ping from the
  -- vehicle's registered owner or named co-driver, so a day the roster
  -- (1154's route_day_assignments) hands this route to someone else
  -- showed no bus at all. effective_route_driver is the same roster
  -- resolution set_route_day_driver's own overlap check already uses.
  SELECT portal_user_id INTO v_roster_driver_portal_user_id FROM effective_route_driver(v_booking.route_id, v_booking.travel_date);

  SELECT l.lat, l.lng, l.updated_at INTO v_driver_lat, v_driver_lng, v_driver_updated_at
  FROM route_live_locations l
  JOIN vehicles v ON v.id = v_route.vehicle_id
  WHERE l.route_id = v_booking.route_id
    AND l.portal_user_id IN (v.portal_user_id, v_route.co_driver_portal_user_id, v_roster_driver_portal_user_id)
    AND l.updated_at > now() - interval '5 minutes'
  ORDER BY l.updated_at DESC LIMIT 1;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', s.id, 'label', s.label, 'label_ur', s.label_ur, 'lat', s.lat, 'lng', s.lng, 'stop_order', s.stop_order
  ) ORDER BY s.stop_order), '[]'::jsonb) INTO v_stops
  FROM route_stops s WHERE s.route_id = v_booking.route_id;

  RETURN jsonb_build_object(
    'active', true, 'direction', COALESCE(v_booking.direction, 'outbound'),
    'route_path', v_route.route_path, 'route_duration_min', v_route.route_duration_min,
    'origin', v_route.origin, 'destination', v_route.destination,
    'stops', v_stops, 'boarded_at', v_booking.boarded_at, 'dropped_off_at', v_booking.dropped_off_at,
    'driver_lat', v_driver_lat, 'driver_lng', v_driver_lng, 'driver_updated_at', v_driver_updated_at,
    'run_started_at', v_run.started_at
  );
END;
$function$;
REVOKE ALL ON FUNCTION public.rider_live_bus_location(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rider_live_bus_location(uuid) TO authenticated;
