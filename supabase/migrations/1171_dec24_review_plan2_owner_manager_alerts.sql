-- Dec 24 review, Plan 2, item 2.6: owner and fleet-manager Urdu alerts.
-- Builds on 1167's dedup/Urdu work. Real gaps found live:
--
-- 1. place_ride_booking's existing "new seat booked" alert only ever
--    reached the vehicle's own keeper (vehicles.portal_user_id), in
--    English only. A fleet manager watching several vehicles they
--    don't personally own never heard about a booking at all.
-- 2. cancel_ride_booking's "a rider cancelled" alert had the same two
--    gaps (keeper-only, English-only).
-- 3. submit_booking_payment_proof's "payment proof received" alert
--    went to the vehicle keeper, who may not even be who can approve a
--    bank/Easypaisa transfer claim -- fleet_pending_payment_claims
--    gates that to the fleet owner or an accountant specifically.
-- 4. run_ghost_departure_sweep's owner-facing route_ghost_departure
--    alert (Urdu added in 1167) fires exactly once, the moment a route
--    first goes overdue past the grace window, and never again -- a
--    route that goes on to be hours late gives no further signal and
--    no accurate "how late is it now."
-- 5. run_ghost_departure_sweep's new not_run auto-promotion (1170)
--    only notified riders, never fleet ops -- nobody initiated that
--    promotion, so fleet ops is the one audience that actually needs
--    telling.
-- 6. No GPS-offline signal existed for fleet ops at all. Reuses the
--    same route_live_locations freshness check run_route_proximity_
--    alerts already does for riders' "bus approaching" pings.
--
-- fleet_ops_recipients/fleet_payment_recipients below de-duplicate a
-- UNION pattern that was already being hand-rolled inline in
-- run_ghost_departure_sweep -- same membership, just reusable. No
-- parameter list changes on any existing function, so no DROP FUNCTION
-- is needed before these CREATE OR REPLACE statements.

CREATE OR REPLACE FUNCTION public.fleet_ops_recipients(p_route_id uuid)
 RETURNS TABLE(portal_user_id uuid)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT v.portal_user_id FROM vehicle_routes vr JOIN vehicles v ON v.id = vr.vehicle_id
  WHERE vr.id = p_route_id AND v.portal_user_id IS NOT NULL
  UNION
  SELECT fs.portal_user_id FROM fleet_staff fs
  JOIN vehicle_routes vr ON vr.id = p_route_id
  JOIN vehicles v ON v.id = vr.vehicle_id
  WHERE fs.fleet_id = v.fleet_id
    AND fs.role NOT IN ('driver', 'accountant')
    AND (fs.counter_id IS NULL OR fs.counter_id = route_origin_counter_id(p_route_id));
$function$;

CREATE OR REPLACE FUNCTION public.fleet_payment_recipients(p_vehicle_id uuid)
 RETURNS TABLE(portal_user_id uuid)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT v.portal_user_id FROM vehicles v WHERE v.id = p_vehicle_id AND v.portal_user_id IS NOT NULL
  UNION
  SELECT f.owning_portal_user_id FROM vehicles v JOIN fleets f ON f.id = v.fleet_id WHERE v.id = p_vehicle_id
  UNION
  SELECT fs.portal_user_id FROM fleet_staff fs JOIN vehicles v ON v.fleet_id = fs.fleet_id
  WHERE v.id = p_vehicle_id AND fs.role = 'accountant';
