-- Dec 24 review, Plan 4, item 4.7: "when the operator cancels, and
-- after the trip."
--
-- Operator cancels (mark_route_not_run, 1170): riders already got a
-- clear "cancel without penalty" notice. The real gap is that
-- cancelling was the ONLY option offered -- there was no way to just
-- move to the next departure instead, even though the fleet side has
-- had exactly that mechanism (reassign_ride_booking_to_route, 960)
-- for staff to use on a rider's behalf. move_not_run_booking_to_next_date
-- below is that same idea, self-service, for a booking the OPERATOR
-- (not the rider) caused to need moving.
--
-- After the trip: submit_rating/RateAndReport (497/650) already cover
-- every other booking kind (dispatch, hourly, rental, shadi, parcel,
-- city-purchase, equipment, ride-hailing trip_booking) -- ride_booking
-- was already a supported ref_type in submit_rating, just gated on
-- the wrong condition (status = 'confirmed', true the instant a
-- pay-at-boarding seat is booked, not after the trip actually
-- happens). Fixed below to gate on dropped_off_at instead. The
-- client-side wiring (RateAndReport never actually appeared on
-- RideTicketSheet) is the app-side half of this same fix.

CREATE OR REPLACE FUNCTION public.submit_rating(p_ref_type character varying, p_ref_id uuid, p_stars integer, p_comment text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_customer_portal_user_id uuid; v_provider_type varchar; v_provider_id uuid; v_terminal boolean := false;
  v_rater_type varchar; v_rater_id uuid; v_target_type varchar; v_target_id uuid; v_id uuid;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  IF p_stars IS NULL OR p_stars < 1 OR p_stars > 5 THEN RAISE EXCEPTION 'Pick 1 to 5 stars.' USING ERRCODE = 'P0001'; END IF;

  IF p_ref_type = 'dispatch_call' THEN
    SELECT initiator_portal_user_id, accepted_vehicle_id, (status = 'completed') INTO v_customer_portal_user_id, v_provider_id, v_terminal FROM dispatch_calls WHERE id = p_ref_id;
    v_provider_type := 'vehicle';
  ELSIF p_ref_type = 'city_purchase_request' THEN
    SELECT initiator_portal_user_id, accepted_vehicle_id, (status = 'completed') INTO v_customer_portal_user_id, v_provider_id, v_terminal FROM city_purchase_requests WHERE id = p_ref_id;
    v_provider_type := 'vehicle';
  ELSIF p_ref_type = 'shop_order' THEN
    SELECT portal_user_id, shop_id, (fulfillment_status = 'delivered') INTO v_customer_portal_user_id, v_provider_id, v_terminal FROM shop_orders WHERE id = p_ref_id;
    v_provider_type := 'shop';
  ELSIF p_ref_type = 'ride_booking' THEN
    -- 4.7, Dec 24 review: this used to gate on status = 'confirmed',
    -- which is true the instant an ordinary pay-at-boarding seat is
    -- booked (place_ride_booking, 4.6) -- a rider could rate their
    -- trip before it had even happened. dropped_off_at (set by
    -- end_route_run marking this rider off) is the real "it's over"
    -- signal.
    SELECT rb.portal_user_id, vr.vehicle_id, (rb.dropped_off_at IS NOT NULL)
      INTO v_customer_portal_user_id, v_provider_id, v_terminal
      FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id WHERE rb.id = p_ref_id;
    v_provider_type := 'vehicle';
  ELSIF p_ref_type = 'trip_booking' THEN
    SELECT portal_user_id, vehicle_id, (status = 'completed') INTO v_customer_portal_user_id, v_provider_id, v_terminal FROM vehicle_trip_bookings WHERE id = p_ref_id;
    v_provider_type := 'vehicle';
  ELSIF p_ref_type = 'hourly_booking' THEN
    SELECT portal_user_id, vehicle_id, (status = 'completed') INTO v_customer_portal_user_id, v_provider_id, v_terminal FROM hourly_bookings WHERE id = p_ref_id;
    v_provider_type := 'vehicle';
  ELSIF p_ref_type = 'equipment_booking' THEN
    SELECT portal_user_id, vehicle_id, (status = 'completed') INTO v_customer_portal_user_id, v_provider_id, v_terminal FROM equipment_bookings WHERE id = p_ref_id;
    v_provider_type := 'vehicle';
  ELSIF p_ref_type = 'rental_booking' THEN
    SELECT portal_user_id, vehicle_id, (status = 'completed') INTO v_customer_portal_user_id, v_provider_id, v_terminal FROM rental_bookings WHERE id = p_ref_id;
    v_provider_type := 'vehicle';
  ELSIF p_ref_type = 'shadi_vehicle_request' THEN
    SELECT e.portal_user_id, r.vehicle_id,
      (r.status = 'accepted' AND e.status = 'confirmed' AND e.event_date < (now() AT TIME ZONE 'Asia/Karachi')::date)
      INTO v_customer_portal_user_id, v_provider_id, v_terminal
      FROM shadi_vehicle_requests r JOIN shadi_events e ON e.id = r.event_id WHERE r.id = p_ref_id;
    v_provider_type := 'vehicle';
  ELSE
    RAISE EXCEPTION 'This can''t be rated.' USING ERRCODE = 'P0001';
  END IF;

  IF v_customer_portal_user_id IS NULL THEN RAISE EXCEPTION 'Not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT v_terminal THEN RAISE EXCEPTION 'This can only be rated once it''s finished.' USING ERRCODE = 'P0001'; END IF;

  IF v_portal_user_id = v_customer_portal_user_id THEN
    v_rater_type := 'portal_user'; v_rater_id := v_portal_user_id;
    v_target_type := v_provider_type; v_target_id := v_provider_id;
  ELSIF v_provider_type = 'vehicle' AND EXISTS (SELECT 1 FROM vehicles WHERE id = v_provider_id AND portal_user_id = v_portal_user_id) THEN
    v_rater_type := 'vehicle'; v_rater_id := v_provider_id;
    v_target_type := 'portal_user'; v_target_id := v_customer_portal_user_id;
  ELSIF v_provider_type = 'shop' AND user_manages_shop(v_provider_id) THEN
    v_rater_type := 'shop'; v_rater_id := v_provider_id;
    v_target_type := 'portal_user'; v_target_id := v_customer_portal_user_id;
  ELSE
    RAISE EXCEPTION 'You are not part of this.' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO ratings (ref_type, ref_id, rater_party_type, rater_party_id, target_party_type, target_party_id, stars, comment)
  VALUES (p_ref_type, p_ref_id, v_rater_type, v_rater_id, v_target_type, v_target_id, p_stars, NULLIF(p_comment, ''))
  ON CONFLICT (ref_type, ref_id, rater_party_type, rater_party_id) DO UPDATE SET stars = excluded.stars, comment = excluded.comment
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

-- Surfaces not_run on the rider's own ticket the same way delay info
-- already does, so the client can offer the cancel-or-move choice
-- right there instead of only in a one-time notification.
CREATE OR REPLACE FUNCTION public.my_route_booking_delays()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'route_id', rb.route_id, 'travel_date', rb.travel_date, 'direction', rb.direction,
    'delay_minutes', d.delay_minutes, 'delay_note', d.note, 'auto_detected', d.auto_detected,
    'pre_departure', d.pre_departure, 'not_run', d.not_run, 'not_run_reason', d.not_run_reason
  )), '[]'::jsonb)
  FROM ride_bookings rb JOIN route_day_delays d
    ON d.route_id = rb.route_id AND d.travel_date = rb.travel_date AND d.direction = rb.direction
  WHERE rb.portal_user_id = current_portal_user_id() AND rb.status IN ('announced', 'confirmed');
