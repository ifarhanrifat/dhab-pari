-- Dec 27 signed-in test run, L2 (HIGH): QA-COA-03 Peshawar -> Karachi
-- priced at Rs 3,800 on the app, Rs 4,200 at the counter -- the real,
-- intended fare is Rs 3,800 (route_fare_zones has an explicit
-- Peshawar->Karachi zone fare of 3800; the route's bare
-- fare_per_seat_pkr of 4200 is only meant as the fallback default for
-- a city pair with no zone entry).
--
-- place_ride_booking (the app path) already resolves a terminal_zone
-- route's board/alight CITY from the route's own first/last stop when
-- no explicit stop was picked (the normal case for a full-route
-- booking), so it correctly reaches the 3800 zone fare.
-- route_fare_quote -- the one place record_manual_booking (the
-- counter path) validates a typed fare against -- has no such
-- fallback: with null board/alight stop ids it raised "Pick real
-- terminal stops on this route", which record_manual_booking's own
-- EXCEPTION WHEN OTHERS swallowed into "no fare to check against",
-- silently skipping validation entirely. That's how 4200 (the
-- fallback default, not this city pair's real fare) got in uncaught.
-- Giving route_fare_quote the same fallback as place_ride_booking
-- makes it the one real shared source of truth both channels are
-- actually checked against.
create or replace function public.route_fare_quote(p_route_id uuid, p_board_stop_id uuid, p_alight_stop_id uuid, p_seats integer, p_is_round_trip boolean DEFAULT false)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE
  v_route vehicle_routes%ROWTYPE; v_from route_stops%ROWTYPE; v_to route_stops%ROWTYPE;
  v_pair_fare numeric; v_fare_per_seat numeric; v_distance_km numeric; v_mid_rate numeric;
  v_discount_pct numeric := 0; v_total numeric;
  v_board_city varchar; v_alight_city varchar;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;

  IF v_route.fare_mode = 'terminal_zone' THEN
    v_board_city := CASE WHEN p_board_stop_id IS NOT NULL THEN (SELECT fc.city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.id = p_board_stop_id)
      ELSE (SELECT fc.city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.route_id = p_route_id ORDER BY rs.stop_order ASC LIMIT 1) END;
    v_alight_city := CASE WHEN p_alight_stop_id IS NOT NULL THEN (SELECT fc.city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.id = p_alight_stop_id)
      ELSE (SELECT fc.city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.route_id = p_route_id ORDER BY rs.stop_order DESC LIMIT 1) END;
    IF v_board_city IS NULL OR v_alight_city IS NULL THEN RAISE EXCEPTION 'Pick real terminal stops on this route.' USING ERRCODE = 'P0001'; END IF;
    v_fare_per_seat := route_zone_fare_by_city(p_route_id, v_board_city, v_alight_city);
  ELSIF v_route.fare_mode = 'fixed' THEN
    v_fare_per_seat := COALESCE(v_route.fare_per_seat_pkr, 0);
  ELSIF v_route.fare_mode = 'stop_pair' THEN
    SELECT * INTO v_from FROM route_stops WHERE id = p_board_stop_id AND route_id = p_route_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real board stop on this route.' USING ERRCODE = 'P0001'; END IF;
    SELECT * INTO v_to FROM route_stops WHERE id = p_alight_stop_id AND route_id = p_route_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real alight stop on this route.' USING ERRCODE = 'P0001'; END IF;

    SELECT fare_pkr INTO v_pair_fare FROM route_stop_fares
      WHERE route_id = p_route_id AND from_stop_id = LEAST(v_from.id, v_to.id) AND to_stop_id = GREATEST(v_from.id, v_to.id);

    IF v_pair_fare IS NOT NULL THEN
      v_fare_per_seat := v_pair_fare;
    ELSE
      v_distance_km := haversine_km(v_from.lat, v_from.lng, v_to.lat, v_to.lng);
      v_mid_rate := (COALESCE(v_route.fare_per_km_min_pkr, 0) + COALESCE(v_route.fare_per_km_max_pkr, 0)) / 2;
      v_fare_per_seat := round(v_distance_km * v_mid_rate);
    END IF;
  ELSE
    RAISE EXCEPTION 'This route does not support a fare quote.' USING ERRCODE = 'P0001';
  END IF;

  IF p_is_round_trip THEN v_discount_pct := v_route.round_trip_discount_pct; END IF;
  v_total := round(p_seats * v_fare_per_seat * (1 - v_discount_pct / 100));

  RETURN jsonb_build_object('fare_per_seat_pkr', v_fare_per_seat, 'discount_pct', v_discount_pct, 'total_pkr', v_total);
END;
$function$;