$function$;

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
  v_not_run_reason text;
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

  -- 2.5, Dec 24 review: a route marked not_run stays blocked for the
  -- app booking flow too, catch-rides included (check_catch_feasibility
  -- already requires a genuinely open run, so this is mostly belt-and-
  -- suspenders there, but it's the only guard for a plain booking).
  SELECT not_run_reason INTO v_not_run_reason FROM route_day_delays
    WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = 'outbound' AND not_run;
  IF FOUND THEN
    RAISE EXCEPTION 'This departure did not run — %', COALESCE(v_not_run_reason, 'no reason given') USING ERRCODE = 'P0001';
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
    IF p_trip_group_id IS NOT NULL AND EXISTS (
      SELECT 1 FROM ride_bookings rb2
      JOIN vehicle_routes vr2 ON vr2.id = rb2.route_id
      WHERE rb2.trip_group_id = p_trip_group_id AND rb2.portal_user_id = v_portal_user_id AND rb2.route_id != p_route_id
        AND rb2.announced_at >= now() - interval '30 minutes' AND rb2.status NOT IN ('cancelled', 'rejected')
        AND lower(trim(vr2.origin)) = lower(trim(v_route.destination)) AND lower(trim(vr2.destination)) = lower(trim(v_route.origin))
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
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_vehicle.portal_user_id,
      CASE WHEN v_is_catch THEN 'route_catch_request' WHEN v_status = 'confirmed' THEN 'route_seat_booked_pay_at_boarding' ELSE 'route_seat_booked' END,
      CASE WHEN v_is_catch THEN 'Someone is trying to catch your ride' WHEN v_status = 'confirmed' THEN 'New seat booked — pay at boarding' ELSE 'New seat booked — confirm once paid' END,
      CASE WHEN v_is_catch THEN 'کوئی آپ کا سفر پکڑنا چاہتا ہے' WHEN v_status = 'confirmed' THEN 'نئی نشست بک ہوئی — سوار ہوتے وقت ادائیگی' ELSE 'نئی نشست بک ہوئی — تصدیق کریں' END,
      CASE WHEN v_is_catch THEN p_seats || ' seat(s) requested near your current position — view their live location before accepting.'
        WHEN v_status = 'confirmed' THEN p_seats || ' seat(s) for ' || to_char(p_travel_date, 'DD Mon') || ' — Rs ' || round(v_total) || '. They''ll pay at boarding — mark it collected once you have the fare.'
        ELSE p_seats || ' seat(s) for ' || to_char(p_travel_date, 'DD Mon') || ' — Rs ' || round(v_total) || '. Confirm their seat once they''ve paid you directly, to add them to your ride group.' END,
      CASE WHEN v_is_catch THEN p_seats || ' نشست(یں) آپ کی موجودہ پوزیشن کے قریب درخواست کی گئیں — قبول کرنے سے پہلے ان کی براہ راست لوکیشن دیکھیں۔'
        WHEN v_status = 'confirmed' THEN to_char(p_travel_date, 'DD Mon') || ' کے لیے ' || p_seats || ' نشست(یں) — روپے ' || round(v_total) || '۔ سوار ہوتے وقت ادائیگی ہوگی — رقم ملنے پر وصول شدہ نشان لگائیں۔'
        ELSE to_char(p_travel_date, 'DD Mon') || ' کے لیے ' || p_seats || ' نشست(یں) — روپے ' || round(v_total) || '۔ براہ راست ادائیگی ملنے پر ان کی نشست کی تصدیق کریں تاکہ وہ آپ کے سفری گروپ میں شامل ہو جائیں۔' END,
      '/portal/my-vehicle/routes');
  END IF;

  -- 2.6, Dec 24 review: the alert above is the vehicle keeper's own
  -- action-required one (accept/confirm) -- a fleet manager watching
  -- several vehicles they don't personally own never heard about a new
  -- booking at all. This is a separate, neutral FYI to the rest of
  -- fleet ops, not a duplicate of the keeper's own alert.
  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
  SELECT rec.portal_user_id, 'route_new_booking', 'New booking', 'نئی بکنگ',
    p_seats || ' seat(s) booked on ' || v_route.origin || ' → ' || v_route.destination || ' for ' || to_char(p_travel_date, 'DD Mon') || ' — Rs ' || round(v_total) || '.',
    to_char(p_travel_date, 'DD Mon') || ' کے لیے ' || COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination)
      || ' پر ' || p_seats || ' نشست(یں) بک ہوئیں — روپے ' || round(v_total) || '۔',
    '/portal/fleet/bookings?route=' || p_route_id, v_vehicle.tenant_id
  FROM fleet_ops_recipients(p_route_id) rec
  WHERE rec.portal_user_id IS DISTINCT FROM v_vehicle.portal_user_id;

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

  -- 1.4, 2026-12-24: widened from rider-only to rider-or-fleet-manager --
  -- staff cancelling a confirmed booking used to fall through to the
  -- 100%-refund default below regardless of lateness, bypassing the
  -- owner's own refund tiers entirely.
  IF (v_is_rider OR v_is_fleet_manager) AND NOT v_is_driver AND NOT v_is_admin AND b.status = 'confirmed' AND NOT COALESCE(v_is_ghost, false) THEN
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
    cancellation_reason = COALESCE(trim(p_reason), CASE WHEN v_is_ghost THEN 'Bus never departed' ELSE NULL END), is_late_cancellation = v_late,
    refund_pct = CASE WHEN b.status = 'confirmed' THEN v_refund_pct ELSE NULL END,
    refund_amount_pkr = CASE WHEN b.status = 'confirmed' THEN round(b.total_amount_pkr * v_refund_pct / 100, 2) ELSE NULL END
  WHERE id = p_booking_id;
  DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = p_booking_id;
  DELETE FROM ride_booking_catch_locations WHERE ride_booking_id = p_booking_id;

  IF v_is_rider AND NOT v_is_driver THEN
    -- 2.6, Dec 24 review: was vehicle-keeper-only and English-only --
    -- a fleet manager who doesn't personally own this vehicle never
    -- heard about a cancellation at all.
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
    SELECT rec.portal_user_id, 'ride_booking_cancelled', 'A rider cancelled', 'ایک مسافر نے بکنگ منسوخ کر دی',
      'A seat booking for ' || r.origin || ' → ' || r.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' was cancelled'
        || (CASE WHEN v_is_ghost THEN ' (the route never departed).' WHEN v_late AND v_refund_pct = 0 THEN ' (late — no refund).' WHEN v_late THEN ' (late — ' || round(v_refund_pct) || '% refund).' ELSE '.' END),
      to_char(b.travel_date, 'DD Mon YYYY') || ' کو ' || COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کی ایک نشست کی بکنگ منسوخ کر دی گئی'
        || (CASE WHEN v_is_ghost THEN ' (سفر کبھی روانہ نہیں ہوا)۔' WHEN v_late AND v_refund_pct = 0 THEN ' (تاخیر سے — کوئی واپسی نہیں)۔' WHEN v_late THEN ' (تاخیر سے — ' || round(v_refund_pct) || '% واپسی)۔' ELSE '۔' END),
      '/portal/fleet/bookings?route=' || r.id, v.tenant_id
    FROM fleet_ops_recipients(r.id) rec;
  ELSE
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (b.portal_user_id, 'ride_booking_cancelled', 'Your booking was cancelled',
      'Your seat booking for ' || r.origin || ' → ' || r.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' was cancelled.'
        || COALESCE(' ' || trim(p_reason), ''), '/accounts');
  END IF;

  RETURN jsonb_build_object('status', 'cancelled', 'was_late', v_late, 'refund_pct', v_refund_pct, 'reversed', b.status = 'confirmed' AND v_refund_pct > 0);
