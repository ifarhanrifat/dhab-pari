-- Security review finding (Batch 1 item 1): charge_vehicle_ride_stake
-- (last redefined in 736) had NO REVOKE/GRANT at all — unlike the
-- vehicle_ride_stake_info helper right below it in the same file,
-- which does revoke from PUBLIC/anon. Postgres grants EXECUTE on a
-- freshly created function to PUBLIC by default, so anyone — signed
-- out included — could call this directly as an RPC with any real
-- vehicle_id and repeatedly drain that vehicle owner's wallet via the
-- 'posting fee' voucher, with no ownership check and no per-booking
-- limit.
--
-- Also restores a real regression (Batch 3): migration 735 explicitly
-- removed the stake charge from place_trip_offer ("the fix Rs 30
-- commission was for the fixed monthly route ride like school vans
-- and not for ride sharing, which already has its own full fare
-- commission charged at completion") — but 828 silently reintroduced
-- the same PERFORM charge_vehicle_ride_stake(...) call while adding
-- its own unrelated schedule-conflict check, double-charging one-off
-- shared-ride posts ever since.
--
-- Fix:
--   1. can_manage_vehicle(p_vehicle_id) (854) is this codebase's own
--      authorization primitive for "may act on this vehicle" — owner,
--      fleet owner, or fleet staff. Both of charge_vehicle_ride_stake's
--      two legitimate callers (place_trip_offer, start_route_run)
--      already check vehicle ownership/is_route_owner before calling
--      it, so adding this check here is a no-op for them and closes
--      the direct-RPC hole.
--   2. REVOKE EXECUTE FROM PUBLIC, anon; GRANT TO authenticated only.
--   3. A new p_dedupe_key param + vehicle_ride_stake_charges ledger —
--      "charge only once per booking" — defaults to NULL (no dedup)
--      so any other historical caller that isn't updated here keeps
--      working unchanged; start_route_run is updated to pass a real
--      key (route + direction + day).
--   4. place_trip_offer: removes the charge call 828 reintroduced,
--      restoring 735's fix, keeping 828's assert_no_trip_conflict.

CREATE TABLE IF NOT EXISTS vehicle_ride_stake_charges (
  vehicle_id uuid NOT NULL REFERENCES vehicles(id) ON DELETE CASCADE,
  dedupe_key text NOT NULL,
  charged_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (vehicle_id, dedupe_key)
);
ALTER TABLE vehicle_ride_stake_charges ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON vehicle_ride_stake_charges FROM PUBLIC, anon, authenticated;
-- No policies — deny-all for every client role, same as
-- business_away_reply_log (1102). Only charge_vehicle_ride_stake
-- itself (SECURITY DEFINER) reads/writes this.

DROP FUNCTION IF EXISTS charge_vehicle_ride_stake(uuid, text);

CREATE FUNCTION charge_vehicle_ride_stake(p_vehicle_id uuid, p_context text, p_dedupe_key text DEFAULT NULL) RETURNS void AS $$
DECLARE
  v vehicles%ROWTYPE; v_stake decimal; v_vehicle_account uuid; v_commission_account uuid; v_voucher_id uuid; v_balance decimal;
BEGIN
  SELECT * INTO v FROM vehicles WHERE id = p_vehicle_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_manage_vehicle(p_vehicle_id) THEN
    RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001';
  END IF;
  IF v.commission_mode <> 'per_order' THEN RETURN; END IF;

  IF p_dedupe_key IS NOT NULL AND EXISTS (
    SELECT 1 FROM vehicle_ride_stake_charges WHERE vehicle_id = p_vehicle_id AND dedupe_key = p_dedupe_key
  ) THEN
    RETURN;
  END IF;

  IF v.category_id IS NOT NULL THEN
    SELECT route_stake_pkr INTO v_stake FROM vehicle_categories WHERE id = v.category_id;
  END IF;
  IF v_stake IS NULL THEN
    SELECT COALESCE((SELECT value::decimal FROM site_settings WHERE key = 'vehicle_ride_posting_stake_pkr'), 30) INTO v_stake;
  END IF;
  IF v_stake <= 0 THEN RETURN; END IF;

  v_vehicle_account := ensure_vehicle_account(p_vehicle_id);
  v_balance := seller_account_balance(v_vehicle_account);
  IF v_balance < v_stake THEN
    RAISE EXCEPTION 'Your wallet balance (Rs %) is too low to cover this Rs % posting fee — top up first.', round(v_balance), v_stake USING ERRCODE = 'P0001';
  END IF;

  SELECT id INTO v_commission_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-4050' AND tenant_id = v.tenant_id;

  INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
  VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
    p_context || ' — posting fee (non-refundable)', v_stake, v_commission_account, v_vehicle_account, v.owner_name)
  RETURNING id INTO v_voucher_id;

  IF v.portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (v.portal_user_id, 'vehicle_ride_stake_charged', 'Posting fee charged',
      'Rs ' || v_stake || ' was charged from your wallet for ' || p_context || ' — this is not refundable.', '/portal/my-vehicle');
  END IF;

  IF p_dedupe_key IS NOT NULL THEN
    INSERT INTO vehicle_ride_stake_charges (vehicle_id, dedupe_key) VALUES (p_vehicle_id, p_dedupe_key) ON CONFLICT DO NOTHING;
  END IF;

  PERFORM check_seller_balance_notify('vehicle', p_vehicle_id);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION charge_vehicle_ride_stake(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION charge_vehicle_ride_stake(uuid, text, text) TO authenticated;

-- start_route_run (990's live body, verbatim) — only change: pass a
-- real dedupe key (route + direction + day) instead of none, so a
-- retried/duplicated call for the same run-start never charges twice.
CREATE OR REPLACE FUNCTION start_route_run(p_route_id uuid, p_direction varchar DEFAULT 'outbound') RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_id uuid; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE; v_portal_user_id uuid := current_portal_user_id();
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_todow int := extract(dow FROM (now() AT TIME ZONE 'Asia/Karachi'))::int;
  v_origin_counter_id uuid;
  v_minutes_to_departure numeric;
  v_stale_run route_runs%ROWTYPE;
BEGIN
  IF NOT is_route_owner(p_route_id) THEN RAISE EXCEPTION 'You can only start your own route.' USING ERRCODE = 'P0001'; END IF;
  IF p_direction NOT IN ('outbound', 'return') THEN RAISE EXCEPTION 'Invalid direction.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v_stale_run FROM route_runs WHERE route_id = p_route_id AND ended_at IS NULL LIMIT 1;
  IF FOUND THEN
    IF EXTRACT(EPOCH FROM (now() - v_stale_run.started_at)) / 3600.0 > route_run_stale_cutoff_hours(p_route_id) THEN
      UPDATE route_run_driver_shifts SET ended_at = now() WHERE route_run_id = v_stale_run.id AND ended_at IS NULL;
      UPDATE route_runs SET ended_at = now() WHERE id = v_stale_run.id;
    ELSE
      RAISE EXCEPTION 'This route already has an active run — end it before starting another.' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  IF v_route.one_off_date IS NOT NULL THEN
    IF v_route.one_off_date != v_today THEN
      RAISE EXCEPTION 'This route only runs once, on %.', to_char(v_route.one_off_date, 'DD Mon YYYY') USING ERRCODE = 'P0001';
    END IF;
  ELSIF NOT (v_todow = ANY(v_route.days_of_week)) THEN
    RAISE EXCEPTION 'This route is not scheduled to run today.' USING ERRCODE = 'P0001';
  END IF;

  IF p_direction = 'return' AND NOT EXISTS (
    SELECT 1 FROM route_runs
    WHERE route_id = p_route_id AND direction = 'outbound' AND ended_at IS NOT NULL
      AND (started_at AT TIME ZONE 'Asia/Karachi')::date = v_today
  ) THEN
    RAISE EXCEPTION 'Start and finish today''s departure run before starting the return (wapsi) run.' USING ERRCODE = 'P0001';
  END IF;

  IF p_direction = 'outbound' AND v_route.departure_time IS NOT NULL THEN
    v_minutes_to_departure := extract(epoch FROM (((v_today + v_route.departure_time) AT TIME ZONE 'Asia/Karachi') - now())) / 60;
    IF v_minutes_to_departure > 120 THEN
      RAISE EXCEPTION 'Too early to start — % departs at %, up to 2 hours before is allowed.',
        v_route.origin, to_char(v_route.departure_time, 'HH12:MI AM') USING ERRCODE = 'P0001';
    END IF;
  END IF;

  v_origin_counter_id := route_origin_counter_id(p_route_id);
  IF v_origin_counter_id IS NOT NULL AND NOT is_terminal_incharge_or_admin(v_origin_counter_id) THEN
    RAISE EXCEPTION 'Only this route''s origin terminal can start it — ask the terminal in charge to start the run.' USING ERRCODE = 'P0001';
  END IF;

  IF EXISTS (SELECT 1 FROM hourly_bookings WHERE vehicle_id = v_vehicle.id AND status = 'in_progress') THEN
    RAISE EXCEPTION 'This vehicle is currently out on an hourly rental — finish that trip before starting a scheduled run.' USING ERRCODE = 'P0001';
  END IF;
  IF EXISTS (SELECT 1 FROM rental_bookings WHERE vehicle_id = v_vehicle.id AND status = 'in_progress') THEN
    RAISE EXCEPTION 'This vehicle is currently out on a rental trip — finish that trip before starting a scheduled run.' USING ERRCODE = 'P0001';
  END IF;

  PERFORM charge_vehicle_ride_stake(v_route.vehicle_id, 'Route run started (' ||
    (CASE WHEN p_direction = 'return' THEN v_route.destination || ' → ' || v_route.origin ELSE v_route.origin || ' → ' || v_route.destination END) || ')',
    p_route_id::text || ':' || p_direction || ':' || v_today::text);

  INSERT INTO route_runs (route_id, direction) VALUES (p_route_id, p_direction) RETURNING id INTO v_id;

  INSERT INTO route_run_driver_shifts (route_run_id, driver_portal_user_id) VALUES (v_id, v_portal_user_id);

  INSERT INTO route_participants (route_id, portal_user_id, is_active, sharing_location)
  VALUES (p_route_id, v_portal_user_id, true, true)
  ON CONFLICT (route_id, portal_user_id) DO UPDATE SET sharing_location = true, is_active = true;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  SELECT rp.portal_user_id, 'route_run_started', 'The van is on its way',
    (CASE WHEN p_direction = 'return' THEN v_route.destination || ' → ' || v_route.origin ELSE v_route.origin || ' → ' || v_route.destination END) || ' — live arrival times are now showing.',
    '/portal/marketplace/route/' || p_route_id
  FROM route_participants rp WHERE rp.route_id = p_route_id AND rp.is_active = true;

  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION start_route_run(uuid, varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION start_route_run(uuid, varchar) TO authenticated;

-- place_trip_offer (828's live body, verbatim) — only change: removes
-- the PERFORM charge_vehicle_ride_stake(...) line 828 reintroduced,
-- restoring 735's fix. assert_no_trip_conflict (828's real addition)
-- is kept.
CREATE OR REPLACE FUNCTION public.place_trip_offer(p_vehicle_id uuid, p_trip_type character varying, p_origin character varying, p_origin_ur character varying, p_destination character varying, p_destination_ur character varying, p_classification character varying, p_travel_date date, p_departure_time_estimate time without time zone, p_seats_available integer, p_listed_fare_per_seat_pkr numeric DEFAULT NULL::numeric, p_distance_km numeric DEFAULT NULL::numeric, p_dest_lat numeric DEFAULT NULL::numeric, p_dest_lng numeric DEFAULT NULL::numeric, p_return_departure_time_estimate time without time zone DEFAULT NULL, p_return_wait_minutes int DEFAULT NULL)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_portal_user_id uuid := current_portal_user_id(); v_id uuid; v_allows_out_of_city boolean; v_is_online boolean; v_fair decimal;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  SELECT allows_out_of_city, is_online INTO v_allows_out_of_city, v_is_online FROM vehicles WHERE id = p_vehicle_id AND portal_user_id = v_portal_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001'; END IF;
  IF NOT v_is_online THEN RAISE EXCEPTION 'Go online first — you can''t post a new trip while offline.' USING ERRCODE = 'P0001'; END IF;
  IF NOT vehicle_ride_eligible(p_vehicle_id) THEN
    RAISE EXCEPTION 'Your vehicle''s class is not enabled for rides — ask the committee.' USING ERRCODE = 'P0001';
  END IF;
  IF p_trip_type NOT IN ('oneway', 'return') THEN RAISE EXCEPTION 'Pick one-way or return.' USING ERRCODE = 'P0001'; END IF;
  IF p_classification = 'out_of_city' AND NOT v_allows_out_of_city THEN
    RAISE EXCEPTION 'This vehicle is only set up for trips within the home city — ask the committee if you need out-of-station enabled.' USING ERRCODE = 'P0001';
  END IF;
  IF p_travel_date < (now() AT TIME ZONE 'Asia/Karachi')::date THEN RAISE EXCEPTION 'Pick a date in the future.' USING ERRCODE = 'P0001'; END IF;
  IF p_seats_available IS NULL OR p_seats_available <= 0 THEN RAISE EXCEPTION 'Enter how many seats are free.' USING ERRCODE = 'P0001'; END IF;

  PERFORM assert_no_trip_conflict(p_vehicle_id, p_travel_date, p_departure_time_estimate);

  IF EXISTS (
    SELECT 1 FROM vehicle_trip_offers
     WHERE vehicle_id = p_vehicle_id
       AND status = 'open'
       AND travel_date >= (now() AT TIME ZONE 'Asia/Karachi')::date
  ) THEN
    RAISE EXCEPTION 'You already have an open trip posted — close it (or wait for its date to pass) before posting a new one.' USING ERRCODE = 'P0001';
  END IF;

  IF p_distance_km IS NOT NULL THEN
    v_fair := (fare_band_for('trip_share', p_distance_km)->>'fair')::decimal;
    IF v_fair IS NOT NULL THEN
      IF p_listed_fare_per_seat_pkr IS NULL THEN
        p_listed_fare_per_seat_pkr := round(v_fair);
      ELSIF round(p_listed_fare_per_seat_pkr) > round(v_fair) THEN
        RAISE EXCEPTION 'The fair fare per seat for this distance is ₨% — you can list that or less, not more.', round(v_fair) USING ERRCODE = 'P0001';
      END IF;
    END IF;
  END IF;

  IF p_listed_fare_per_seat_pkr IS NULL OR p_listed_fare_per_seat_pkr < 0 THEN
    RAISE EXCEPTION 'Enter the fare per seat.' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO vehicle_trip_offers (vehicle_id, trip_type, origin, origin_ur, destination, destination_ur, classification, travel_date, departure_time_estimate, seats_available, listed_fare_per_seat_pkr, distance_km, dest_lat, dest_lng, return_departure_time_estimate, return_wait_minutes)
  VALUES (p_vehicle_id, p_trip_type, p_origin, NULLIF(p_origin_ur, ''), p_destination, NULLIF(p_destination_ur, ''), p_classification, p_travel_date, p_departure_time_estimate, p_seats_available, p_listed_fare_per_seat_pkr, p_distance_km, p_dest_lat, p_dest_lng,
    CASE WHEN p_trip_type = 'return' THEN p_return_departure_time_estimate ELSE NULL END,
    CASE WHEN p_trip_type = 'return' THEN p_return_wait_minutes ELSE NULL END)
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$function$;
REVOKE ALL ON FUNCTION public.place_trip_offer(uuid, character varying, character varying, character varying, character varying, character varying, character varying, date, time without time zone, integer, numeric, numeric, numeric, numeric, time without time zone, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.place_trip_offer(uuid, character varying, character varying, character varying, character varying, character varying, character varying, date, time without time zone, integer, numeric, numeric, numeric, numeric, time without time zone, int) TO authenticated;
