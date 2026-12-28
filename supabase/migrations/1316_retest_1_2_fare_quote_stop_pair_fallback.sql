-- Retest fix order, item 1.2 (launch blocker): "Coaster can't be
-- booked: fare 0." Real cause, confirmed live by calling
-- route_fare_quote directly (STABLE, no side effects, safe to call
-- for diagnosis): "function haversine_km(double precision, double
-- precision, double precision, double precision) does not exist".
-- QA-COA-03's route (PK_ROUTE_PESHAWAR_KHI) has real, usable lat/lng
-- on every stop and real per-km rates -- this was never a missing-
-- coordinates problem. haversine_km is declared
-- haversine_km(decimal, decimal, decimal, decimal) (475); route_stops.
-- lat/lng are double precision, and Postgres does not resolve that
-- call to the decimal overload automatically -- the exact same
-- mismatch migration 921 already had to fix once, by casting to
-- ::decimal at every other call site in the codebase (1171, 1307,
-- 859, 938). route_fare_quote's own stop_pair branch -- written this
-- same session, in migration 1305 -- never got that cast, so every
-- stop_pair route with no route_stop_fares row for its endpoint pair
-- hit this immediately. record_manual_booking's own EXCEPTION WHEN
-- OTHERS swallowed it into "the route's usual fare couldn't be
-- calculated," and the booking panel's own effect (RouteDetailPanel's
-- stopPairQuote) reads only `data`, not `error`, from the RPC
-- response, so on the client this just silently stayed null -- total
-- 0, Book disabled, no console error of its own.
--
-- Search showed a non-zero ₨4,200 instead only because
-- route_headline_fare_per_seat (1169) wraps this same call in its own
-- EXCEPTION WHEN OTHERS and falls back to the route's raw, stale
-- fare_per_seat_pkr column on any failure -- so search and the
-- booking panel were silently landing on two different numbers for
-- two different reasons (one hid the exception behind a stale
-- column, the other just dropped it).
--
-- Fix: add the missing ::decimal cast, so the real, correct distance-
-- prorated fare computes for every boarding/drop pair on this route
-- (not just first-to-last) -- the actual request, not a band-aid.
-- Once this succeeds, route_headline_fare_per_seat's own call to the
-- same function also succeeds and search shows the real number
-- instead of the stale column, so search and the panel now agree for
-- the right reason. Also added: a last-resort fallback to the
-- route's own fare_per_seat_pkr for any stop_pair route that
-- genuinely has no fare-table row AND no coordinates at all (a
-- different, narrower case this cast doesn't cover) -- so a quote
-- failure stops meaning "zero," without papering over a config gap
-- that should still be filled in with real data.
CREATE OR REPLACE FUNCTION public.route_fare_quote(p_route_id uuid, p_board_stop_id uuid, p_alight_stop_id uuid, p_seats integer, p_is_round_trip boolean DEFAULT false)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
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
    IF p_board_stop_id IS NOT NULL THEN
      SELECT * INTO v_from FROM route_stops WHERE id = p_board_stop_id AND route_id = p_route_id;
      IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real board stop on this route.' USING ERRCODE = 'P0001'; END IF;
    ELSE
      SELECT * INTO v_from FROM route_stops WHERE route_id = p_route_id ORDER BY stop_order ASC LIMIT 1;
      IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real board stop on this route.' USING ERRCODE = 'P0001'; END IF;
    END IF;
    IF p_alight_stop_id IS NOT NULL THEN
      SELECT * INTO v_to FROM route_stops WHERE id = p_alight_stop_id AND route_id = p_route_id;
      IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real alight stop on this route.' USING ERRCODE = 'P0001'; END IF;
    ELSE
      SELECT * INTO v_to FROM route_stops WHERE route_id = p_route_id ORDER BY stop_order DESC LIMIT 1;
      IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real alight stop on this route.' USING ERRCODE = 'P0001'; END IF;
    END IF;

    SELECT fare_pkr INTO v_pair_fare FROM route_stop_fares
      WHERE route_id = p_route_id AND from_stop_id = LEAST(v_from.id, v_to.id) AND to_stop_id = GREATEST(v_from.id, v_to.id);

    IF v_pair_fare IS NOT NULL THEN
      v_fare_per_seat := v_pair_fare;
    ELSE
      v_distance_km := haversine_km(v_from.lat::decimal, v_from.lng::decimal, v_to.lat::decimal, v_to.lng::decimal);
      v_mid_rate := (COALESCE(v_route.fare_per_km_min_pkr, 0) + COALESCE(v_route.fare_per_km_max_pkr, 0)) / 2;
      v_fare_per_seat := round(v_distance_km * v_mid_rate);
    END IF;
    -- Last resort, same figure search already falls back to
    -- (route_headline_fare_per_seat's own caller-side COALESCE to the
    -- raw fare_per_seat_pkr column) -- no fare-table row and no
    -- coordinates to prorate from means there's no real per-leg
    -- number to compute, so show the one number the rider already
    -- saw on the search screen instead of zero.
    IF v_fare_per_seat IS NULL THEN
      v_fare_per_seat := v_route.fare_per_seat_pkr;
    END IF;
  ELSE
    RAISE EXCEPTION 'This route does not support a fare quote.' USING ERRCODE = 'P0001';
  END IF;

  IF v_fare_per_seat IS NULL THEN RAISE EXCEPTION 'The route''s usual fare couldn''t be calculated for this stop pair.' USING ERRCODE = 'P0001'; END IF;

  IF p_is_round_trip THEN v_discount_pct := v_route.round_trip_discount_pct; END IF;
  v_total := round(p_seats * v_fare_per_seat * (1 - v_discount_pct / 100));

  RETURN jsonb_build_object('fare_per_seat_pkr', v_fare_per_seat, 'discount_pct', v_discount_pct, 'total_pkr', v_total);
END;
$function$;
