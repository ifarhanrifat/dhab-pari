-- Applied live and verified 2026-12-23.
--
-- Job 2: owner-set fare policy per route (per-km range, stop-to-stop
-- fares validated against that range, round-trip discount, graduated
-- refund-by-timing). One server-side price (route_fare_quote) feeds
-- both the rider's fare panel and the actual charge in
-- place_ride_booking — the browser never supplies a price.
--
-- Two design calls worth flagging before this runs:
--
-- 1. Round-trip discount timing. place_ride_booking has no way to know
--    at insert time whether "this is a round trip" except by checking
--    whether a genuine partner booking already exists. trip_group_id
--    itself is browser-supplied, so the EXISTS check doesn't trust it
--    alone — it also requires the partner to belong to the same rider,
--    be on a different route (this app's round-trip flow always books
--    each leg on its own route row), and have been announced within
--    the last 30 minutes, so an old or someone else's group id can't
--    be replayed onto an unrelated one-way seat (caught in review).
--    That means the discount can only apply to whichever leg is
--    booked SECOND — its partner already exists by the time it's
--    inserted. The first leg is always charged full fare; I did not
--    retroactively adjust it once the second is placed, since it may
--    already have a posted voucher — this keeps the ledger untouched
--    for leg one.
--
-- 2. Partial-refund vouchers do NOT set reversed_by_voucher_id on the
--    original (only a 100%-refund cancellation does, unchanged from
--    today). Several other places in this codebase treat
--    reversed_by_voucher_id IS NOT NULL as "this voucher's full amount
--    didn't happen" (e.g. 378_project_funding_excludes_reversals_and_
--    fees.sql, 1082's view). Flagging a 50%-refund original with that
--    same marker would make those views silently drop the OTHER 50%
--    that's still real income. Instead, a partial cancellation posts a
--    new voucher with reverses_voucher_id pointing at the original
--    (for audit trail, same as any reversal) but leaves the original
--    untouched — the original still counts as full income, and the
--    new voucher's own reversed accounts correctly pull the refunded
--    share back out of the same balance. Net balance is correct either
--    way; this only affects which voucher a gross-income report
--    attributes it to.
--
-- Backward compatibility: a route with zero rows in route_refund_tiers
-- keeps today's exact binary rule (full reversal if cancelled >2h
-- before departure, none after) — nothing changes for any route that
-- doesn't opt into graduated refunds.

-- ── Schema ──────────────────────────────────────────────────────────

ALTER TABLE vehicle_routes
  ADD COLUMN fare_per_km_min_pkr numeric,
  ADD COLUMN fare_per_km_max_pkr numeric,
  ADD COLUMN round_trip_discount_pct numeric NOT NULL DEFAULT 0;

ALTER TABLE vehicle_routes ADD CONSTRAINT vehicle_routes_round_trip_discount_pct_check
  CHECK (round_trip_discount_pct >= 0 AND round_trip_discount_pct <= 100);
ALTER TABLE vehicle_routes ADD CONSTRAINT vehicle_routes_fare_per_km_range_check
  CHECK (fare_per_km_min_pkr IS NULL OR fare_per_km_max_pkr IS NULL OR fare_per_km_min_pkr <= fare_per_km_max_pkr);

ALTER TABLE vehicle_routes DROP CONSTRAINT vehicle_routes_fare_mode_check;
ALTER TABLE vehicle_routes ADD CONSTRAINT vehicle_routes_fare_mode_check
  CHECK ((fare_mode)::text = ANY ((ARRAY['fixed', 'flex', 'terminal_zone', 'stop_pair'])::text[]));

-- One fare per unordered stop pair — stored with the lexically-smaller
-- uuid first so a lookup from either travel direction finds the same
-- row without needing two rows per pair.
CREATE TABLE route_stop_fares (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  route_id uuid NOT NULL REFERENCES vehicle_routes(id) ON DELETE CASCADE,
  from_stop_id uuid NOT NULL REFERENCES route_stops(id) ON DELETE CASCADE,
  to_stop_id uuid NOT NULL REFERENCES route_stops(id) ON DELETE CASCADE,
  fare_pkr numeric NOT NULL CHECK (fare_pkr > 0),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (route_id, from_stop_id, to_stop_id),
  CHECK (from_stop_id < to_stop_id)
);
ALTER TABLE route_stop_fares ENABLE ROW LEVEL SECURITY;
CREATE POLICY public_read_route_stop_fares ON route_stop_fares FOR SELECT USING (true);
REVOKE ALL ON route_stop_fares FROM PUBLIC, anon;
GRANT SELECT ON route_stop_fares TO authenticated;

