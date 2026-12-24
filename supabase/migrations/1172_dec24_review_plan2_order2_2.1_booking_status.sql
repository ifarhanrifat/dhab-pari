-- Dec 24 review, Plan 2, order 2, item 2.1 (rider side, still open after
-- order 1's dispatch/overview/departures fix): real case confirmed live
-- against booking ticket #1766577142 -- an unpaid booking (rider never
-- chose a method) showed "awaiting driver confirmation" + a locked QR on
-- the "ticket" sheet, while My Bookings (a fresh re-query) correctly
-- showed "confirmed" + a working QR, for the exact same booking.
--
-- Root cause confirmed in ride_bookings: announced_method was already
-- 'pay_at_boarding' and seat_accepted_at was already set -- the booking
-- really was confirmed the instant it was placed (Dec 23, item 6's own
-- policy: an ordinary advance ticket has no platform escrow, so
-- 'pay_at_boarding' confirms right away). The bug was purely on the
-- frontend: RouteDetailPanel.tsx's submit() hardcoded paymentConfirmed:
-- false on the ticket sheet it opens immediately after booking, instead
-- of reading the real status the RPC had just returned (fixed in this
-- same commit, not in this migration). "My Bookings" showed the truth
-- only because it re-queries ride_bookings fresh.
--
-- Found a second, real instance of the same category of bug while
-- fixing this: book_standalone_return_seat (the standalone return-leg
-- booking RPC behind OwnReturnLegSheet.tsx) was never updated when
-- place_ride_booking got the Dec 23 "pay_at_boarding confirms instantly"
-- policy -- it still always inserts status='announced' with no
-- seat_accepted_at at all, and its own rider notification still says
-- "Pay the driver directly to confirm this seat... another paying rider
-- could take it" (the literal old wording 2.4 also flags). This brings
-- it in line with place_ride_booking's current policy and wording.
--
-- No parameter list changes on book_standalone_return_seat, so no DROP
-- FUNCTION is needed before this CREATE OR REPLACE.