$function$;

-- Rider self-service version of reassign_ride_booking_to_route (960),
-- for the specific case the operator caused: this booking's own leg
-- was marked not_run. Finds the next date this same route actually
-- runs (skipping any date that's also not_run, or doesn't have room),
-- moves the booking there at the same price, and closes the old one
-- -- exactly the same reassigned_to/from_booking_id link 960 already
-- uses for the fleet-initiated version.
CREATE OR REPLACE FUNCTION public.move_not_run_booking_to_next_date(p_booking_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  b ride_bookings%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
  v_not_run boolean;
  v_new_date date; v_weekday int; v_found boolean := false; v_i int;
  v_available int;
  v_new_booking_id uuid; v_new_ticket_no varchar;
  v_seat_rows int[];
  v_sn int; v_lo int; v_hi int;
  v_new_hold_expires_at timestamptz;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id AND portal_user_id = current_portal_user_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'That is not your booking.' USING ERRCODE = 'P0001'; END IF;
  IF b.status NOT IN ('announced', 'confirmed') THEN RAISE EXCEPTION 'This booking can no longer be moved.' USING ERRCODE = 'P0001'; END IF;
  IF b.boarded_at IS NOT NULL OR b.dropped_off_at IS NOT NULL THEN RAISE EXCEPTION 'You have already boarded this trip.' USING ERRCODE = 'P0001'; END IF;
  IF b.route_id IS NULL THEN RAISE EXCEPTION 'This booking has no route.' USING ERRCODE = 'P0001'; END IF;

  SELECT not_run INTO v_not_run FROM route_day_delays WHERE route_id = b.route_id AND travel_date = b.travel_date AND direction = b.direction;
  IF NOT COALESCE(v_not_run, false) THEN RAISE EXCEPTION 'This trip was not cancelled by the operator.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v_route FROM vehicle_routes WHERE id = b.route_id;
  IF NOT FOUND OR NOT v_route.is_active THEN RAISE EXCEPTION 'This route is no longer active — cancel for a refund instead.' USING ERRCODE = 'P0001'; END IF;
  IF v_route.one_off_date IS NOT NULL THEN
    RAISE EXCEPTION 'This was a one-time trip with no next departure — cancel it for a refund instead.' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  FOR v_i IN 1..14 LOOP
    v_new_date := b.travel_date + v_i;
    v_weekday := extract(dow FROM v_new_date)::int;
    IF NOT (v_weekday = ANY(v_route.days_of_week)) THEN CONTINUE; END IF;
    IF EXISTS (SELECT 1 FROM route_day_delays WHERE route_id = b.route_id AND travel_date = v_new_date AND direction = b.direction AND not_run) THEN CONTINUE; END IF;
    v_available := route_seats_available(b.route_id, v_new_date);
    IF v_available < b.seats THEN CONTINUE; END IF;
    v_found := true;
    EXIT;
  END LOOP;
  IF NOT v_found THEN RAISE EXCEPTION 'No seats are available on the next few departures — cancel for a refund instead.' USING ERRCODE = 'P0001'; END IF;

  -- Carries the exact same seat numbers across on a seat-numbered
  -- (van-kind) vehicle; assert_seat_segment_free raises its own clear
  -- message if any of them are already taken on the new date.
  SELECT array_agg(seat_number ORDER BY seat_number) INTO v_seat_rows FROM ride_booking_seat_numbers WHERE ride_booking_id = b.id;
  IF v_seat_rows IS NOT NULL THEN
    v_lo := seat_stop_order(b.board_stop_id, -1);
    v_hi := seat_stop_order(b.alight_stop_id, 2000000000);
    FOREACH v_sn IN ARRAY v_seat_rows LOOP
      PERFORM assert_seat_segment_free(b.route_id, v_new_date, b.direction, v_sn, v_lo, v_hi);
    END LOOP;
  END IF;

  v_new_ticket_no := generate_ticket_no();
  v_new_hold_expires_at := CASE WHEN b.payment_hold_expires_at IS NOT NULL THEN
    GREATEST(now() + interval '10 minutes', LEAST(now() + interval '2 hours',
      COALESCE((v_new_date + v_route.departure_time) AT TIME ZONE 'Asia/Karachi' - interval '3 hours', now() + interval '2 hours')))
    ELSE NULL END;

  INSERT INTO ride_bookings (route_id, portal_user_id, travel_date, direction, seats, total_amount_pkr, status, announced_amount_pkr, announced_method, announced_proof_url, announced_at, board_stop_id, alight_stop_id, ticket_no, passenger_name, passenger_mobile, seat_accepted_at, payment_hold_expires_at, confirmed_at, seat_type, reassigned_from_booking_id)
  VALUES (b.route_id, b.portal_user_id, v_new_date, b.direction, b.seats, b.total_amount_pkr, b.status, b.announced_amount_pkr, b.announced_method, b.announced_proof_url, now(), b.board_stop_id, b.alight_stop_id, v_new_ticket_no, b.passenger_name, b.passenger_mobile,
    CASE WHEN b.status = 'confirmed' THEN now() ELSE NULL END, v_new_hold_expires_at,
    CASE WHEN b.status = 'confirmed' THEN now() ELSE NULL END, b.seat_type, b.id)
  RETURNING id INTO v_new_booking_id;

  IF v_seat_rows IS NOT NULL THEN
    FOREACH v_sn IN ARRAY v_seat_rows LOOP
      INSERT INTO ride_booking_seat_numbers (ride_booking_id, route_id, travel_date, direction, seat_number, board_order, alight_order)
      VALUES (v_new_booking_id, b.route_id, v_new_date, b.direction, v_sn, v_lo, v_hi);
    END LOOP;
  END IF;

  UPDATE ride_bookings SET status = 'rejected', rejected_reason = 'Moved to the next departure after the operator cancelled this trip.', reassigned_to_booking_id = v_new_booking_id WHERE id = b.id;

  IF v_vehicle.portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_vehicle.portal_user_id, 'ride_booking_moved_to_next_date', 'A rider moved their cancelled seat to the next departure', 'ایک مسافر نے اپنی منسوخ شدہ نشست اگلے سفر پر منتقل کی',
      b.seats || ' seat(s) on ' || v_route.origin || ' → ' || v_route.destination || ' moved from ' || to_char(b.travel_date, 'DD Mon') || ' to ' || to_char(v_new_date, 'DD Mon') || '. Ticket ' || v_new_ticket_no || '.',
      b.seats || ' نشست(یں) ' || COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' ' || to_char(b.travel_date, 'DD Mon') || ' سے ' || to_char(v_new_date, 'DD Mon') || ' پر منتقل ہوئیں۔ ٹکٹ ' || v_new_ticket_no || '۔',
      '/portal/fleet/bookings?route=' || b.route_id);
  END IF;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (b.portal_user_id, 'ride_booking_moved_to_next_date', 'Your seat has been moved',
    'Your seat for ' || to_char(b.travel_date, 'DD Mon') || ' has been moved to ' || to_char(v_new_date, 'DD Mon') || ' at no extra cost. Ticket ' || v_new_ticket_no || '.',
    '/portal/marketplace/trips');

  RETURN jsonb_build_object('new_booking_id', v_new_booking_id, 'new_travel_date', v_new_date, 'ticket_no', v_new_ticket_no, 'status', b.status);
