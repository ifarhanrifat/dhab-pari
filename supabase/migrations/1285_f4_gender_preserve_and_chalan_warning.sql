-- F4: carry gender over on the two reassignment paths that delete and
-- reinsert ride_booking_seat_numbers rows for the SAME booking/rider
-- (reschedule_ride_booking's explicit-seat-change branch, and
-- move_not_run_booking_to_next_date's always-same-seats copy) --
-- otherwise a reschedule would silently blank out gender that was set
-- at original booking time. Both are body-only changes, same
-- signature and return type as live, so no DROP needed.
create or replace function reschedule_ride_booking(p_booking_id uuid, p_new_travel_date date, p_board_stop_id uuid default null::uuid, p_alight_stop_id uuid default null::uuid, p_clear_stops boolean default false, p_seat_numbers integer[] default null::integer[])
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
DECLARE
  b ride_bookings%ROWTYPE; r vehicle_routes%ROWTYPE; v_available int; v_weekday int;
  v_board_stop route_stops%ROWTYPE; v_alight_stop route_stops%ROWTYPE;
  v_segment_fraction numeric := 1; v_new_total numeric;
  v_use_board_stop_id uuid; v_use_alight_stop_id uuid;
  v_changing_stops boolean := p_clear_stops OR p_board_stop_id IS NOT NULL OR p_alight_stop_id IS NOT NULL;
  v_lo int; v_hi int; v_sn int; v_i int; v_old_genders varchar[];
  v_old_departure timestamptz; v_hours_before numeric; v_is_free boolean; v_fee numeric; v_new_reschedule_count int;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM vehicle_routes WHERE id = b.route_id;
  IF NOT (b.portal_user_id = current_portal_user_id() OR is_route_administrator(b.route_id) OR is_route_operator(b.route_id)) THEN
    RAISE EXCEPTION 'That is not your booking.' USING ERRCODE = 'P0001';
  END IF;
  IF b.status NOT IN ('announced', 'confirmed') THEN RAISE EXCEPTION 'This booking can no longer be rescheduled.' USING ERRCODE = 'P0001'; END IF;
  IF b.route_id IS NULL THEN RAISE EXCEPTION 'This booking cannot be rescheduled.' USING ERRCODE = 'P0001'; END IF;
  IF p_new_travel_date < (now() AT TIME ZONE 'Asia/Karachi')::date THEN RAISE EXCEPTION 'Pick a date in the future.' USING ERRCODE = 'P0001'; END IF;
  IF v_changing_stops AND b.status != 'announced' THEN
    RAISE EXCEPTION 'Your seat is already confirmed by the driver — cancel and book again to change your boarding stop.' USING ERRCODE = 'P0001';
  END IF;

  IF r.fare_mode = 'flex' THEN RAISE EXCEPTION 'This route''s fare depends on the date it''s booked for — cancel and rebook instead.' USING ERRCODE = 'P0001'; END IF;

  v_weekday := extract(dow FROM p_new_travel_date)::int;
  IF NOT (v_weekday = ANY(r.days_of_week)) THEN RAISE EXCEPTION 'This route does not run on that day.' USING ERRCODE = 'P0001'; END IF;

  v_available := route_seats_available(b.route_id, p_new_travel_date);
  IF b.seats > v_available THEN RAISE EXCEPTION 'Only % seat(s) left on that date.', v_available USING ERRCODE = 'P0001'; END IF;

  -- F10: the first reschedule is free, but only if made with at least
  -- reschedule_cutoff_hours' notice before the CURRENT (pre-change)
  -- departure -- any reschedule after that first one, or a first one
  -- made inside the cutoff, carries the route's reschedule fee.
  v_old_departure := (b.travel_date + COALESCE(CASE WHEN b.direction = 'return' THEN r.return_departure_time ELSE r.departure_time END, '00:00'::time)) AT TIME ZONE 'Asia/Karachi';
  v_hours_before := extract(epoch FROM (v_old_departure - now())) / 3600;
  v_is_free := b.reschedule_count = 0 AND v_hours_before >= r.reschedule_cutoff_hours;
  v_fee := CASE WHEN v_is_free THEN 0 ELSE COALESCE(r.reschedule_fee_pkr, 0) END;
  v_new_reschedule_count := b.reschedule_count + 1;

  IF p_clear_stops THEN
    v_use_board_stop_id := NULL; v_use_alight_stop_id := NULL; v_segment_fraction := 1;
  ELSIF p_board_stop_id IS NOT NULL OR p_alight_stop_id IS NOT NULL THEN
    IF (p_board_stop_id IS NULL) != (p_alight_stop_id IS NULL) THEN
      RAISE EXCEPTION 'Pick both a board and an alight stop, or neither.' USING ERRCODE = 'P0001';
    END IF;
    SELECT * INTO v_board_stop FROM route_stops WHERE id = p_board_stop_id AND route_id = b.route_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real board stop on this route.' USING ERRCODE = 'P0001'; END IF;
    SELECT * INTO v_alight_stop FROM route_stops WHERE id = p_alight_stop_id AND route_id = b.route_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real alight stop on this route.' USING ERRCODE = 'P0001'; END IF;
    v_segment_fraction := route_fraction_remaining(b.route_id, v_board_stop.lat, v_board_stop.lng) - route_fraction_remaining(b.route_id, v_alight_stop.lat, v_alight_stop.lng);
    IF v_segment_fraction <= 0 THEN RAISE EXCEPTION 'The alight stop must be further along the route than the board stop.' USING ERRCODE = 'P0001'; END IF;
    v_use_board_stop_id := p_board_stop_id; v_use_alight_stop_id := p_alight_stop_id;
  ELSE
    v_use_board_stop_id := b.board_stop_id; v_use_alight_stop_id := b.alight_stop_id;
    IF b.board_stop_id IS NOT NULL AND b.alight_stop_id IS NOT NULL THEN
      SELECT * INTO v_board_stop FROM route_stops WHERE id = b.board_stop_id;
      SELECT * INTO v_alight_stop FROM route_stops WHERE id = b.alight_stop_id;
      v_segment_fraction := route_fraction_remaining(b.route_id, v_board_stop.lat, v_board_stop.lng) - route_fraction_remaining(b.route_id, v_alight_stop.lat, v_alight_stop.lng);
    END IF;
  END IF;

  v_new_total := round(b.seats * r.fare_per_seat_pkr * v_segment_fraction) + v_fee;

  UPDATE ride_bookings SET travel_date = p_new_travel_date, board_stop_id = v_use_board_stop_id, alight_stop_id = v_use_alight_stop_id,
    total_amount_pkr = v_new_total, reschedule_count = v_new_reschedule_count
  WHERE id = p_booking_id;

  v_lo := seat_stop_order(v_use_board_stop_id, -1);
  v_hi := seat_stop_order(v_use_alight_stop_id, 2000000000);

  IF p_seat_numbers IS NOT NULL THEN
    IF array_length(p_seat_numbers, 1) IS DISTINCT FROM b.seats THEN
      RAISE EXCEPTION 'Pick exactly % seat(s).', b.seats USING ERRCODE = 'P0001';
    END IF;
    IF EXISTS (SELECT 1 FROM unnest(p_seat_numbers) sn WHERE sn < 1 OR sn > route_effective_seats_for_date(b.route_id, p_new_travel_date)) THEN
      RAISE EXCEPTION 'That seat doesn''t exist on this vehicle.' USING ERRCODE = 'P0001';
    END IF;
    SELECT array_agg(gender ORDER BY seat_number) INTO v_old_genders FROM ride_booking_seat_numbers WHERE ride_booking_id = p_booking_id;
    DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = p_booking_id;
    v_i := 0;
    FOREACH v_sn IN ARRAY (SELECT array_agg(x ORDER BY x) FROM unnest(p_seat_numbers) x) LOOP
      v_i := v_i + 1;
      PERFORM assert_seat_segment_free(b.route_id, p_new_travel_date, 'outbound', v_sn, v_lo, v_hi);
      INSERT INTO ride_booking_seat_numbers (ride_booking_id, route_id, travel_date, direction, seat_number, board_order, alight_order, gender)
      VALUES (p_booking_id, b.route_id, p_new_travel_date, 'outbound', v_sn, v_lo, v_hi,
        CASE WHEN v_old_genders IS NOT NULL AND v_i <= array_length(v_old_genders, 1) THEN v_old_genders[v_i] ELSE NULL END);
    END LOOP;
  ELSE
    PERFORM assert_seat_segment_free(b.route_id, p_new_travel_date, 'outbound', sn.seat_number, v_lo, v_hi)
      FROM ride_booking_seat_numbers sn WHERE sn.ride_booking_id = p_booking_id ORDER BY sn.seat_number;
    UPDATE ride_booking_seat_numbers SET travel_date = p_new_travel_date, board_order = v_lo, alight_order = v_hi WHERE ride_booking_id = p_booking_id;
  END IF;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  SELECT v.portal_user_id, 'route_booking_rescheduled', 'A rider rescheduled their seat',
    r.origin || ' → ' || r.destination || ' — moved to ' || to_char(p_new_travel_date, 'DD Mon') || '.', '/portal/my-vehicle/routes'
  FROM vehicles v WHERE v.id = r.vehicle_id AND v.portal_user_id IS NOT NULL;

  RETURN jsonb_build_object('fee_pkr', v_fee, 'is_free', v_is_free, 'reschedule_count', v_new_reschedule_count, 'total_amount_pkr', v_new_total);
END;
$function$;

create or replace function move_not_run_booking_to_next_date(p_booking_id uuid)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
DECLARE
  b ride_bookings%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
  v_not_run boolean;
  v_new_date date; v_weekday int; v_found boolean := false; v_i int;
  v_available int;
  v_new_booking_id uuid; v_new_ticket_no varchar;
  v_seat_rows int[]; v_seat_genders varchar[];
  v_sn int; v_lo int; v_hi int; v_j int;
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

  -- Carries the exact same seat numbers (and any per-seat gender --
  -- F4) across on a seat-numbered (van-kind) vehicle;
  -- assert_seat_segment_free raises its own clear message if any of
  -- them are already taken on the new date.
  SELECT array_agg(seat_number ORDER BY seat_number), array_agg(gender ORDER BY seat_number) INTO v_seat_rows, v_seat_genders FROM ride_booking_seat_numbers WHERE ride_booking_id = b.id;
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
    v_j := 0;
    FOREACH v_sn IN ARRAY v_seat_rows LOOP
      v_j := v_j + 1;
      INSERT INTO ride_booking_seat_numbers (ride_booking_id, route_id, travel_date, direction, seat_number, board_order, alight_order, gender)
      VALUES (v_new_booking_id, b.route_id, v_new_date, b.direction, v_sn, v_lo, v_hi, v_seat_genders[v_j]);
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

-- F4: surface per-seat gender + a route-wide adjacency-warning list to
-- the staff boarding/chalan view, so a conflict is visible before
-- departure even for riders who never open the app (manual bookings).
-- Body-only change, same signature/return type as live.
create or replace function route_departure_chalan(p_route_id uuid, p_travel_date date default null::date, p_direction character varying default null::character varying)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
DECLARE
  v_date date := COALESCE(p_travel_date, (now() AT TIME ZONE 'Asia/Karachi')::date);
  v_direction varchar := COALESCE(p_direction, 'outbound');
  v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
  v_run route_runs%ROWTYPE;
  v_result jsonb;
  v_cash_collected numeric;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;
  IF NOT (is_route_administrator(p_route_id) OR is_route_operator(p_route_id) OR is_terminal_incharge_or_admin(route_origin_counter_id(p_route_id))) THEN
    RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_run FROM route_runs WHERE route_id = p_route_id AND direction = v_direction AND (started_at AT TIME ZONE 'Asia/Karachi')::date = v_date ORDER BY started_at DESC LIMIT 1;

  SELECT COALESCE(SUM(amt), 0) INTO v_cash_collected FROM (
    SELECT CASE WHEN mb.payment_method = 'cash' THEN mb.total_amount_pkr ELSE 0 END AS amt
    FROM manual_ride_bookings mb
    WHERE mb.route_id = p_route_id AND mb.travel_date = v_date AND mb.direction = v_direction AND mb.status IN ('confirmed', 'no_show')
    UNION ALL
    SELECT CASE
      WHEN rb.announced_method = 'cash' THEN rb.total_amount_pkr
      WHEN rb.announced_method = 'pay_at_boarding' AND rb.fare_collected_at IS NOT NULL THEN rb.total_amount_pkr
      ELSE 0
    END AS amt
    FROM ride_bookings rb
    WHERE rb.route_id = p_route_id AND rb.travel_date = v_date AND rb.direction = v_direction AND NOT rb.is_mid_route_catch
      AND rb.status IN ('confirmed', 'no_show')
  ) cash;

  WITH rows AS (
    SELECT
      mb.id, 'manual'::varchar AS source, mb.passenger_name, mb.passenger_mobile, mb.seats, mb.total_amount_pkr AS amount,
      mb.payment_method, mb.status = 'confirmed' AS is_confirmed, mb.board_stop_id, mb.counter_id,
      mb.boarded_at, mb.dropped_off_at, mb.status,
      (SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.manual_ride_booking_id = mb.id) AS seat_numbers,
      (SELECT array_agg(coalesce(sn.gender, mbp.gender) ORDER BY sn.seat_number)
         FROM ride_booking_seat_numbers sn LEFT JOIN manual_ride_booking_passengers mbp ON mbp.manual_ride_booking_id = sn.manual_ride_booking_id AND mbp.seat_number = sn.seat_number
         WHERE sn.manual_ride_booking_id = mb.id) AS seat_genders
    FROM manual_ride_bookings mb
    WHERE mb.route_id = p_route_id AND mb.travel_date = v_date AND mb.status IN ('confirmed', 'no_show')
      AND mb.direction = v_direction
    UNION ALL
    SELECT
      rb.id, 'app'::varchar AS source, COALESCE(rb.passenger_name, pu.full_name) AS passenger_name, COALESCE(rb.passenger_mobile, pu.mobile) AS passenger_mobile, rb.seats, rb.total_amount_pkr AS amount,
      rb.announced_method, rb.status = 'confirmed' AS is_confirmed, rb.board_stop_id, NULL::uuid AS counter_id,
      rb.boarded_at, rb.dropped_off_at, rb.status,
      (SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.ride_booking_id = rb.id) AS seat_numbers,
      (SELECT array_agg(sn.gender ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.ride_booking_id = rb.id) AS seat_genders
    FROM ride_bookings rb JOIN portal_users pu ON pu.id = rb.portal_user_id
    WHERE rb.route_id = p_route_id AND rb.travel_date = v_date AND rb.status IN ('announced', 'confirmed') AND NOT rb.is_mid_route_catch
      AND rb.direction = v_direction
  ),
  onboard AS (
    SELECT jsonb_build_object('id', id, 'source', source, 'passenger_name', passenger_name, 'passenger_mobile', passenger_mobile,
      'seats', seats, 'seat_numbers', seat_numbers, 'seat_genders', seat_genders, 'amount', amount, 'payment_method', payment_method, 'is_confirmed', is_confirmed,
      'boarded_at', boarded_at, 'dropped_off_at', dropped_off_at, 'status', status, 'counter_id', counter_id) AS row
    FROM rows WHERE board_stop_id IS NULL
  ),
  next_stop AS (
    SELECT rs.label, rs.stop_order, jsonb_build_object('id', rows.id, 'source', rows.source, 'passenger_name', rows.passenger_name, 'passenger_mobile', rows.passenger_mobile,
      'seats', rows.seats, 'seat_numbers', rows.seat_numbers, 'seat_genders', rows.seat_genders, 'amount', rows.amount, 'payment_method', rows.payment_method, 'is_confirmed', rows.is_confirmed,
      'boarded_at', rows.boarded_at, 'dropped_off_at', rows.dropped_off_at, 'status', rows.status, 'counter_id', rows.counter_id) AS row
    FROM rows JOIN route_stops rs ON rs.id = rows.board_stop_id
  )
  SELECT jsonb_build_object(
    'route_id', p_route_id, 'origin', v_route.origin, 'destination', v_route.destination, 'travel_date', v_date,
    'owner_name', v_vehicle.owner_name, 'vehicle_type', v_vehicle.vehicle_type, 'vehicle_number', v_vehicle.vehicle_number,
    'run_started_at', v_run.started_at, 'run_ended_at', v_run.ended_at,
    'onboard_now', (SELECT COALESCE(jsonb_agg(row), '[]'::jsonb) FROM onboard),
    'next_stops', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('label', label, 'passengers', passengers) ORDER BY stop_order), '[]'::jsonb)
      FROM (SELECT label, stop_order, jsonb_agg(row) AS passengers FROM next_stop GROUP BY label, stop_order) g
    ),
    'total_confirmed_count', (SELECT COALESCE(SUM(seats), 0) FROM rows WHERE is_confirmed),
    'total_unconfirmed_count', (SELECT COALESCE(SUM(seats), 0) FROM rows WHERE NOT is_confirmed),
    'cash_collected_pkr', v_cash_collected,
    'by_source', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('source', source, 'seats', total_seats) ORDER BY source), '[]'::jsonb)
      FROM (SELECT source, SUM(seats) AS total_seats FROM rows WHERE is_confirmed GROUP BY source) g
    ),
    'by_counter', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'counter_id', counter_id, 'counter_name', counter_name, 'city', city, 'seats', total_seats
      ) ORDER BY total_seats DESC), '[]'::jsonb)
      FROM (
        SELECT r.counter_id, c.name AS counter_name, c.city, SUM(r.seats) AS total_seats
        FROM rows r LEFT JOIN fleet_counters c ON c.id = r.counter_id
        WHERE r.is_confirmed AND r.source = 'manual'
        GROUP BY r.counter_id, c.name, c.city
      ) g
    ),
    'adjacency_warnings', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('seat_a', LEAST(seat_number, other_seat_number), 'seat_b', GREATEST(seat_number, other_seat_number))), '[]'::jsonb)
      FROM route_seat_adjacency_conflicts(p_route_id, v_date, v_direction)
    )
  ) INTO v_result;

  RETURN v_result;
END;
$function$;