CREATE OR REPLACE FUNCTION public.book_standalone_return_seat(p_route_id uuid, p_travel_date date, p_board_stop_id uuid DEFAULT NULL::uuid, p_method character varying DEFAULT 'cash'::character varying, p_proof_url text DEFAULT NULL::text, p_seat_number integer DEFAULT NULL::integer, p_passenger_name character varying DEFAULT NULL::character varying, p_passenger_mobile character varying DEFAULT NULL::character varying, p_trip_group_id uuid DEFAULT NULL::uuid)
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
  v_stop route_stops%ROWTYPE;
  v_available int;
  v_forward_fraction numeric;
  v_total decimal;
  v_booking_id uuid;
  v_ticket_no varchar;
  v_commission_pct decimal;
  v_expected_commission decimal;
  v_stop_label text;
  v_weekday int;
  v_lo int; v_hi int;
  v_board_city varchar; v_origin_city varchar;
  v_status varchar;
  v_seat_accepted_at timestamptz;
  v_hold_expires_at timestamptz;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id AND is_active;
  IF NOT FOUND OR NOT v_route.is_two_way THEN RAISE EXCEPTION 'This route does not run a separate return leg.' USING ERRCODE = 'P0001'; END IF;
  IF p_travel_date < (now() AT TIME ZONE 'Asia/Karachi')::date THEN RAISE EXCEPTION 'Pick a date in the future.' USING ERRCODE = 'P0001'; END IF;
  IF v_route.one_off_date IS NOT NULL AND p_travel_date != v_route.one_off_date THEN
    RAISE EXCEPTION 'This ride only runs once, on %.', to_char(v_route.one_off_date, 'DD Mon YYYY') USING ERRCODE = 'P0001';
  END IF;

  v_weekday := extract(dow FROM p_travel_date)::int;
  IF NOT (v_weekday = ANY(COALESCE(v_route.return_days_of_week, v_route.days_of_week))) THEN
    RAISE EXCEPTION 'The return leg does not run on that day.' USING ERRCODE = 'P0001';
  END IF;

  IF p_travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date THEN
    IF v_route.return_departure_time IS NULL THEN
      RAISE EXCEPTION 'This route has no fixed return time on file for today — contact the driver directly, or pick a different date.' USING ERRCODE = 'P0001';
    ELSIF now() > ((p_travel_date + v_route.return_departure_time) AT TIME ZONE 'Asia/Karachi') THEN
      RAISE EXCEPTION 'Today''s return departure at % has already passed — pick a different date, or contact the driver directly.',
        to_char(v_route.return_departure_time, 'HH12:MI AM') USING ERRCODE = 'P0001';
    END IF;
  END IF;

  IF p_board_stop_id IS NOT NULL THEN
    SELECT * INTO v_stop FROM route_stops WHERE id = p_board_stop_id AND route_id = p_route_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real stop on this route.' USING ERRCODE = 'P0001'; END IF;
    v_forward_fraction := 1 - route_fraction_remaining(p_route_id, v_stop.lat, v_stop.lng);
    v_stop_label := v_stop.label;
  ELSE
    v_forward_fraction := 1;
    v_stop_label := v_route.destination;
  END IF;

  v_available := return_seats_available(p_route_id, p_travel_date);
  IF v_available <= 0 THEN RAISE EXCEPTION 'No seats are free on the return leg for that date.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  SELECT vc.vehicle_kind INTO v_vehicle_kind FROM vehicle_categories vc WHERE vc.id = v_vehicle.category_id;
  IF v_vehicle_kind = 'van' THEN
    IF p_seat_number IS NULL OR p_seat_number < 1 OR p_seat_number > route_effective_seats_for_date(p_route_id, p_travel_date) THEN
      RAISE EXCEPTION 'Pick a real seat on this vehicle.' USING ERRCODE = 'P0001';
    END IF;
  ELSIF p_seat_number IS NOT NULL THEN
    RAISE EXCEPTION 'This vehicle doesn''t use seat numbers.' USING ERRCODE = 'P0001';
  END IF;

  IF v_route.fare_mode = 'terminal_zone' THEN
    IF p_board_stop_id IS NOT NULL THEN
      SELECT fc.city INTO v_board_city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.id = p_board_stop_id;
    ELSE
      SELECT fc.city INTO v_board_city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.route_id = p_route_id ORDER BY rs.stop_order DESC LIMIT 1;
    END IF;
    SELECT fc.city INTO v_origin_city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.route_id = p_route_id ORDER BY rs.stop_order ASC LIMIT 1;
    v_total := route_zone_fare_by_city(p_route_id, v_board_city, v_origin_city);
  ELSE
    v_total := round(coalesce(v_route.fare_per_seat_pkr, 0) * v_forward_fraction);
  END IF;

  IF v_vehicle.commission_mode != 'monthly_lumpsum' THEN
    IF NOT v_vehicle.is_active THEN
      RAISE EXCEPTION 'This vehicle is temporarily unable to take new bookings.' USING ERRCODE = 'P0001';
    END IF;
    v_commission_pct := vehicle_commission_pct(v_vehicle.vehicle_type, v_route.classification);
    v_expected_commission := round(v_total * v_commission_pct / 100, 2);
    IF seller_account_balance(ensure_vehicle_account(v_vehicle.id)) < v_expected_commission THEN
      RAISE EXCEPTION 'This vehicle''s wallet balance is too low to cover this booking''s commission — the driver needs to top up first.' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  v_ticket_no := generate_ticket_no();

  -- 2.1, Dec 24 review: same policy place_ride_booking already applies
  -- to an ordinary advance ticket (Dec 23, item 6) -- no platform
  -- escrow, so it confirms the instant it's placed, instead of sitting
  -- 'announced' forever waiting on a tap nobody has a real reason to
  -- withhold. p_proof_url stays as the one path that still waits (kept
  -- for parity, even though no caller currently uses it).
  IF p_proof_url IS NOT NULL THEN
    v_status := 'announced'; v_seat_accepted_at := NULL;
    v_hold_expires_at := GREATEST(now() + interval '10 minutes', LEAST(
      now() + interval '2 hours',
      COALESCE((p_travel_date + v_route.return_departure_time) AT TIME ZONE 'Asia/Karachi' - interval '3 hours', now() + interval '2 hours')
    ));
  ELSE
    v_status := 'confirmed'; v_seat_accepted_at := now(); v_hold_expires_at := NULL;
  END IF;

  INSERT INTO ride_bookings (route_id, portal_user_id, travel_date, seats, total_amount_pkr, status, announced_amount_pkr, announced_method, announced_proof_url, announced_at, direction, ticket_no, passenger_name, passenger_mobile, trip_group_id, seat_accepted_at, payment_hold_expires_at)
  VALUES (p_route_id, v_portal_user_id, p_travel_date, 1, v_total, v_status, v_total, p_method, p_proof_url, now(), 'return', v_ticket_no, nullif(trim(p_passenger_name), ''), nullif(trim(p_passenger_mobile), ''), p_trip_group_id, v_seat_accepted_at, v_hold_expires_at)
  RETURNING id INTO v_booking_id;

  IF p_seat_number IS NOT NULL THEN
    v_lo := -1;
    v_hi := seat_stop_order(p_board_stop_id, 2000000000);
    PERFORM assert_seat_segment_free(p_route_id, p_travel_date, 'return', p_seat_number, v_lo, v_hi);
    INSERT INTO ride_booking_seat_numbers (ride_booking_id, route_id, travel_date, direction, seat_number, board_order, alight_order)
    VALUES (v_booking_id, p_route_id, p_travel_date, 'return', p_seat_number, v_lo, v_hi);
  END IF;

  IF v_vehicle.portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (v_vehicle.portal_user_id,
      CASE WHEN v_status = 'confirmed' THEN 'route_seat_booked_pay_at_boarding' ELSE 'route_seat_booked' END,
      CASE WHEN v_status = 'confirmed' THEN 'New one-way return seat booked — pay at boarding' ELSE 'New one-way return seat booked — confirm once paid' END,
      '1 seat from ' || v_stop_label || ' on ' || to_char(p_travel_date, 'DD Mon') || ' — Rs ' || round(v_total) || '.'
        || CASE WHEN v_status = 'confirmed' THEN ' They''ll pay at boarding — mark it collected once you have the fare.' ELSE '' END,
      '/portal/my-vehicle/routes');
  END IF;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (v_portal_user_id,
    CASE WHEN v_status = 'confirmed' THEN 'ride_booking_confirmed' ELSE 'ride_booking_pending' END,
    CASE WHEN v_status = 'confirmed' THEN 'Seat confirmed — pay at boarding' ELSE 'Seat booked — not confirmed yet' END,
    CASE WHEN v_status = 'confirmed' THEN 'Your seat is confirmed. Pay the fare when you board — live map, chat and boarding are already open.'
      ELSE 'Your transfer is awaiting the owner or accountant''s approval — usually within 2 hours, and always before 3 hours ahead of departure. You''ll be notified either way.' END,
    '/portal/marketplace/trips');

  RETURN jsonb_build_object('booking_id', v_booking_id, 'total', v_total, 'ticket_no', v_ticket_no, 'status', v_status);
END;
$function$;
