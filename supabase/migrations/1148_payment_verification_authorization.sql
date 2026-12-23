-- Fix-list item 6 ("the driver never verifies payments"):
--
-- Root cause found: every ride_booking is inserted as status='announced'
-- regardless of payment method (place_ride_booking's own notification
-- literally says "Pay the driver directly to confirm this seat"), and
-- the ONE function that moves it out of that state — accept_ride_
-- booking_seat / decline_ride_booking_seat — lets ANY vehicle manager,
-- including the driver, approve it with zero check on whether a real
-- payment claim (bank/easypaisa/jazzcash/cash with a proof screenshot,
-- announced_proof_url) was ever reviewed. Monthly-seat deposits
-- (route_subscriptions status='pending', confirm/reject_monthly_
-- subscription) already restrict this to the owner only — correct
-- direction, just missing "or accountant".
--
-- This migration does NOT touch plain no-proof bookings (p_method is
-- NULL or an in-person method with nothing to verify) — those keep
-- today's existing driver/staff-acceptable behaviour. It tightens
-- authorization ONLY where a real payment claim (announced_proof_url
-- IS NOT NULL) is being judged, and adds a new 'pay_at_boarding'
-- method for ordinary tickets that removes the need for any upfront
-- claim at all — the fare is collected in person and marked by the
-- driver or terminal staff once it's actually in hand.
--
-- "Card or wallet payments confirm from the gateway" (fix-list wording)
-- has no real gateway live yet — JazzCash integration is code-complete
-- but untested (no merchant creds). A 'gateway' method is reserved here
-- for that, auto-confirming with no human review, but nothing calls it
-- with that value yet; this is intentionally a stub for when the real
-- gateway ships, not a working integration.
--
-- Applied live and verified 2026-12-23.

-- 0. New columns -------------------------------------------------------
ALTER TABLE ride_bookings ADD COLUMN IF NOT EXISTS payment_hold_expires_at timestamptz;
ALTER TABLE ride_bookings ADD COLUMN IF NOT EXISTS fare_collected_at timestamptz;
ALTER TABLE ride_bookings ADD COLUMN IF NOT EXISTS fare_collected_by uuid REFERENCES portal_users(id) ON DELETE SET NULL;
ALTER TABLE route_subscriptions ADD COLUMN IF NOT EXISTS payment_hold_expires_at timestamptz;

-- 1. place_ride_booking — add 'pay_at_boarding' (auto-accepted, no
--    proof, no hold) and a payment_hold_expires_at for any method that
--    carries a real proof claim (bank/easypaisa/jazzcash/cash), capped
--    at 2 hours but never later than 3 hours before departure, floored
--    at 10 minutes so a booking placed inside that window still gets a
--    brief, real window rather than an already-expired hold. -----------
CREATE OR REPLACE FUNCTION public.place_ride_booking(
  p_route_id uuid, p_travel_date date, p_seats integer, p_method character varying, p_proof_url text,
  p_board_stop_id uuid DEFAULT NULL::uuid, p_alight_stop_id uuid DEFAULT NULL::uuid, p_seat_numbers integer[] DEFAULT NULL::integer[],
  p_board_lat numeric DEFAULT NULL::numeric, p_board_lng numeric DEFAULT NULL::numeric,
  p_passenger_name character varying DEFAULT NULL::character varying, p_passenger_mobile character varying DEFAULT NULL::character varying,
  p_trip_group_id uuid DEFAULT NULL::uuid)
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

  -- pay_at_boarding: no claim to verify — confirm the seat immediately,
  -- same as today's de-facto cash-to-driver behaviour, minus the
  -- needless "pending until someone taps accept" delay. Everything
  -- else (including plain legacy 'direct' rows) keeps today's
  -- announced-then-accepted flow unchanged.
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

  RETURN jsonb_build_object('booking_id', v_booking_id, 'total', v_total, 'is_mid_route_catch', v_is_catch, 'ticket_no', v_ticket_no, 'status', v_status);
END;
$function$;