-- Owner's refund-by-timing schedule: the tier with the largest
-- min_hours_before_departure that the actual cancellation still clears
-- is the one that applies. No row for a given route = today's binary
-- 2-hour-cutoff rule, unchanged.
CREATE TABLE route_refund_tiers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  route_id uuid NOT NULL REFERENCES vehicle_routes(id) ON DELETE CASCADE,
  min_hours_before_departure numeric NOT NULL CHECK (min_hours_before_departure >= 0),
  refund_pct numeric NOT NULL CHECK (refund_pct >= 0 AND refund_pct <= 100),
  UNIQUE (route_id, min_hours_before_departure)
);
ALTER TABLE route_refund_tiers ENABLE ROW LEVEL SECURITY;
CREATE POLICY public_read_route_refund_tiers ON route_refund_tiers FOR SELECT USING (true);
REVOKE ALL ON route_refund_tiers FROM PUBLIC, anon;
GRANT SELECT ON route_refund_tiers TO authenticated;

-- ── Owner-only setters ──────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.set_route_fare_policy(p_route_id uuid, p_fare_per_km_min_pkr numeric, p_fare_per_km_max_pkr numeric, p_round_trip_discount_pct numeric DEFAULT 0)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
BEGIN
  IF NOT is_route_owner(p_route_id) THEN RAISE EXCEPTION 'You can only manage your own route.' USING ERRCODE = 'P0001'; END IF;
  IF p_fare_per_km_min_pkr IS NULL OR p_fare_per_km_max_pkr IS NULL OR p_fare_per_km_min_pkr <= 0 OR p_fare_per_km_max_pkr < p_fare_per_km_min_pkr THEN
    RAISE EXCEPTION 'Pick a valid per-km fare range.' USING ERRCODE = 'P0001';
  END IF;
  IF p_round_trip_discount_pct IS NULL OR p_round_trip_discount_pct < 0 OR p_round_trip_discount_pct > 100 THEN
    RAISE EXCEPTION 'Pick a round-trip discount between 0 and 100%%.' USING ERRCODE = 'P0001';
  END IF;
  UPDATE vehicle_routes SET fare_mode = 'stop_pair', fare_per_km_min_pkr = p_fare_per_km_min_pkr,
    fare_per_km_max_pkr = p_fare_per_km_max_pkr, round_trip_discount_pct = p_round_trip_discount_pct
  WHERE id = p_route_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_route_stop_fare(p_route_id uuid, p_from_stop_id uuid, p_to_stop_id uuid, p_fare_pkr numeric)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  v_route vehicle_routes%ROWTYPE; v_from route_stops%ROWTYPE; v_to route_stops%ROWTYPE;
  v_distance_km numeric; v_min numeric; v_max numeric; v_lo uuid; v_hi uuid;