END;
$function$;

-- Tells riders affected by a cancelled trip about BOTH real options
-- now, not just "cancel" -- the move RPC above is what "move it" means.
CREATE OR REPLACE FUNCTION public.mark_route_not_run(p_route_id uuid, p_travel_date date, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_route vehicle_routes%ROWTYPE; v_reason text;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_administer_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'Only a fleet manager or the owner can mark a trip as not run.' USING ERRCODE = 'P0001'; END IF;
  v_reason := nullif(trim(coalesce(p_reason, '')), '');
  IF v_reason IS NULL THEN RAISE EXCEPTION 'Enter a reason.' USING ERRCODE = 'P0001'; END IF;

  -- Real bug found live while testing this migration: GREATEST(0, ...)
  -- can legitimately be exactly 0 when a fleet marks a FUTURE trip as
  -- not run (ahead of its own departure_time) -- but delay_minutes has
  -- a strict > 0 check constraint, so that insert failed outright.
  -- GREATEST(1, ...) keeps the same "how late was this call" value for
  -- an already-missed departure and just floors a not-yet-due one at 1.
  INSERT INTO route_day_delays (route_id, travel_date, direction, delay_minutes, marked_by, auto_detected, not_run, not_run_reason)
  VALUES (p_route_id, p_travel_date, 'outbound',
    GREATEST(1, round(extract(epoch FROM (now() - ((p_travel_date + v_route.departure_time) AT TIME ZONE 'Asia/Karachi'))) / 60))::int,
    current_portal_user_id(), false, true, v_reason)
  ON CONFLICT (route_id, travel_date, direction) DO UPDATE SET
    not_run = true, not_run_reason = v_reason, marked_by = current_portal_user_id(), marked_at = now(), auto_detected = false;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
  SELECT DISTINCT rb.portal_user_id, 'route_not_run', 'Trip did not run', 'سفر نہیں ہوا',
    v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(p_travel_date, 'DD Mon') || ' did not run — ' || v_reason
      || '. From your ticket, you can cancel for a full refund with no late-cancellation penalty, or move this booking to the next departure at no extra cost.',
    COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' کا ' || to_char(p_travel_date, 'DD Mon')
      || ' کا سفر نہیں ہوا — ' || v_reason || '۔ آپ اپنے ٹکٹ سے بغیر کسی تاخیری جرمانے کے مکمل رقم کی واپسی کے ساتھ منسوخ کر سکتے ہیں، یا بغیر اضافی لاگت کے اگلے سفر پر منتقل کر سکتے ہیں۔',
    '/portal/marketplace/route/' || p_route_id
  FROM ride_bookings rb WHERE rb.route_id = p_route_id AND rb.travel_date = p_travel_date AND rb.direction = 'outbound'
    AND rb.status IN ('announced', 'confirmed');
END;
$function$;