END;
$function$;

CREATE OR REPLACE FUNCTION public.submit_booking_payment_proof(p_booking_id uuid, p_method character varying, p_proof_url text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE b ride_bookings%ROWTYPE; r vehicle_routes%ROWTYPE; v vehicles%ROWTYPE;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id AND portal_user_id = current_portal_user_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That is not your booking.' USING ERRCODE = 'P0001'; END IF;
  IF b.status != 'announced' THEN RAISE EXCEPTION 'This booking is no longer waiting for payment.' USING ERRCODE = 'P0001'; END IF;
  IF trim(coalesce(p_proof_url, '')) = '' THEN RAISE EXCEPTION 'Upload your payment screenshot.' USING ERRCODE = 'P0001'; END IF;

  UPDATE ride_bookings SET announced_method = p_method, announced_proof_url = p_proof_url WHERE id = p_booking_id;

  SELECT * INTO r FROM vehicle_routes WHERE id = b.route_id;
  SELECT * INTO v FROM vehicles WHERE id = r.vehicle_id;
  IF v.portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (v.portal_user_id, 'route_seat_booked', 'Payment proof received',
      'A rider sent payment proof for their seat on ' || r.origin || ' → ' || r.destination || ' — review and confirm once paid.', '/portal/my-vehicle/routes');
  END IF;

  -- 2.6, Dec 24 review: "transfer claim waiting" -- the alert above
  -- only ever reached the vehicle's own keeper, who may not even be
  -- who can approve a bank/Easypaisa transfer claim
  -- (fleet_pending_payment_claims gates that to the fleet owner or an
  -- accountant specifically). This is the real "it's waiting on you"
  -- alert, in Urdu, linking straight to that review screen.
  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
  SELECT rec.portal_user_id, 'route_payment_proof_waiting', 'Transfer claim waiting for review', 'ٹرانسفر کی تصدیق کا انتظار',
    'A bank/Easypaisa transfer claim for ' || r.origin || ' → ' || r.destination || ' is waiting for review before the hold expires.',
    COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کے لیے بینک/ایزی پیسہ ٹرانسفر کی تصدیق جائزے کا انتظار کر رہی ہے — مہلت ختم ہونے سے پہلے دیکھیں۔',
    '/portal/fleet/payment-approvals', v.tenant_id
  FROM fleet_payment_recipients(r.vehicle_id) rec
  WHERE rec.portal_user_id IS DISTINCT FROM v.portal_user_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.run_ghost_departure_sweep()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_grace_min numeric; v_escalation_min numeric; v_stale_ceiling_min numeric;
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_todow int := extract(dow FROM (now() AT TIME ZONE 'Asia/Karachi'))::int;
  r record;
  v_owner_portal_user_id uuid;
  v_minutes_overdue numeric;
  v_existing route_day_delays%ROWTYPE;
  v_existing_found boolean;
  v_not_run_reason text;
BEGIN
  SELECT COALESCE(value::numeric, 15) INTO v_grace_min FROM site_settings WHERE key = 'ghost_departure_grace_minutes' LIMIT 1;
  SELECT COALESCE(value::numeric, 45) INTO v_escalation_min FROM site_settings WHERE key = 'ghost_departure_escalation_minutes' LIMIT 1;
  -- Bug found live while testing this migration: with no
  -- ghost_departure_stale_ceiling_minutes row at all (never seeded),
  -- `SELECT COALESCE(value::numeric, 360) ... WHERE key = '...' LIMIT 1`
  -- matches zero rows, so the INTO target is never assigned and stays
  -- NULL -- COALESCE's fallback only helps when a row exists with a
  -- NULL value, not when the row is simply missing. That silently
  -- disabled the whole not_run auto-promotion this migration adds (the
  -- `>= v_stale_ceiling_min` comparison is NULL, never true). Wrapping
  -- the lookup as a scalar subquery fixes it.
  SELECT COALESCE((SELECT value::numeric FROM site_settings WHERE key = 'ghost_departure_stale_ceiling_minutes' LIMIT 1), 360) INTO v_stale_ceiling_min;

  FOR r IN
    SELECT vr.id AS route_id, vr.vehicle_id, vr.origin, vr.destination, vr.origin_ur, vr.destination_ur, vr.departure_time, vr.tenant_id
    FROM vehicle_routes vr
    WHERE vr.is_active AND vr.departure_time IS NOT NULL
      AND (
        (vr.one_off_date IS NOT NULL AND vr.one_off_date = v_today)
        OR (vr.one_off_date IS NULL AND v_todow = ANY(vr.days_of_week))
      )
      AND NOT EXISTS (SELECT 1 FROM route_runs run WHERE run.route_id = vr.id AND run.started_at::date = v_today)
  LOOP
    v_minutes_overdue := extract(epoch FROM (now() - ((v_today + r.departure_time) AT TIME ZONE 'Asia/Karachi'))) / 60;
    IF v_minutes_overdue < v_grace_min THEN CONTINUE; END IF;

    SELECT v.portal_user_id INTO v_owner_portal_user_id FROM vehicles v WHERE v.id = r.vehicle_id;
    IF v_owner_portal_user_id IS NULL THEN CONTINUE; END IF;

    SELECT * INTO v_existing FROM route_day_delays WHERE route_id = r.route_id AND travel_date = v_today AND direction = 'outbound';
    v_existing_found := FOUND;
    IF v_existing_found AND v_existing.not_run THEN CONTINUE; END IF;
    IF v_existing_found AND NOT v_existing.auto_detected THEN CONTINUE; END IF;

    IF v_minutes_overdue >= v_stale_ceiling_min THEN
      v_not_run_reason := 'No driver activity within ' || round(v_stale_ceiling_min / 60.0, 1) || ' hours of the scheduled departure.';
      IF v_existing_found THEN
        UPDATE route_day_delays SET not_run = true, not_run_reason = v_not_run_reason, delay_minutes = round(v_minutes_overdue)::int
          WHERE route_id = r.route_id AND travel_date = v_today AND direction = 'outbound';
      ELSE
        INSERT INTO route_day_delays (route_id, travel_date, direction, delay_minutes, note, marked_by, auto_detected, pre_departure, not_run, not_run_reason)
        VALUES (r.route_id, v_today, 'outbound', round(v_minutes_overdue)::int, 'The route has not started yet.', v_owner_portal_user_id, true, true, true, v_not_run_reason);
      END IF;

      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
      SELECT DISTINCT rb.portal_user_id, 'route_not_run', 'Trip did not run', 'سفر نہیں ہوا',
        r.origin || ' → ' || r.destination || ' on ' || to_char(v_today, 'DD Mon') || ' did not run. You can cancel this booking without any late-cancellation penalty from your ticket.',
        COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کا ' || to_char(v_today, 'DD Mon')
          || ' کا سفر نہیں ہوا۔ آپ اپنے ٹکٹ سے بغیر کسی تاخیری جرمانے کے یہ بکنگ منسوخ کر سکتے ہیں۔',
        '/portal/marketplace/route/' || r.route_id, r.tenant_id
      FROM ride_bookings rb WHERE rb.route_id = r.route_id AND rb.travel_date = v_today AND rb.direction = 'outbound'
        AND rb.status IN ('announced', 'confirmed');

      -- 2.6, Dec 24 review: nobody initiated this promotion (it's the
      -- sweep's own auto-detection), so fleet ops is the one audience
      -- that actually needs telling, unlike mark_route_not_run's own
      -- owner-initiated path.
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
      SELECT rec.portal_user_id, 'route_not_run', 'Trip auto-marked as not run', 'سفر خودکار طور پر نہ ہونے کا نشان لگا',
        r.origin || ' → ' || r.destination || ' was auto-marked as not run — no driver activity within ' || round(v_stale_ceiling_min / 60.0, 1) || ' hours of departure. Clear it from the schedule once you know what happened.',
        COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کو خودکار طور پر سفر نہ ہونے کا نشان لگایا گیا — روانگی کے '
          || round(v_stale_ceiling_min / 60.0, 1) || ' گھنٹوں میں ڈرائیور کی کوئی سرگرمی نہیں ملی۔ وجہ معلوم ہونے پر شیڈول سے یہ نشان ہٹا دیں۔',
        '/portal/fleet/dispatch?route=' || r.route_id, r.tenant_id
      FROM fleet_ops_recipients(r.route_id) rec;
      CONTINUE;
    END IF;

    IF NOT v_existing_found THEN
      INSERT INTO route_day_delays (route_id, travel_date, direction, delay_minutes, note, marked_by, auto_detected, pre_departure)
      VALUES (r.route_id, v_today, 'outbound', round(v_minutes_overdue)::int, 'The route has not started yet.', v_owner_portal_user_id, true, true);

      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
      SELECT DISTINCT rb.portal_user_id, 'route_delayed', 'Running late', 'تاخیر سے چل رہی ہے',
        r.origin || ' → ' || r.destination || ' has not started yet — about ' || round(v_minutes_overdue)::int || ' minutes past its scheduled departure.',
        r.origin || ' سے ' || r.destination || ' کا سفر ابھی شروع نہیں ہوا — مقررہ وقت سے تقریباً ' || round(v_minutes_overdue)::int || ' منٹ تاخیر ہو چکی ہے۔',
        '/portal/marketplace/route/' || r.route_id, r.tenant_id
      FROM ride_bookings rb WHERE rb.route_id = r.route_id AND rb.travel_date = v_today AND rb.direction = 'outbound'
        AND rb.status IN ('announced', 'confirmed');

      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
      SELECT DISTINCT rec.portal_user_id, 'route_ghost_departure', 'Route has not started', 'سفر ابھی شروع نہیں ہوا',
        r.origin || ' → ' || r.destination || ' was due to depart at ' || to_char(r.departure_time, 'HH12:MI AM')
          || ' and still has no driver activity (' || round(v_minutes_overdue)::int || ' min overdue). Reassign the bus from the Dispatch board if it cannot make it.',
        COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کا سفر ابھی تک شروع نہیں ہوا، مقررہ وقت سے '
          || round(v_minutes_overdue)::int || ' منٹ تاخیر ہو چکی ہے اور ڈرائیور کی کوئی سرگرمی موجود نہیں۔ اگر یہ روانہ نہیں ہو سکتی تو ڈسپیچ بورڈ سے بس تبدیل کریں۔',
        '/portal/fleet/dispatch?route=' || r.route_id, r.tenant_id
      FROM fleet_ops_recipients(r.route_id) rec;
    ELSIF round(v_minutes_overdue)::int != v_existing.delay_minutes THEN
      UPDATE route_day_delays SET delay_minutes = round(v_minutes_overdue)::int
        WHERE route_id = r.route_id AND travel_date = v_today AND direction = 'outbound';

      -- 2.6, Dec 24 review: "4 late trips got no alert" -- the
      -- route_ghost_departure insert above only ever fired once, the
      -- moment a route first went overdue, then never again even as it
      -- grew far later. Refresh the same unread alert in place with the
      -- real, current minutes (1167's own dedup pattern), instead of
      -- either spamming a new row every pass or saying nothing further.
      WITH recipients AS (SELECT portal_user_id FROM fleet_ops_recipients(r.route_id)),
      refreshed AS (
        UPDATE portal_notifications pn SET
          body = r.origin || ' → ' || r.destination || ' was due to depart at ' || to_char(r.departure_time, 'HH12:MI AM')
            || ' and still has no driver activity (' || round(v_minutes_overdue)::int || ' min overdue). Reassign the bus from the Dispatch board if it cannot make it.',
          body_ur = COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کا سفر ابھی تک شروع نہیں ہوا، مقررہ وقت سے '
            || round(v_minutes_overdue)::int || ' منٹ تاخیر ہو چکی ہے اور ڈرائیور کی کوئی سرگرمی موجود نہیں۔ اگر یہ روانہ نہیں ہو سکتی تو ڈسپیچ بورڈ سے بس تبدیل کریں۔',
          is_read = false, created_at = now()
        FROM recipients rp
        WHERE pn.portal_user_id = rp.portal_user_id AND pn.event_type = 'route_ghost_departure'
          AND pn.link = '/portal/fleet/dispatch?route=' || r.route_id AND pn.is_read = false
        RETURNING pn.portal_user_id
      )
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
      SELECT rp.portal_user_id, 'route_ghost_departure', 'Route has not started', 'سفر ابھی شروع نہیں ہوا',
        r.origin || ' → ' || r.destination || ' was due to depart at ' || to_char(r.departure_time, 'HH12:MI AM')
          || ' and still has no driver activity (' || round(v_minutes_overdue)::int || ' min overdue). Reassign the bus from the Dispatch board if it cannot make it.',
        COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کا سفر ابھی تک شروع نہیں ہوا، مقررہ وقت سے '
          || round(v_minutes_overdue)::int || ' منٹ تاخیر ہو چکی ہے اور ڈرائیور کی کوئی سرگرمی موجود نہیں۔ اگر یہ روانہ نہیں ہو سکتی تو ڈسپیچ بورڈ سے بس تبدیل کریں۔',
        '/portal/fleet/dispatch?route=' || r.route_id, r.tenant_id
      FROM recipients rp
      WHERE rp.portal_user_id NOT IN (SELECT portal_user_id FROM refreshed);

      IF v_minutes_overdue >= v_escalation_min AND v_existing.escalated_notified_at IS NULL THEN
        UPDATE route_day_delays SET escalated_notified_at = now()
          WHERE route_id = r.route_id AND travel_date = v_today AND direction = 'outbound';

        INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
        SELECT DISTINCT rb.portal_user_id, 'route_ghost_departure_escalated', 'Your bus may not be running', 'آپ کی بس شاید نہیں چل رہی',
          r.origin || ' → ' || r.destination || ' still has not started, ' || round(v_minutes_overdue)::int || ' minutes past departure. You can cancel this booking without any late-cancellation penalty from your ticket.',
          r.origin || ' سے ' || r.destination || ' کا سفر اب تک شروع نہیں ہوا، مقررہ وقت سے ' || round(v_minutes_overdue)::int || ' منٹ تاخیر ہو چکی ہے۔ آپ اپنے ٹکٹ سے بغیر کسی تاخیری جرمانے کے یہ بکنگ منسوخ کر سکتے ہیں۔',
          '/portal/marketplace/route/' || r.route_id, r.tenant_id
        FROM ride_bookings rb WHERE rb.route_id = r.route_id AND rb.travel_date = v_today AND rb.direction = 'outbound'
          AND rb.status IN ('announced', 'confirmed');
      END IF;
    END IF;
  END LOOP;
END;
$function$;

CREATE OR REPLACE FUNCTION public.run_route_proximity_alerts()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_threshold_km numeric; v_alight_threshold_km numeric; v_gps_offline_min numeric;
  r record; stop record;
  v_owner_portal_user_id uuid;
  v_driver_lat numeric; v_driver_lng numeric; v_driver_age_minutes numeric;
  v_dist numeric;
BEGIN
  SELECT COALESCE(value::numeric, 2) INTO v_threshold_km FROM site_settings WHERE key = 'route_proximity_alert_km' LIMIT 1;
  SELECT COALESCE(value::numeric, 2) INTO v_alight_threshold_km FROM site_settings WHERE key = 'route_alight_alert_km' LIMIT 1;
  -- Same "missing row defeats COALESCE" trap as run_ghost_departure_
  -- sweep's stale-ceiling read above -- gps_offline_alert_minutes has
  -- never been seeded, so this has to be a scalar subquery from the
  -- start, not the `... FROM site_settings WHERE key=... LIMIT 1`
  -- shape (which would leave v_gps_offline_min NULL and the whole
  -- offline check permanently false).
  SELECT COALESCE((SELECT value::numeric FROM site_settings WHERE key = 'gps_offline_alert_minutes' LIMIT 1), 15) INTO v_gps_offline_min;

  FOR r IN
    SELECT run.id AS run_id, vr.id AS route_id, vr.vehicle_id, vr.origin, vr.destination, vr.origin_ur, vr.destination_ur, vr.tenant_id
    FROM route_runs run JOIN vehicle_routes vr ON vr.id = run.route_id
    WHERE run.ended_at IS NULL
  LOOP
    SELECT v.portal_user_id INTO v_owner_portal_user_id FROM vehicles v WHERE v.id = r.vehicle_id;
    IF v_owner_portal_user_id IS NULL THEN CONTINUE; END IF;

    SELECT rl.lat, rl.lng, round(extract(epoch FROM (now() - rl.updated_at)) / 60, 1)
      INTO v_driver_lat, v_driver_lng, v_driver_age_minutes
      FROM route_live_locations rl WHERE rl.route_id = r.route_id AND rl.portal_user_id = v_owner_portal_user_id;

    -- 2.6, Dec 24 review: GPS offline for a run already under way, not
    -- just a pre-departure ghost route -- same freshness signal the
    -- "bus approaching" check below already skips on, but that skip
    -- previously said nothing to fleet ops at all. Dedup via the same
    -- "refresh an existing unread alert" family as route_ghost_departure,
    -- just a plain re-arm-once-read since there's no numeric field to
    -- keep current here.
    IF v_driver_lat IS NULL OR v_driver_age_minutes IS NULL OR v_driver_age_minutes > v_gps_offline_min THEN
      IF NOT EXISTS (
        SELECT 1 FROM portal_notifications pn
        JOIN fleet_ops_recipients(r.route_id) rec ON rec.portal_user_id = pn.portal_user_id
        WHERE pn.event_type = 'route_gps_offline' AND pn.link = '/portal/fleet/dispatch?route=' || r.route_id AND pn.is_read = false
      ) THEN
        INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
        SELECT rec.portal_user_id, 'route_gps_offline', 'Live location lost', 'براہ راست لوکیشن بند ہو گئی',
          'The live GPS for ' || r.origin || ' → ' || r.destination || ' has not updated in over ' || v_gps_offline_min::int || ' minutes.',
          COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کی براہ راست GPS لوکیشن '
            || v_gps_offline_min::int || ' منٹ سے زیادہ وقت سے اپڈیٹ نہیں ہوئی۔',
          '/portal/fleet/dispatch?route=' || r.route_id, r.tenant_id
        FROM fleet_ops_recipients(r.route_id) rec;
      END IF;
      CONTINUE;
    END IF;

    FOR stop IN SELECT s.id, s.label, s.lat::decimal AS lat, s.lng::decimal AS lng FROM route_stops s WHERE s.route_id = r.route_id AND s.stop_order > 0
    LOOP
      v_dist := haversine_km(v_driver_lat, v_driver_lng, stop.lat, stop.lng);

      IF v_dist <= v_threshold_km AND NOT EXISTS (SELECT 1 FROM route_stop_proximity_alerts_sent a WHERE a.run_id = r.run_id AND a.stop_id = stop.id AND a.kind = 'board') THEN
        INSERT INTO route_stop_proximity_alerts_sent (run_id, stop_id, kind) VALUES (r.run_id, stop.id, 'board');

        INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
        SELECT rb.portal_user_id, 'route_bus_approaching', 'Your bus is approaching',
          'The vehicle for ' || r.origin || ' → ' || r.destination || ' is about ' || round(v_dist, 1) || ' km from ' || stop.label || ' — be ready.',
          '/portal/marketplace/route/' || r.route_id, r.tenant_id
        FROM ride_bookings rb
        WHERE rb.route_id = r.route_id AND rb.board_stop_id = stop.id
          AND rb.travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date AND rb.status IN ('announced', 'confirmed');

        INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
        SELECT rs.portal_user_id, 'route_bus_approaching', 'Your bus is approaching',
          'The vehicle for ' || r.origin || ' → ' || r.destination || ' is about ' || round(v_dist, 1) || ' km from ' || stop.label || ' — be ready.',
          '/portal/marketplace/route/' || r.route_id, r.tenant_id
        FROM route_subscriptions rs
        WHERE rs.route_id = r.route_id AND rs.board_stop_id = stop.id AND rs.status = 'active'
          AND NOT EXISTS (SELECT 1 FROM route_subscription_leave_days ld WHERE ld.subscription_id = rs.id AND ld.leave_date = (now() AT TIME ZONE 'Asia/Karachi')::date);
      END IF;

      -- New: alert a boarded rider that THEIR alight stop is close, so
      -- they start gathering their things before the driver offloads
      -- them — the rider-facing half of the same "approaching" signal
      -- the driver's own live-trip popup shows for the alight card.
      IF v_dist <= v_alight_threshold_km AND NOT EXISTS (SELECT 1 FROM route_stop_proximity_alerts_sent a WHERE a.run_id = r.run_id AND a.stop_id = stop.id AND a.kind = 'alight') THEN
        INSERT INTO route_stop_proximity_alerts_sent (run_id, stop_id, kind) VALUES (r.run_id, stop.id, 'alight');

        INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
        SELECT rb.portal_user_id, 'route_alight_approaching', 'Get ready to get off',
          'Your stop, ' || stop.label || ', is about ' || round(v_dist, 1) || ' km away.',
          '/portal/marketplace/route/' || r.route_id, r.tenant_id
        FROM ride_bookings rb
        WHERE rb.route_id = r.route_id AND rb.alight_stop_id = stop.id
          AND rb.travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date AND rb.status IN ('announced', 'confirmed')
          AND rb.boarded_at IS NOT NULL AND rb.dropped_off_at IS NULL;
      END IF;
    END LOOP;
  END LOOP;
END;
$function$;