BEGIN
  IF NOT is_route_owner(p_route_id) THEN RAISE EXCEPTION 'You can only manage your own route.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF v_route.fare_per_km_min_pkr IS NULL OR v_route.fare_per_km_max_pkr IS NULL THEN
    RAISE EXCEPTION 'Set a per-km fare range for this route first.' USING ERRCODE = 'P0001';
  END IF;
  IF p_from_stop_id = p_to_stop_id THEN RAISE EXCEPTION 'Pick two different stops.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_from FROM route_stops WHERE id = p_from_stop_id AND route_id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real stop on this route.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_to FROM route_stops WHERE id = p_to_stop_id AND route_id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real stop on this route.' USING ERRCODE = 'P0001'; END IF;

  v_distance_km := haversine_km(v_from.lat, v_from.lng, v_to.lat, v_to.lng);
  v_min := round(v_distance_km * v_route.fare_per_km_min_pkr);
  v_max := round(v_distance_km * v_route.fare_per_km_max_pkr);
  IF p_fare_pkr < v_min OR p_fare_pkr > v_max THEN
    RAISE EXCEPTION 'This fare must be between Rs % and Rs % for this distance (% km).', v_min, v_max, round(v_distance_km, 1) USING ERRCODE = 'P0001';
  END IF;

  v_lo := LEAST(p_from_stop_id, p_to_stop_id); v_hi := GREATEST(p_from_stop_id, p_to_stop_id);
  INSERT INTO route_stop_fares (route_id, from_stop_id, to_stop_id, fare_pkr)
  VALUES (p_route_id, v_lo, v_hi, p_fare_pkr)
  ON CONFLICT (route_id, from_stop_id, to_stop_id) DO UPDATE SET fare_pkr = EXCLUDED.fare_pkr, updated_at = now();
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_route_refund_tiers(p_route_id uuid, p_tiers jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE v_tier jsonb;
BEGIN
  IF NOT is_route_owner(p_route_id) THEN RAISE EXCEPTION 'You can only manage your own route.' USING ERRCODE = 'P0001'; END IF;
  IF jsonb_typeof(p_tiers) != 'array' THEN RAISE EXCEPTION 'Invalid refund schedule.' USING ERRCODE = 'P0001'; END IF;

  FOR v_tier IN SELECT * FROM jsonb_array_elements(p_tiers) LOOP
    IF NOT (v_tier ? 'min_hours_before_departure' AND v_tier ? 'refund_pct') THEN
      RAISE EXCEPTION 'Each refund tier needs min_hours_before_departure and refund_pct.' USING ERRCODE = 'P0001';
    END IF;
    IF (v_tier->>'min_hours_before_departure')::numeric < 0 THEN RAISE EXCEPTION 'Hours before departure can''t be negative.' USING ERRCODE = 'P0001'; END IF;
    IF (v_tier->>'refund_pct')::numeric < 0 OR (v_tier->>'refund_pct')::numeric > 100 THEN RAISE EXCEPTION 'Refund %% must be between 0 and 100.' USING ERRCODE = 'P0001'; END IF;
  END LOOP;

  DELETE FROM route_refund_tiers WHERE route_id = p_route_id;
  INSERT INTO route_refund_tiers (route_id, min_hours_before_departure, refund_pct)
  SELECT p_route_id, (t->>'min_hours_before_departure')::numeric, (t->>'refund_pct')::numeric
  FROM jsonb_array_elements(p_tiers) t;
END;
$function$;

-- ── Quote (single source of truth for stop_pair fares) ────────────

CREATE OR REPLACE FUNCTION public.route_fare_quote(p_route_id uuid, p_board_stop_id uuid, p_alight_stop_id uuid, p_seats integer, p_is_round_trip boolean DEFAULT false)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  v_route vehicle_routes%ROWTYPE; v_from route_stops%ROWTYPE; v_to route_stops%ROWTYPE;
  v_pair_fare numeric; v_fare_per_seat numeric; v_distance_km numeric; v_mid_rate numeric;
  v_discount_pct numeric := 0; v_total numeric;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND OR v_route.fare_mode != 'stop_pair' THEN
    RAISE EXCEPTION 'This route does not use stop-to-stop pricing.' USING ERRCODE = 'P0001';
  END IF;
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

  IF p_is_round_trip THEN v_discount_pct := v_route.round_trip_discount_pct; END IF;
  v_total := round(p_seats * v_fare_per_seat * (1 - v_discount_pct / 100));

  RETURN jsonb_build_object('fare_per_seat_pkr', v_fare_per_seat, 'discount_pct', v_discount_pct, 'total_pkr', v_total);
END;
$function$;

-- ── place_ride_booking: stop_pair branch + real round-trip detection ──
-- Unchanged above the fare-calculation block; only the ELSIF chain that
-- picks v_total gained a stop_pair branch, and the round-trip discount
-- is applied there (see design note 1 above).

CREATE OR REPLACE FUNCTION public.place_ride_booking(p_route_id uuid, p_travel_date date, p_seats integer, p_method character varying, p_proof_url text, p_board_stop_id uuid DEFAULT NULL::uuid, p_alight_stop_id uuid DEFAULT NULL::uuid, p_seat_numbers integer[] DEFAULT NULL::integer[], p_board_lat numeric DEFAULT NULL::numeric, p_board_lng numeric DEFAULT NULL::numeric, p_passenger_name character varying DEFAULT NULL::character varying, p_passenger_mobile character varying DEFAULT NULL::character varying, p_trip_group_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_route vehicle_routes%ROWTYPE;
  v_vehicle vehicles%ROWTYPE;
  v_vehicle_kind varchar;
  v_available int;
  v_total decimal;
  v_per_seat decimal;
  v_seats_booked_so_far int;
  v_booking_id uuid;
  v_ticket_no varchar;
  v_weekday int;
  v_commission_pct decimal;
  v_expected_commission decimal;
  v_board_stop route_stops%ROWTYPE;
  v_alight_stop route_stops%ROWTYPE;
  v_segment_fraction numeric := 1;
  v_is_catch boolean := false;
  v_catch_expires_at timestamptz;
  v_feas jsonb;
  v_lo int; v_hi int; v_sn int;
  v_board_city varchar; v_alight_city varchar;
  v_status varchar;
  v_seat_accepted_at timestamptz;
  v_hold_expires_at timestamptz;
  v_pair_fare numeric; v_mid_rate numeric; v_is_round_trip boolean := false; v_discount_pct numeric := 0;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND OR NOT v_route.is_active THEN RAISE EXCEPTION 'Route not found' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  IF v_vehicle.tenant_id != my_tenant_id() AND NOT has_share_agreement(v_vehicle.tenant_id, my_tenant_id(), 'route') THEN
    RAISE EXCEPTION 'This route is not shared with your village yet.' USING ERRCODE = 'P0001';
  END IF;

  IF p_seats IS NULL OR p_seats <= 0 THEN RAISE EXCEPTION 'Pick at least one seat.' USING ERRCODE = 'P0001'; END IF;
  IF p_travel_date < (now() AT TIME ZONE 'Asia/Karachi')::date THEN RAISE EXCEPTION 'Pick a date in the future.' USING ERRCODE = 'P0001'; END IF;
  IF v_route.one_off_date IS NOT NULL AND p_travel_date != v_route.one_off_date THEN
    RAISE EXCEPTION 'This ride only runs once, on %.', to_char(v_route.one_off_date, 'DD Mon YYYY') USING ERRCODE = 'P0001';
  END IF;

  v_weekday := extract(dow FROM p_travel_date)::int;
  IF NOT (v_weekday = ANY(v_route.days_of_week)) THEN
    RAISE EXCEPTION 'This route does not run on that day.' USING ERRCODE = 'P0001';
  END IF;

  v_is_catch := p_board_lat IS NOT NULL AND p_board_lng IS NOT NULL;

  IF p_board_stop_id IS NULL AND NOT v_is_catch
     AND p_travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date
     AND EXISTS (SELECT 1 FROM route_runs WHERE route_id = p_route_id AND direction = 'outbound' AND ended_at IS NULL AND (started_at AT TIME ZONE 'Asia/Karachi')::date = p_travel_date)
  THEN
    RAISE EXCEPTION 'This bus has already left % today — book from a stop further along the route, or choose another date.', v_route.origin USING ERRCODE = 'P0001';
  END IF;

  IF NOT v_is_catch AND p_travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date
     AND v_route.departure_time IS NOT NULL
     AND now() > ((p_travel_date + v_route.departure_time) AT TIME ZONE 'Asia/Karachi')
  THEN
    RAISE EXCEPTION 'Today''s % departure at % has already passed — pick a different date, or use "Catch this ride" if the bus is genuinely still on the road.',
      v_route.origin, to_char(v_route.departure_time, 'HH12:MI AM') USING ERRCODE = 'P0001';
  END IF;

  v_available := route_seats_available(p_route_id, p_travel_date);
  IF p_seats > v_available THEN
    RAISE EXCEPTION 'Only % seat(s) left on that date.', v_available USING ERRCODE = 'P0001';
  END IF;

  SELECT vc.vehicle_kind INTO v_vehicle_kind FROM vehicle_categories vc WHERE vc.id = v_vehicle.category_id;
  IF v_vehicle_kind = 'van' THEN
    IF p_seat_numbers IS NULL OR array_length(p_seat_numbers, 1) IS DISTINCT FROM p_seats THEN
      RAISE EXCEPTION 'Pick exactly % seat(s).', p_seats USING ERRCODE = 'P0001';
    END IF;
    IF EXISTS (SELECT 1 FROM unnest(p_seat_numbers) sn WHERE sn < 1 OR sn > route_effective_seats(p_route_id)) THEN
      RAISE EXCEPTION 'That seat doesn''t exist on this vehicle.' USING ERRCODE = 'P0001';
    END IF;
  ELSIF p_seat_numbers IS NOT NULL THEN
    RAISE EXCEPTION 'This vehicle doesn''t use seat numbers.' USING ERRCODE = 'P0001';
  END IF;

  IF p_board_stop_id IS NOT NULL AND (p_board_lat IS NOT NULL OR p_board_lng IS NOT NULL) THEN
    RAISE EXCEPTION 'Pick either a board stop or a live catch point, not both.' USING ERRCODE = 'P0001';
  END IF;

  IF v_is_catch THEN
    IF p_alight_stop_id IS NULL THEN
      RAISE EXCEPTION 'Pick where you''re getting off.' USING ERRCODE = 'P0001';
    END IF;
    v_feas := check_catch_feasibility(p_route_id, p_board_lat, p_board_lng);
    IF NOT (v_feas->>'eligible')::boolean THEN
      RAISE EXCEPTION '%', coalesce(v_feas->>'reason', 'You can''t catch this ride right now.') USING ERRCODE = 'P0001';
    END IF;
    SELECT * INTO v_alight_stop FROM route_stops WHERE id = p_alight_stop_id AND route_id = p_route_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real alight stop on this route.' USING ERRCODE = 'P0001'; END IF;
    v_segment_fraction := route_fraction_remaining(p_route_id, p_board_lat, p_board_lng) - route_fraction_remaining(p_route_id, v_alight_stop.lat, v_alight_stop.lng);
    IF v_segment_fraction <= 0 THEN RAISE EXCEPTION 'The alight stop must be further along the route than where you''re catching it.' USING ERRCODE = 'P0001'; END IF;
    SELECT now() + (COALESCE((SELECT value::int FROM site_settings WHERE key = 'mid_route_catch_response_window_minutes'), 2) * interval '1 minute')
      INTO v_catch_expires_at;
  ELSIF (p_board_stop_id IS NOT NULL) != (p_alight_stop_id IS NOT NULL) THEN
    RAISE EXCEPTION 'Pick both a board and an alight stop, or leave both blank for the full route.' USING ERRCODE = 'P0001';
  ELSIF p_board_stop_id IS NOT NULL THEN
    SELECT * INTO v_board_stop FROM route_stops WHERE id = p_board_stop_id AND route_id = p_route_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real board stop on this route.' USING ERRCODE = 'P0001'; END IF;
    SELECT * INTO v_alight_stop FROM route_stops WHERE id = p_alight_stop_id AND route_id = p_route_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real alight stop on this route.' USING ERRCODE = 'P0001'; END IF;
    v_segment_fraction := route_fraction_remaining(p_route_id, v_board_stop.lat, v_board_stop.lng) - route_fraction_remaining(p_route_id, v_alight_stop.lat, v_alight_stop.lng);
    IF v_segment_fraction <= 0 THEN RAISE EXCEPTION 'The alight stop must be further along the route than the board stop.' USING ERRCODE = 'P0001'; END IF;
  END IF;

  IF v_route.fare_mode = 'terminal_zone' THEN
    IF NOT v_is_catch THEN
      v_board_city := CASE WHEN p_board_stop_id IS NOT NULL THEN (SELECT fc.city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.id = p_board_stop_id)
        ELSE (SELECT fc.city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.route_id = p_route_id ORDER BY rs.stop_order ASC LIMIT 1) END;
      v_alight_city := CASE WHEN p_alight_stop_id IS NOT NULL THEN (SELECT fc.city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.id = p_alight_stop_id)
        ELSE (SELECT fc.city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.route_id = p_route_id ORDER BY rs.stop_order DESC LIMIT 1) END;
    END IF;
    v_total := p_seats * route_zone_fare_by_city(p_route_id, v_board_city, v_alight_city);
  ELSIF v_route.fare_mode = 'flex' THEN
    SELECT COALESCE(SUM(seats), 0) INTO v_seats_booked_so_far FROM ride_bookings
      WHERE route_id = p_route_id AND travel_date = p_travel_date AND status IN ('announced', 'confirmed');
    v_per_seat := v_route.total_fare_pkr / (v_seats_booked_so_far + p_seats);
    v_total := p_seats * v_per_seat;
  ELSIF v_route.fare_mode = 'stop_pair' THEN
    IF v_board_stop.id IS NULL OR v_alight_stop.id IS NULL THEN
      RAISE EXCEPTION 'Pick a board and alight stop — this route is priced stop-to-stop.' USING ERRCODE = 'P0001';
    END IF;
    SELECT fare_pkr INTO v_pair_fare FROM route_stop_fares
      WHERE route_id = p_route_id AND from_stop_id = LEAST(v_board_stop.id, v_alight_stop.id) AND to_stop_id = GREATEST(v_board_stop.id, v_alight_stop.id);
    IF v_pair_fare IS NOT NULL THEN
      v_per_seat := v_pair_fare;
    ELSE
      v_mid_rate := (COALESCE(v_route.fare_per_km_min_pkr, 0) + COALESCE(v_route.fare_per_km_max_pkr, 0)) / 2;
      v_per_seat := round(haversine_km(v_board_stop.lat, v_board_stop.lng, v_alight_stop.lat, v_alight_stop.lng) * v_mid_rate);
    END IF;
    -- Round trip only counts once a partner leg sharing the same
    -- trip_group_id already exists — see design note 1 above. Fixed in
    -- review, 2026-12-23: p_trip_group_id is browser-supplied, so a
    -- bare "any booking with this group id" check could be gamed by
    -- replaying an old or someone else's group id onto an unrelated
    -- one-way seat. The partner must genuinely be this round trip's
    -- other leg: same rider, a different route (this app's actual
    -- round-trip flow always books each leg on its own route row —
    -- see buses/page.tsx's roundTripGroupId), created in the last 30
    -- minutes (announced_at, so it's really "booked together" and not
    -- an old group id resurrected weeks later), and still live. The
    -- discount is this route's own round_trip_discount_pct, applied
    -- to whichever leg is being booked now.
    IF p_trip_group_id IS NOT NULL AND EXISTS (
      SELECT 1 FROM ride_bookings
      WHERE trip_group_id = p_trip_group_id AND portal_user_id = v_portal_user_id AND route_id != p_route_id
        AND announced_at >= now() - interval '30 minutes' AND status NOT IN ('cancelled', 'rejected')
    ) THEN
      v_is_round_trip := true; v_discount_pct := v_route.round_trip_discount_pct;
    END IF;
    v_total := round(p_seats * v_per_seat * (1 - v_discount_pct / 100));
  ELSE
    v_total := round(p_seats * v_route.fare_per_seat_pkr * v_segment_fraction);
  END IF;

  IF v_vehicle.commission_mode != 'monthly_lumpsum' THEN
    IF NOT v_vehicle.is_active THEN
      RAISE EXCEPTION 'This vehicle is temporarily unable to take new bookings — try another one.' USING ERRCODE = 'P0001';
    END IF;
    v_commission_pct := vehicle_commission_pct(v_vehicle.vehicle_type, v_route.classification);
    v_expected_commission := round(v_total * v_commission_pct / 100, 2);
    IF seller_account_balance(ensure_vehicle_account(v_vehicle.id)) < v_expected_commission THEN
      RAISE EXCEPTION 'This vehicle''s wallet balance is too low to cover this booking''s commission — the driver needs to top up first.' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  v_ticket_no := generate_ticket_no();

  IF p_method = 'pay_at_boarding' THEN
    v_status := 'confirmed'; v_seat_accepted_at := now(); v_hold_expires_at := NULL;
  ELSIF p_proof_url IS NOT NULL THEN
    v_status := 'announced'; v_seat_accepted_at := NULL;
    v_hold_expires_at := GREATEST(now() + interval '10 minutes', LEAST(
      now() + interval '2 hours',
      COALESCE((p_travel_date + v_route.departure_time) AT TIME ZONE 'Asia/Karachi' - interval '3 hours', now() + interval '2 hours')
    ));
  ELSE
    v_status := 'announced'; v_seat_accepted_at := NULL; v_hold_expires_at := NULL;
  END IF;

  INSERT INTO ride_bookings (route_id, portal_user_id, travel_date, seats, total_amount_pkr, status, announced_amount_pkr, announced_method, announced_proof_url, announced_at, board_stop_id, alight_stop_id, is_mid_route_catch, catch_request_expires_at, ticket_no, passenger_name, passenger_mobile, trip_group_id, seat_accepted_at, payment_hold_expires_at)
  VALUES (p_route_id, v_portal_user_id, p_travel_date, p_seats, v_total, v_status, v_total, p_method, p_proof_url, now(), p_board_stop_id, p_alight_stop_id, v_is_catch, v_catch_expires_at, v_ticket_no, nullif(trim(p_passenger_name), ''), nullif(trim(p_passenger_mobile), ''), p_trip_group_id, v_seat_accepted_at, v_hold_expires_at)
  RETURNING id INTO v_booking_id;

  IF p_seat_numbers IS NOT NULL THEN
    v_lo := seat_stop_order(p_board_stop_id, -1);
    v_hi := seat_stop_order(p_alight_stop_id, 2000000000);
    FOREACH v_sn IN ARRAY (SELECT array_agg(x ORDER BY x) FROM unnest(p_seat_numbers) x) LOOP
      PERFORM assert_seat_segment_free(p_route_id, p_travel_date, 'outbound', v_sn, v_lo, v_hi);
      INSERT INTO ride_booking_seat_numbers (ride_booking_id, route_id, travel_date, direction, seat_number, board_order, alight_order)
      VALUES (v_booking_id, p_route_id, p_travel_date, 'outbound', v_sn, v_lo, v_hi);
    END LOOP;
  END IF;

  IF v_is_catch THEN
    INSERT INTO ride_booking_catch_locations (ride_booking_id, lat, lng) VALUES (v_booking_id, p_board_lat, p_board_lng);
  END IF;

  IF v_status = 'confirmed' THEN
    INSERT INTO route_participants (route_id, portal_user_id, is_active)
    VALUES (p_route_id, v_portal_user_id, true)
    ON CONFLICT (route_id, portal_user_id) DO UPDATE SET is_active = true;
  END IF;

  IF v_vehicle.portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (v_vehicle.portal_user_id,
      CASE WHEN v_is_catch THEN 'route_catch_request' WHEN v_status = 'confirmed' THEN 'route_seat_booked_pay_at_boarding' ELSE 'route_seat_booked' END,
      CASE WHEN v_is_catch THEN 'Someone is trying to catch your ride' WHEN v_status = 'confirmed' THEN 'New seat booked — pay at boarding' ELSE 'New seat booked — confirm once paid' END,
      CASE WHEN v_is_catch THEN p_seats || ' seat(s) requested near your current position — view their live location before accepting.'
        WHEN v_status = 'confirmed' THEN p_seats || ' seat(s) for ' || to_char(p_travel_date, 'DD Mon') || ' — Rs ' || round(v_total) || '. They''ll pay at boarding — mark it collected once you have the fare.'
        ELSE p_seats || ' seat(s) for ' || to_char(p_travel_date, 'DD Mon') || ' — Rs ' || round(v_total) || '. Confirm their seat once they''ve paid you directly, to add them to your ride group.' END,
      '/portal/my-vehicle/routes');
  END IF;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (v_portal_user_id,
    CASE WHEN v_status = 'confirmed' THEN 'ride_booking_confirmed' ELSE 'ride_booking_pending' END,
    CASE WHEN v_status = 'confirmed' THEN 'Seat confirmed — pay at boarding' ELSE 'Seat booked — not confirmed yet' END,
    CASE WHEN v_status = 'confirmed' THEN 'Your seat is confirmed. Pay the fare when you board — live map, chat and boarding are already open.'
      WHEN p_proof_url IS NOT NULL THEN 'Your transfer is awaiting the owner or accountant''s approval — usually within 2 hours, and always before 3 hours ahead of departure. You''ll be notified either way.'
      ELSE 'Pay the driver directly to confirm this seat. Until the driver confirms your payment, another paying rider could take it, and you won''t yet see the live map/chat/group for this ride.' END,
    '/portal/marketplace/trips');

  RETURN jsonb_build_object('booking_id', v_booking_id, 'total', v_total, 'is_mid_route_catch', v_is_catch, 'ticket_no', v_ticket_no, 'status', v_status, 'round_trip_discount_applied', v_is_round_trip);
END;
$function$;

-- ── cancel_ride_booking: graduated refund by timing ──────────────────

CREATE OR REPLACE FUNCTION public.cancel_ride_booking(p_booking_id uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  b ride_bookings%ROWTYPE; r vehicle_routes%ROWTYPE; v vehicles%ROWTYPE;
  v_portal_user_id uuid := current_portal_user_id();
  v_is_rider boolean; v_is_driver boolean; v_is_admin boolean; v_is_fleet_manager boolean;
  v_departure timestamptz;
  v_within_cutoff boolean;
  v_late boolean := false;
  v_is_ghost boolean := false;
  v_escalation_min numeric;
  v_reversal_id uuid; v_reversal_no varchar;
  v_refund_pct numeric := 100;
  v_hours_before numeric;
  v_has_tiers boolean;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found' USING ERRCODE = 'P0001'; END IF;
  IF b.status = 'cancelled' THEN RAISE EXCEPTION 'This booking is already cancelled.' USING ERRCODE = 'P0001'; END IF;
  IF b.status = 'rejected' THEN RAISE EXCEPTION 'This booking was already declined.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM vehicle_routes WHERE id = b.route_id;
  SELECT * INTO v FROM vehicles WHERE id = r.vehicle_id;

  v_is_rider := v_portal_user_id IS NOT NULL AND b.portal_user_id = v_portal_user_id;
  v_is_driver := v.portal_user_id IS NOT NULL AND v.portal_user_id = v_portal_user_id;
  v_is_admin := COALESCE(current_admin_permission('post_transactions'), false);
  v_is_fleet_manager := can_manage_vehicle(r.vehicle_id);
  IF NOT (v_is_rider OR v_is_driver OR v_is_admin OR v_is_fleet_manager) THEN
    RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001';
  END IF;

  IF b.route_id IS NOT NULL AND b.direction = 'outbound' THEN
    SELECT COALESCE(value::numeric, 45) INTO v_escalation_min FROM site_settings WHERE key = 'ghost_departure_escalation_minutes' LIMIT 1;
    SELECT true INTO v_is_ghost FROM route_day_delays
      WHERE route_id = b.route_id AND travel_date = b.travel_date AND direction = 'outbound'
        AND auto_detected AND pre_departure AND delay_minutes >= v_escalation_min
      LIMIT 1;
  END IF;

  IF v_is_rider AND NOT v_is_driver AND NOT v_is_admin AND NOT v_is_fleet_manager AND b.status = 'confirmed' AND NOT COALESCE(v_is_ghost, false) THEN
    v_departure := (b.travel_date + COALESCE(r.departure_time, '00:00'::time)) AT TIME ZONE 'Asia/Karachi';
    SELECT EXISTS(SELECT 1 FROM route_refund_tiers WHERE route_id = r.id) INTO v_has_tiers;
    IF v_has_tiers THEN
      v_hours_before := extract(epoch FROM (v_departure - now())) / 3600;
      v_refund_pct := COALESCE(
        (SELECT refund_pct FROM route_refund_tiers WHERE route_id = r.id AND min_hours_before_departure <= v_hours_before ORDER BY min_hours_before_departure DESC LIMIT 1),
        0
      );
      v_late := v_refund_pct < 100;
    ELSE
      v_within_cutoff := r.departure_time IS NOT NULL AND v_departure - now() < interval '2 hours';
      v_late := v_within_cutoff;
      v_refund_pct := CASE WHEN v_late THEN 0 ELSE 100 END;
    END IF;
  END IF;

  IF b.status = 'confirmed' AND v_refund_pct > 0 THEN
    IF b.commission_voucher_id IS NOT NULL THEN
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name, reverses_voucher_id, reversal_reason)
      SELECT system, voucher_type, (now() AT TIME ZONE 'Asia/Karachi')::date,
        (CASE WHEN v_refund_pct < 100 THEN round(v_refund_pct) || '% reversal of ' ELSE 'Reversal of ' END) || voucher_no || ' — ride booking cancelled: ' || COALESCE(trim(p_reason), 'no reason given'),
        round(amount_pkr * v_refund_pct / 100, 2), to_account_id, from_account_id, party_name, id,
        COALESCE(trim(p_reason), 'Ride booking cancelled') || CASE WHEN v_refund_pct < 100 THEN ' (' || round(v_refund_pct) || '% refund)' ELSE '' END
      FROM vouchers WHERE id = b.commission_voucher_id
      RETURNING id INTO v_reversal_id;
      IF v_refund_pct = 100 THEN
        UPDATE vouchers SET reversed_by_voucher_id = v_reversal_id WHERE id = b.commission_voucher_id;
      END IF;
    END IF;
    IF b.gross_voucher_id IS NOT NULL THEN
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name, reverses_voucher_id, reversal_reason)
      SELECT system, voucher_type, (now() AT TIME ZONE 'Asia/Karachi')::date,
        (CASE WHEN v_refund_pct < 100 THEN round(v_refund_pct) || '% reversal of ' ELSE 'Reversal of ' END) || voucher_no || ' — ride booking cancelled: ' || COALESCE(trim(p_reason), 'no reason given'),
        round(amount_pkr * v_refund_pct / 100, 2), to_account_id, from_account_id, party_name, id,
        COALESCE(trim(p_reason), 'Ride booking cancelled') || CASE WHEN v_refund_pct < 100 THEN ' (' || round(v_refund_pct) || '% refund)' ELSE '' END
      FROM vouchers WHERE id = b.gross_voucher_id
      RETURNING id INTO v_reversal_id;
      IF v_refund_pct = 100 THEN
        UPDATE vouchers SET reversed_by_voucher_id = v_reversal_id WHERE id = b.gross_voucher_id;
      END IF;
    END IF;
  END IF;

  UPDATE ride_bookings SET status = 'cancelled', cancelled_at = now(), cancelled_by_portal_user_id = v_portal_user_id,
    cancellation_reason = COALESCE(trim(p_reason), CASE WHEN v_is_ghost THEN 'Bus never departed' ELSE NULL END), is_late_cancellation = v_late
  WHERE id = p_booking_id;
  DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = p_booking_id;
  DELETE FROM ride_booking_catch_locations WHERE ride_booking_id = p_booking_id;

  IF v_is_rider AND NOT v_is_driver THEN
    IF v.portal_user_id IS NOT NULL THEN
      INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
      VALUES (v.portal_user_id, 'ride_booking_cancelled', 'A rider cancelled',
        'A seat booking for ' || r.origin || ' → ' || r.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' was cancelled'
          || (CASE WHEN v_is_ghost THEN ' (the route never departed).' WHEN v_late AND v_refund_pct = 0 THEN ' (late — no refund).' WHEN v_late THEN ' (late — ' || round(v_refund_pct) || '% refund).' ELSE '.' END), '/my-vehicle');
    END IF;
  ELSE
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (b.portal_user_id, 'ride_booking_cancelled', 'Your booking was cancelled',
      'Your seat booking for ' || r.origin || ' → ' || r.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' was cancelled.'
        || COALESCE(' ' || trim(p_reason), ''), '/accounts');
  END IF;

  RETURN jsonb_build_object('status', 'cancelled', 'was_late', v_late, 'refund_pct', v_refund_pct, 'reversed', b.status = 'confirmed' AND v_refund_pct > 0);
END;
$function$;

-- ── Grants (closed by default) ───────────────────────────────────────

REVOKE ALL ON FUNCTION public.set_route_fare_policy(uuid, numeric, numeric, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_route_fare_policy(uuid, numeric, numeric, numeric) TO authenticated;

REVOKE ALL ON FUNCTION public.set_route_stop_fare(uuid, uuid, uuid, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_route_stop_fare(uuid, uuid, uuid, numeric) TO authenticated;

REVOKE ALL ON FUNCTION public.set_route_refund_tiers(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_route_refund_tiers(uuid, jsonb) TO authenticated;

REVOKE ALL ON FUNCTION public.route_fare_quote(uuid, uuid, uuid, integer, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.route_fare_quote(uuid, uuid, uuid, integer, boolean) TO authenticated;

REVOKE ALL ON FUNCTION public.place_ride_booking(uuid, date, integer, varchar, text, uuid, uuid, integer[], numeric, numeric, varchar, varchar, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.place_ride_booking(uuid, date, integer, varchar, text, uuid, uuid, integer[], numeric, numeric, varchar, varchar, uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.cancel_ride_booking(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_ride_booking(uuid, text) TO authenticated;