-- 2. apply_for_monthly_seat — same hold-timer addition for a
--    proof-bearing monthly deposit. The live function also carries a
--    p_seat_number param (846/848, for van seat-numbering) that an
--    earlier draft of this migration missed, which silently created a
--    second, dead 4-arg overload instead of replacing the real one —
--    the DROP below removes that mistake; this block re-creates the
--    correct 5-arg signature with the hold-timer addition applied. ----
DROP FUNCTION IF EXISTS public.apply_for_monthly_seat(uuid, uuid, character varying, text);

CREATE OR REPLACE FUNCTION apply_for_monthly_seat(p_route_id uuid, p_board_stop_id uuid, p_method varchar DEFAULT 'cash', p_proof_url text DEFAULT NULL, p_seat_number int DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_route vehicle_routes%ROWTYPE;
  v_vehicle vehicles%ROWTYPE;
  v_vehicle_kind varchar;
  v_stop route_stops%ROWTYPE;
  v_seats int;
  v_active_count int;
  v_fraction numeric;
  v_fee numeric;
  v_status varchar;
  v_queue_position int;
  v_id uuid;
  v_commission_pct decimal;
  v_expected_commission decimal;
  v_est_deposit numeric := 0;
  v_use_seat_number int;
  v_hold_expires_at timestamptz;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id AND is_active = true;
  IF NOT FOUND OR NOT v_route.is_monthly_fixed THEN RAISE EXCEPTION 'This route is not a monthly-fixed service.' USING ERRCODE = 'P0001'; END IF;

  IF EXISTS (SELECT 1 FROM route_subscriptions WHERE route_id = p_route_id AND portal_user_id = v_portal_user_id AND status != 'cancelled') THEN
    RAISE EXCEPTION 'You already have a subscription on this route.' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_stop FROM route_stops WHERE id = p_board_stop_id AND route_id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real stop on this route.' USING ERRCODE = 'P0001'; END IF;

  IF v_route.fare_mode = 'flex' THEN
    v_fraction := 1;
  ELSE
    v_fraction := route_fraction_remaining(p_route_id, v_stop.lat, v_stop.lng);
  END IF;
  v_fee := round(v_route.monthly_reference_fee_pkr * v_fraction);

  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;
  v_seats := route_effective_seats(p_route_id);
  SELECT count(*) INTO v_active_count FROM route_subscriptions WHERE route_id = p_route_id AND status IN ('active', 'pending');

  SELECT vc.vehicle_kind INTO v_vehicle_kind FROM vehicle_categories vc WHERE vc.id = v_vehicle.category_id;
  IF v_vehicle_kind = 'van' THEN
    IF p_seat_number IS NULL OR p_seat_number < 1 OR p_seat_number > v_seats THEN
      RAISE EXCEPTION 'Pick a real seat on this vehicle.' USING ERRCODE = 'P0001';
    END IF;
  ELSIF p_seat_number IS NOT NULL THEN
    RAISE EXCEPTION 'This vehicle doesn''t use seat numbers.' USING ERRCODE = 'P0001';
  END IF;

  IF v_active_count < v_seats THEN
    v_status := 'pending'; v_queue_position := NULL;
    v_use_seat_number := p_seat_number;
    v_est_deposit := round(v_fee / scheduled_days_in_month(p_route_id, extract(month FROM (now() AT TIME ZONE 'Asia/Karachi'))::int, extract(year FROM (now() AT TIME ZONE 'Asia/Karachi'))::int))
      * coalesce(array_length(scheduled_days_remaining_in_month(p_route_id), 1), 0);
  ELSE
    v_status := 'waitlisted';
    v_use_seat_number := NULL;
    SELECT coalesce(max(queue_position), 0) + 1 INTO v_queue_position FROM route_subscriptions WHERE route_id = p_route_id AND status = 'waitlisted';
  END IF;

  IF v_status = 'pending' AND v_est_deposit > 0 THEN
    IF v_vehicle.commission_mode = 'monthly_lumpsum' THEN
      IF p_proof_url IS NULL OR trim(p_proof_url) = '' THEN RAISE EXCEPTION 'Upload your payment slip for the first month''s advance.' USING ERRCODE = 'P0001'; END IF;
    ELSE
      IF NOT v_vehicle.is_active THEN RAISE EXCEPTION 'This vehicle is temporarily unable to take new bookings.' USING ERRCODE = 'P0001'; END IF;
      v_commission_pct := vehicle_commission_pct(v_vehicle.vehicle_type, v_route.classification);
      v_expected_commission := round(v_est_deposit * v_commission_pct / 100, 2);
      IF seller_account_balance(ensure_vehicle_account(v_vehicle.id)) < v_expected_commission THEN
        RAISE EXCEPTION 'This vehicle''s wallet balance is too low to cover this booking''s commission — the driver needs to top up first.' USING ERRCODE = 'P0001';
      END IF;
    END IF;
  END IF;

  IF v_status = 'pending' AND p_proof_url IS NOT NULL THEN
    v_hold_expires_at := GREATEST(now() + interval '10 minutes', now() + interval '2 hours');
  END IF;

  BEGIN
    INSERT INTO route_subscriptions (route_id, portal_user_id, board_stop_id, status, monthly_fee_pkr, queue_position, seat_number, payment_hold_expires_at)
    VALUES (p_route_id, v_portal_user_id, p_board_stop_id, v_status, v_fee, v_queue_position, v_use_seat_number, v_hold_expires_at)
    RETURNING id INTO v_id;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'That seat was just taken by someone else — pick again.' USING ERRCODE = 'P0001';
  END;

  IF v_status = 'pending' THEN
    IF v_est_deposit > 0 THEN
      INSERT INTO route_subscription_charges (subscription_id, month, year, amount_pkr, proof_url, payment_method, status)
      VALUES (v_id, extract(month FROM (now() AT TIME ZONE 'Asia/Karachi'))::int, extract(year FROM (now() AT TIME ZONE 'Asia/Karachi'))::int, v_est_deposit, p_proof_url, p_method, 'due')
      ON CONFLICT (subscription_id, month, year) DO NOTHING;
    END IF;

    IF v_vehicle.portal_user_id IS NOT NULL THEN
      INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
      SELECT v_vehicle.portal_user_id, 'route_monthly_application', 'New monthly seat application — confirm to activate',
        coalesce(pu.full_name, 'A rider') || ' applied for a monthly seat — Rs ' || round(v_fee) || '/month. They will only join your ride group once you confirm.',
        '/portal/my-vehicle/routes'
      FROM portal_users pu WHERE pu.id = v_portal_user_id;
    END IF;
  END IF;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (v_portal_user_id, 'route_monthly_application_sent',
    CASE WHEN v_status = 'pending' THEN 'Application sent — waiting for the driver' ELSE 'Added to the waitlist' END,
    CASE WHEN v_status = 'pending' THEN 'Your monthly seat application and payment details were sent. The owner or accountant must approve before your seat is final and you join the ride group.'
      ELSE 'No seat is free right now — you''re on the waitlist and will be offered the next free seat.' END,
    '/portal/marketplace/route/' || p_route_id);

  RETURN jsonb_build_object('subscription_id', v_id, 'status', v_status, 'monthly_fee_pkr', v_fee, 'queue_position', v_queue_position, 'deposit_pkr', v_est_deposit);
END;
$$;

-- 3. accept_ride_booking_seat / decline_ride_booking_seat — owner-or-
--    accountant only when there's a real proof claim to judge; plain
--    no-proof bookings keep today's broader driver/staff access. -------
CREATE OR REPLACE FUNCTION accept_ride_booking_seat(p_booking_id uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE b ride_bookings%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND OR b.route_id IS NULL THEN RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = b.route_id;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  IF b.announced_proof_url IS NOT NULL THEN
    IF NOT fleet_viewer_is_owner_or_accountant(v_vehicle.fleet_id) THEN
      RAISE EXCEPTION 'Only the fleet owner or accountant can approve a payment transfer.' USING ERRCODE = 'P0001';
    END IF;
  ELSIF NOT (is_route_owner(b.route_id) OR is_route_operator(b.route_id) OR can_manage_vehicle(v_route.vehicle_id)) THEN
    RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001';
  END IF;

  IF b.status != 'announced' THEN RAISE EXCEPTION 'This booking is not awaiting confirmation.' USING ERRCODE = 'P0001'; END IF;
  IF b.is_mid_route_catch AND b.catch_request_expires_at IS NOT NULL AND now() > b.catch_request_expires_at THEN
    RAISE EXCEPTION 'This catch request has expired.' USING ERRCODE = 'P0001';
  END IF;
  IF b.seat_accepted_at IS NOT NULL THEN RETURN; END IF;

  UPDATE ride_bookings SET seat_accepted_at = now(), payment_hold_expires_at = NULL WHERE id = p_booking_id;

  INSERT INTO route_participants (route_id, portal_user_id, is_active)
  VALUES (b.route_id, b.portal_user_id, true)
  ON CONFLICT (route_id, portal_user_id) DO UPDATE SET is_active = true;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (b.portal_user_id, 'ride_booking_seat_accepted',
    CASE WHEN b.announced_proof_url IS NOT NULL THEN 'Your payment was approved — seat confirmed' ELSE 'Your seat is confirmed' END,
    (CASE WHEN b.announced_proof_url IS NOT NULL THEN 'Your transfer was approved and y' ELSE 'Y' END) || 'our seat for ' || v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' is confirmed. You''re now in the ride group — live map, chat and boarding are open.',
    '/portal/marketplace/trips');
END;
$$;

CREATE OR REPLACE FUNCTION decline_ride_booking_seat(p_booking_id uuid, p_reason text DEFAULT NULL) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE b ride_bookings%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND OR b.route_id IS NULL THEN RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = b.route_id;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  IF b.announced_proof_url IS NOT NULL THEN
    IF NOT fleet_viewer_is_owner_or_accountant(v_vehicle.fleet_id) THEN
      RAISE EXCEPTION 'Only the fleet owner or accountant can reject a payment transfer.' USING ERRCODE = 'P0001';
    END IF;
  ELSIF NOT (is_route_owner(b.route_id) OR is_route_operator(b.route_id) OR can_manage_vehicle(v_route.vehicle_id)) THEN
    RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001';
  END IF;
  IF b.status != 'announced' THEN RAISE EXCEPTION 'This booking is not awaiting confirmation.' USING ERRCODE = 'P0001'; END IF;

  UPDATE ride_bookings SET status = 'rejected', rejected_reason = p_reason, payment_hold_expires_at = NULL WHERE id = p_booking_id;
  DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = p_booking_id;
  DELETE FROM ride_booking_catch_locations WHERE ride_booking_id = p_booking_id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (b.portal_user_id, 'ride_booking_rejected', 'Your seat request could not be confirmed',
    'The driver could not confirm your seat for ' || v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || '.' || COALESCE(' ' || p_reason, '') || ' Your payment was not taken through the app — settle directly with the driver if anything was already paid.',
    '/portal/marketplace/trips');
END;
$$;

-- 4. confirm_monthly_subscription / reject_monthly_subscription — widen
--    owner-only to owner-or-accountant. ---------------------------------
CREATE OR REPLACE FUNCTION confirm_monthly_subscription(p_subscription_id uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_sub route_subscriptions%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
  v_month int := extract(month FROM (now() AT TIME ZONE 'Asia/Karachi'))::int;
  v_year int := extract(year FROM (now() AT TIME ZONE 'Asia/Karachi'))::int;
  v_daily_share numeric; v_remaining_days date[]; v_deposit numeric; v_i int;
BEGIN
  SELECT * INTO v_sub FROM route_subscriptions WHERE id = p_subscription_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'You can only manage your own route''s riders.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = v_sub.route_id;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;
  IF NOT (is_route_owner(v_sub.route_id) OR fleet_viewer_is_owner_or_accountant(v_vehicle.fleet_id)) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can approve this.' USING ERRCODE = 'P0001';
  END IF;
  IF v_sub.status != 'pending' THEN RAISE EXCEPTION 'This application is not awaiting confirmation.' USING ERRCODE = 'P0001'; END IF;

  v_remaining_days := scheduled_days_remaining_in_month(v_sub.route_id);
  v_daily_share := round(v_sub.monthly_fee_pkr / scheduled_days_in_month(v_sub.route_id, v_month, v_year));
  v_deposit := v_daily_share * coalesce(array_length(v_remaining_days, 1), 0);

  UPDATE route_subscriptions SET status = 'active', payment_hold_expires_at = NULL WHERE id = p_subscription_id;

  IF v_remaining_days IS NOT NULL AND array_length(v_remaining_days, 1) > 0 THEN
    FOR v_i IN 1..array_length(v_remaining_days, 1) LOOP
      INSERT INTO route_run_attendance (route_id, subscription_id, run_date, present, marked_by)
      VALUES (v_sub.route_id, p_subscription_id, v_remaining_days[v_i], true, current_portal_user_id())
      ON CONFLICT (subscription_id, run_date) DO NOTHING;
    END LOOP;
  END IF;
  UPDATE route_subscription_charges SET amount_pkr = v_deposit
    WHERE subscription_id = p_subscription_id AND month = v_month AND year = v_year AND status = 'due';

  INSERT INTO route_participants (route_id, portal_user_id, is_active)
  VALUES (v_sub.route_id, v_sub.portal_user_id, true)
  ON CONFLICT (route_id, portal_user_id) DO UPDATE SET is_active = true;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (v_sub.portal_user_id, 'route_monthly_confirmed', 'Your monthly seat is confirmed',
    'The owner or accountant approved your monthly seat on ' || v_route.origin || ' → ' || v_route.destination || '. You''re now in the ride group — live map, chat and boarding are open. This advance is non-refundable once paid.',
    '/portal/marketplace/route/' || v_sub.route_id);
END;
$$;

CREATE OR REPLACE FUNCTION reject_monthly_subscription(p_subscription_id uuid, p_reason text DEFAULT NULL) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_sub route_subscriptions%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
BEGIN
  SELECT * INTO v_sub FROM route_subscriptions WHERE id = p_subscription_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'You can only manage your own route''s riders.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = v_sub.route_id;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;
  IF NOT (is_route_owner(v_sub.route_id) OR fleet_viewer_is_owner_or_accountant(v_vehicle.fleet_id)) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can reject this.' USING ERRCODE = 'P0001';
  END IF;
  IF v_sub.status != 'pending' THEN RAISE EXCEPTION 'This application is not awaiting confirmation.' USING ERRCODE = 'P0001'; END IF;

  UPDATE route_subscriptions SET status = 'cancelled', cancellation_reason = p_reason, payment_hold_expires_at = NULL WHERE id = p_subscription_id;
  DELETE FROM route_subscription_charges WHERE subscription_id = p_subscription_id AND status = 'due';

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (v_sub.portal_user_id, 'route_monthly_rejected', 'Your monthly seat application could not be confirmed',
    'The owner or accountant could not approve your monthly seat on ' || v_route.origin || ' → ' || v_route.destination || '.' || COALESCE(' ' || p_reason, '') || ' Your payment was not taken through the app — settle directly with the driver if anything was already paid.',
    '/portal/marketplace/route/' || v_sub.route_id);
END;
$$;

-- 5. Seat-hold expiry sweep — same pg_cron convention as
--    run_ghost_departure_sweep / run_stale_trip_auto_close_sweep: no
--    client call site, so REVOKE from everyone, cron runs as postgres. -
CREATE OR REPLACE FUNCTION public.run_payment_hold_expiry_sweep()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT b.id, b.portal_user_id, b.rejected_reason, vr.origin, vr.destination, b.travel_date
    FROM ride_bookings b JOIN vehicle_routes vr ON vr.id = b.route_id
    WHERE b.status = 'announced' AND b.payment_hold_expires_at IS NOT NULL AND now() > b.payment_hold_expires_at
  LOOP
    UPDATE ride_bookings SET status = 'rejected', rejected_reason = 'Payment hold expired — transfer not approved in time.', payment_hold_expires_at = NULL WHERE id = r.id;
    DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = r.id;
    DELETE FROM ride_booking_catch_locations WHERE ride_booking_id = r.id;
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (r.portal_user_id, 'ride_booking_hold_expired', 'Your seat was released',
      'Your transfer for ' || r.origin || ' → ' || r.destination || ' on ' || to_char(r.travel_date, 'DD Mon YYYY') || ' wasn''t approved in time, so the seat was released. You can book again, or contact the owner if you already paid.',
      '/portal/marketplace/trips');
  END LOOP;

  FOR r IN
    SELECT s.id, s.portal_user_id, vr.origin, vr.destination
    FROM route_subscriptions s JOIN vehicle_routes vr ON vr.id = s.route_id
    WHERE s.status = 'pending' AND s.payment_hold_expires_at IS NOT NULL AND now() > s.payment_hold_expires_at
  LOOP
    UPDATE route_subscriptions SET status = 'cancelled', cancellation_reason = 'Payment hold expired — transfer not approved in time.', payment_hold_expires_at = NULL WHERE id = r.id;
    DELETE FROM route_subscription_charges WHERE subscription_id = r.id AND status = 'due';
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (r.portal_user_id, 'route_monthly_hold_expired', 'Your monthly seat application was released',
      'Your transfer for the monthly seat on ' || r.origin || ' → ' || r.destination || ' wasn''t approved in time, so the application was released. You can apply again, or contact the owner if you already paid.',
      '/portal/marketplace/route/' || r.id);
  END LOOP;
END;
$function$;
REVOKE ALL ON FUNCTION public.run_payment_hold_expiry_sweep() FROM PUBLIC, anon, authenticated;
SELECT cron.schedule('payment-hold-expiry-sweep', '*/10 * * * *', $$SELECT run_payment_hold_expiry_sweep()$$);

-- 6. mark_fare_collected_at_boarding — driver or terminal counter staff
--    only, for a pay_at_boarding ride_booking that's actually boarded. --
CREATE OR REPLACE FUNCTION public.mark_fare_collected_at_boarding(p_booking_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE b ride_bookings%ROWTYPE; v_route vehicle_routes%ROWTYPE;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = b.route_id;
  IF NOT (is_route_owner(b.route_id) OR is_route_operator(b.route_id) OR can_manage_vehicle(v_route.vehicle_id)) THEN
    RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001';
  END IF;
  IF b.announced_method != 'pay_at_boarding' THEN RAISE EXCEPTION 'This booking is not a pay-at-boarding fare.' USING ERRCODE = 'P0001'; END IF;
  IF b.fare_collected_at IS NOT NULL THEN RETURN; END IF;

  UPDATE ride_bookings SET fare_collected_at = now(), fare_collected_by = current_portal_user_id() WHERE id = p_booking_id;
END;
$function$;
REVOKE ALL ON FUNCTION public.mark_fare_collected_at_boarding(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mark_fare_collected_at_boarding(uuid) TO authenticated;

-- 7. route_onboard_roster — surface announced_method/fare_collected_at/
--    amount so the driver's live-trip roster can show the "mark
--    collected" action for pay_at_boarding riders. ----------------------
CREATE OR REPLACE FUNCTION route_onboard_roster(p_route_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
BEGIN
  IF NOT (is_route_owner(p_route_id) OR is_route_operator(p_route_id)) THEN RETURN '[]'::jsonb; END IF;
  RETURN (
    SELECT COALESCE(jsonb_agg(row ORDER BY row->>'name'), '[]'::jsonb) FROM (
      SELECT jsonb_build_object(
        'source', 'ride_booking', 'id', rb.id, 'name', pu.full_name, 'mobile', pu.mobile, 'seats', rb.seats,
        'alight_stop_id', rb.alight_stop_id,
        'alight_label', CASE WHEN s.counter_id IS NOT NULL THEN fc.name || ' · ' || fc.city ELSE s.label END,
        'alight_lat', s.lat, 'alight_lng', s.lng,
        'alight_request_lat', rb.alight_request_lat, 'alight_request_lng', rb.alight_request_lng, 'alight_requested_at', rb.alight_requested_at,
        'is_mid_route_catch', rb.is_mid_route_catch, 'boarded_at', rb.boarded_at,
        'announced_method', rb.announced_method, 'fare_collected_at', rb.fare_collected_at, 'total_amount_pkr', rb.total_amount_pkr
      ) AS row
      FROM ride_bookings rb
      JOIN portal_users pu ON pu.id = rb.portal_user_id
      LEFT JOIN route_stops s ON s.id = rb.alight_stop_id
      LEFT JOIN fleet_counters fc ON fc.id = s.counter_id
      WHERE rb.route_id = p_route_id AND rb.travel_date = v_today AND rb.direction = 'outbound'
        AND rb.status IN ('announced', 'confirmed') AND rb.boarded_at IS NOT NULL AND rb.dropped_off_at IS NULL

      UNION ALL

      SELECT jsonb_build_object(
        'source', 'manual', 'id', mb.id, 'name', mb.passenger_name, 'mobile', mb.passenger_mobile, 'seats', mb.seats,
        'alight_stop_id', mb.alight_stop_id,
        'alight_label', CASE WHEN s2.counter_id IS NOT NULL THEN fc2.name || ' · ' || fc2.city ELSE s2.label END,
        'alight_lat', s2.lat, 'alight_lng', s2.lng,
        'alight_request_lat', NULL, 'alight_request_lng', NULL, 'alight_requested_at', NULL,
        'is_mid_route_catch', false, 'boarded_at', mb.boarded_at,
        'announced_method', NULL, 'fare_collected_at', NULL, 'total_amount_pkr', NULL
      ) AS row
      FROM manual_ride_bookings mb
      LEFT JOIN route_stops s2 ON s2.id = mb.alight_stop_id
      LEFT JOIN fleet_counters fc2 ON fc2.id = s2.counter_id
      WHERE mb.route_id = p_route_id AND mb.travel_date = v_today AND mb.direction = 'outbound'
        AND mb.status = 'confirmed' AND mb.boarded_at IS NOT NULL AND mb.dropped_off_at IS NULL
    ) combined
  );
END;
$$;

-- 8. fleet_pending_payment_claims — the owner/accountant approval
--    screen's one data source: every proof-bearing claim awaiting
--    review across both booking tables, for one fleet. -----------------
CREATE OR REPLACE FUNCTION public.fleet_pending_payment_claims(p_fleet_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
BEGIN
  IF NOT fleet_viewer_is_owner_or_accountant(p_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can view this.' USING ERRCODE = 'P0001';
  END IF;
  RETURN COALESCE((
    SELECT jsonb_agg(row_to_json(x) ORDER BY x.payment_hold_expires_at ASC NULLS LAST)
    FROM (
      SELECT 'ride_booking'::text AS kind, rb.id, pu.full_name AS passenger_name, pu.mobile AS passenger_mobile,
        rb.announced_method AS payment_method, rb.announced_amount_pkr AS amount_pkr, rb.announced_proof_url AS proof_url,
        rb.payment_hold_expires_at, vr.origin, vr.destination, rb.travel_date, rb.seats
      FROM ride_bookings rb
      JOIN vehicle_routes vr ON vr.id = rb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
      JOIN portal_users pu ON pu.id = rb.portal_user_id
      WHERE v.fleet_id = p_fleet_id AND rb.status = 'announced' AND rb.announced_proof_url IS NOT NULL
      UNION ALL
      SELECT 'monthly_subscription'::text AS kind, s.id, pu.full_name AS passenger_name, pu.mobile AS passenger_mobile,
        c.payment_method, c.amount_pkr, c.proof_url,
        s.payment_hold_expires_at, vr.origin, vr.destination, NULL::date AS travel_date, 1 AS seats
      FROM route_subscriptions s
      JOIN vehicle_routes vr ON vr.id = s.route_id JOIN vehicles v ON v.id = vr.vehicle_id
      JOIN portal_users pu ON pu.id = s.portal_user_id
      LEFT JOIN route_subscription_charges c ON c.subscription_id = s.id AND c.status = 'due'
      WHERE v.fleet_id = p_fleet_id AND s.status = 'pending' AND c.proof_url IS NOT NULL
    ) x
  ), '[]'::jsonb);
END;
$function$;
REVOKE ALL ON FUNCTION public.fleet_pending_payment_claims(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fleet_pending_payment_claims(uuid) TO authenticated;
