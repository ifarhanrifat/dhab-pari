-- Items 5, 6, 9 of the deferred 15-item fix list (Dec 24).
--
-- Item 5: a trip that never departed stayed "not started" forever (no
-- visible delay, no sales cutoff) even hours past its scheduled time —
-- the real pipeline (route_day_delays, run_ghost_departure_sweep, 968/
-- 1141) already detects and caps this, fleet_vehicle_schedule's state
-- machine and record_manual_booking's sales guard just never looked at
-- it. Fixed by emitting a new 'ghost_delayed' state once such a row
-- exists, and by refusing counter sales on a route that's this overdue
-- (same ghost_departure_grace_minutes site_setting the sweep already
-- uses, so both systems agree).
--
-- Item 6: the counter booking form's fare field was placeholder-only —
-- an untouched Amount field submitted as a literal ₨0 fare (confirmed:
-- record_manual_booking stores whatever the client sends, no default).
-- Also had no drop-off stop at all. route_fare_quote only ever covered
-- stop_pair routes; every real route here is 'fixed' or 'terminal_zone',
-- so it could never be used for the form's real prefill. Widened to
-- cover every fare_mode, and record_manual_booking now requires a
-- reason when the collected fare meaningfully differs from that quote.
--
-- Item 9: cancelling a counter (manual) booking always reversed the
-- marketplace commission in full, but the passenger's fare itself was
-- never tracked as a voucher at all — cancelling just flipped status
-- away from 'confirmed', which silently dropped the ENTIRE fare out of
-- fleet_counter_cash_positions' "collected" sum, as if a full refund
-- had been handed back every time. cancel_ride_booking (app bookings)
-- already computes a real tiers-or-binary refund_pct (1153) when the
-- rider cancels themselves; cancel_manual_booking gets the same math
-- now, and cash positions stop assuming 100% refund by default.

-- ============================================================
-- ITEM 5: ghost-delayed schedule state
-- ============================================================

CREATE OR REPLACE FUNCTION public.fleet_vehicle_schedule(p_fleet_id uuid, p_date date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  DECLARE
    v_today date := COALESCE(p_date, (now() AT TIME ZONE 'Asia/Karachi')::date);
    v_dow int := extract(dow FROM v_today)::int;
    v_result jsonb;
  BEGIN
    IF NOT (EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
        OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id())) THEN
      RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
    END IF;

    SELECT COALESCE(jsonb_agg(row ORDER BY row->>'origin'), '[]'::jsonb) INTO v_result FROM (
      SELECT jsonb_build_object(
        'vehicle_id', v.id, 'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type, 'vehicle_number', v.vehicle_number,
        'total_seats', v.total_seats,
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'service_code', vr.service_code,
        'origin_ur', vr.origin_ur, 'destination_ur', vr.destination_ur,
        'is_active', vr.is_active, 'departure_time', vr.departure_time, 'return_departure_time', vr.return_departure_time,
        'return_wait_minutes', vr.return_wait_minutes, 'is_two_way', vr.is_two_way, 'days_of_week', vr.days_of_week,
        'return_days_of_week', vr.return_days_of_week,
        'runs_today', v_dow = ANY(vr.days_of_week),
        'state', CASE
          WHEN NOT vr.is_active THEN 'closed'
          WHEN NOT (v_dow = ANY(vr.days_of_week)) THEN 'not_scheduled_today'
          -- Item 5, 2026-12-24: a ghost-departure row (run_ghost_departure_
          -- sweep, 1141) means this route is overdue and never actually
          -- left — distinct from the ordinary "hasn't happened yet" case.
          WHEN last_run.id IS NULL AND COALESCE(delay.pre_departure, false) THEN 'ghost_delayed'
          WHEN last_run.id IS NULL THEN 'not_started'
          WHEN last_run.direction = 'outbound' AND last_run.ended_at IS NULL THEN 'outbound_in_progress'
          WHEN last_run.direction = 'outbound' AND last_run.ended_at IS NOT NULL THEN 'waiting_at_destination'
          WHEN last_run.direction = 'return' AND last_run.ended_at IS NULL THEN 'return_in_progress'
          ELSE 'completed_today'
        END,
        'current_driver_name', COALESCE(eff.driver_name, v.owner_name),
        'covered_by_substitute', COALESCE(eff.via IN ('same_day_substitute', 'roster_override'), false),
        'last_run_started_at', last_run.started_at, 'last_run_outbound_arrived_at', last_run.outbound_arrived_at,
        'delay_minutes', delay.delay_minutes, 'delay_note', delay.note, 'delay_auto_detected', COALESCE(delay.auto_detected, false),
        'driver_home_terminal_city', ht.city, 'driver_home_terminal_name', ht.name,
        'driver_checked_in', att.check_in_at IS NOT NULL,
        'driver_check_in_at', att.check_in_at,
        'driver_on_leave', eff.fleet_staff_id IS NOT NULL AND EXISTS (SELECT 1 FROM driver_leave dl WHERE dl.fleet_staff_id = eff.fleet_staff_id AND dl.leave_date = v_today),
        'driver_live_distance_km', CASE WHEN rll.lat IS NOT NULL AND COALESCE(vr.origin_lat, ht.lat) IS NOT NULL
          THEN round(haversine_km(rll.lat::numeric, rll.lng::numeric, COALESCE(vr.origin_lat, ht.lat::numeric), COALESCE(vr.origin_lng, ht.lng::numeric)), 1)
          ELSE NULL END,
        'driver_live_updated_at', rll.updated_at
      ) AS row
      FROM vehicles v
      JOIN LATERAL (
        SELECT * FROM vehicle_routes vr2 WHERE vr2.vehicle_id = v.id
        ORDER BY vr2.is_active DESC, vr2.created_at DESC NULLS LAST LIMIT 1
      ) vr ON true
      LEFT JOIN LATERAL (
        SELECT id, direction, started_at, ended_at, outbound_arrived_at
        FROM route_runs WHERE route_id = vr.id AND started_at::date = v_today
        ORDER BY started_at DESC LIMIT 1
      ) last_run ON true
      LEFT JOIN route_day_delays delay ON delay.route_id = vr.id AND delay.travel_date = v_today
        AND delay.direction = CASE WHEN last_run.direction = 'return' THEN 'return' ELSE 'outbound' END
      LEFT JOIN LATERAL effective_route_driver(vr.id, v_today) eff ON true
      LEFT JOIN fleet_counters ht ON ht.id = (SELECT home_terminal_id FROM fleet_staff WHERE id = eff.fleet_staff_id)
      LEFT JOIN LATERAL (
        SELECT dal.check_in_at FROM driver_attendance_log dal
        WHERE dal.fleet_staff_id = eff.fleet_staff_id AND dal.check_in_at::date = v_today AND dal.check_out_at IS NULL
        ORDER BY dal.check_in_at DESC LIMIT 1
      ) att ON true
      LEFT JOIN route_live_locations rll ON rll.route_id = vr.id AND rll.portal_user_id = eff.portal_user_id
      WHERE v.fleet_id = p_fleet_id AND v.is_active
    ) rows;
    RETURN v_result;
  END;
  $function$;

-- ============================================================
-- ITEM 6: route_fare_quote widened to every fare_mode
-- ============================================================

CREATE OR REPLACE FUNCTION public.route_fare_quote(p_route_id uuid, p_board_stop_id uuid, p_alight_stop_id uuid, p_seats integer, p_is_round_trip boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_route vehicle_routes%ROWTYPE; v_from route_stops%ROWTYPE; v_to route_stops%ROWTYPE;
  v_pair_fare numeric; v_fare_per_seat numeric; v_distance_km numeric; v_mid_rate numeric;
  v_discount_pct numeric := 0; v_total numeric;
  v_board_city varchar; v_alight_city varchar;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;

  -- Item 6, 2026-12-24: this used to raise for every mode except
  -- stop_pair, which is the ONE mode zero live routes actually use —
  -- so this RPC was unusable from the staff booking form entirely.
  IF v_route.fare_mode = 'terminal_zone' THEN
    SELECT fc.city INTO v_board_city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.id = p_board_stop_id;
    SELECT fc.city INTO v_alight_city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.id = p_alight_stop_id;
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

-- ============================================================
-- ITEMS 5 + 6: record_manual_booking — sales cutoff + fare-override reason
-- ============================================================

ALTER TABLE manual_ride_bookings ADD COLUMN IF NOT EXISTS fare_override_reason varchar;

-- CREATE OR REPLACE does not update a function in place when the
-- parameter count changes, even for a new trailing DEFAULT -- it
-- silently adds a second overload instead. Found live: PostgREST calls
-- RPCs with named-parameter notation, so two record_manual_booking
-- candidates immediately made every real booking call ambiguous
-- ("function record_manual_booking(...) is not unique"). Drop the old
-- 19-param signature first so this migration actually replaces it.
DROP FUNCTION IF EXISTS public.record_manual_booking(uuid, date, integer, character varying, numeric, uuid, character varying, character varying, uuid, uuid, integer[], character varying, jsonb, numeric, numeric, character varying, uuid, numeric, numeric);

CREATE OR REPLACE FUNCTION public.record_manual_booking(p_route_id uuid, p_travel_date date, p_seats integer, p_passenger_name character varying, p_total_amount_pkr numeric, p_counter_id uuid DEFAULT NULL::uuid, p_passenger_mobile character varying DEFAULT NULL::character varying, p_payment_method character varying DEFAULT 'cash'::character varying, p_board_stop_id uuid DEFAULT NULL::uuid, p_alight_stop_id uuid DEFAULT NULL::uuid, p_seat_numbers integer[] DEFAULT NULL::integer[], p_emergency_contact_phone character varying DEFAULT NULL::character varying, p_passengers jsonb DEFAULT NULL::jsonb, p_pickup_lat numeric DEFAULT NULL::numeric, p_pickup_lng numeric DEFAULT NULL::numeric, p_pickup_point character varying DEFAULT NULL::character varying, p_return_leg_of uuid DEFAULT NULL::uuid, p_discount_pct numeric DEFAULT 0, p_discount_value numeric DEFAULT 0, p_override_reason text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE; v_vehicle_kind varchar;
  v_available int; v_id uuid; v_ticket_no varchar;
  v_passenger jsonb; v_paid_idx int := 0; v_free_count int := 0;
  v_lo int; v_hi int; v_sn int;
  v_fleet_staff fleet_staff%ROWTYPE;
  v_pickup_approval varchar;
  v_payroll_settings fleet_payroll_settings%ROWTYPE; v_commission_rate decimal;
  v_commission_pct decimal; v_commission_amount decimal; v_commission_account uuid; v_vehicle_account uuid; v_commission_voucher_id uuid;
  v_grace_minutes numeric; v_departure timestamptz;
  v_quote jsonb; v_expected numeric; v_override_reason text;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_manage_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  IF fleet_staff_accountant_blocked(v_route.vehicle_id) THEN RAISE EXCEPTION 'Accountants do not handle bookings on this fleet.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  -- S2 fix: a terminal_staff member with an assigned counter can only ever
  -- sell against their own counter — force it server-side, overriding
  -- whatever the client sent (including NULL, "no counter").
  SELECT * INTO v_fleet_staff FROM fleet_staff WHERE portal_user_id = v_portal_user_id AND fleet_id = v_vehicle.fleet_id;
  IF FOUND AND v_fleet_staff.role = 'terminal_staff' AND v_fleet_staff.counter_id IS NOT NULL THEN
    p_counter_id := v_fleet_staff.counter_id;
  END IF;

  IF p_board_stop_id IS NULL
     AND p_travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date
     AND EXISTS (SELECT 1 FROM route_runs WHERE route_id = p_route_id AND direction = 'outbound' AND ended_at IS NULL AND (started_at AT TIME ZONE 'Asia/Karachi')::date = p_travel_date)
  THEN
    RAISE EXCEPTION 'This bus has already left % today — sell a seat for a stop further along the route, or a different date.', v_route.origin USING ERRCODE = 'P0001';
  END IF;

  -- Item 5, 2026-12-24: the bus never left at all and is well past its
  -- scheduled time (same ghost_departure_grace_minutes the ghost-sweep
  -- itself uses) — this used to stay sellable for hours (real complaint:
  -- a 7AM trip still sellable 3 hours later with no "اس بس کا وقت ہو چکا"
  -- guard of any kind).
  IF p_travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date
     AND v_route.departure_time IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM route_runs WHERE route_id = p_route_id AND direction = 'outbound' AND (started_at AT TIME ZONE 'Asia/Karachi')::date = p_travel_date)
  THEN
    SELECT COALESCE(value::numeric, 15) INTO v_grace_minutes FROM site_settings WHERE key = 'ghost_departure_grace_minutes' LIMIT 1;
    v_departure := (p_travel_date + v_route.departure_time) AT TIME ZONE 'Asia/Karachi';
    IF now() > v_departure + (v_grace_minutes * interval '1 minute') THEN
      RAISE EXCEPTION 'This trip has not started and is past its %-minute selling window — reassign it from Dispatch, or confirm the bus genuinely departed first.', v_grace_minutes USING ERRCODE = 'P0001';
    END IF;
  END IF;

  IF p_counter_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM fleet_counters WHERE id = p_counter_id AND fleet_id = v_vehicle.fleet_id) THEN
    RAISE EXCEPTION 'That counter is not part of this vehicle''s fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF p_seats IS NULL OR p_seats <= 0 THEN RAISE EXCEPTION 'Enter at least one seat.' USING ERRCODE = 'P0001'; END IF;
  IF trim(coalesce(p_passenger_name, '')) = '' THEN RAISE EXCEPTION 'Enter the passenger''s name.' USING ERRCODE = 'P0001'; END IF;
  IF p_total_amount_pkr IS NULL OR p_total_amount_pkr < 0 THEN RAISE EXCEPTION 'Enter the fare collected.' USING ERRCODE = 'P0001'; END IF;
  IF p_discount_pct < 0 OR p_discount_pct > 100 THEN RAISE EXCEPTION 'Discount percentage must be between 0 and 100.' USING ERRCODE = 'P0001'; END IF;
  IF p_discount_value < 0 THEN RAISE EXCEPTION 'Discount amount cannot be negative.' USING ERRCODE = 'P0001'; END IF;

  -- Item 6, 2026-12-24: the client already shows a real suggested fare
  -- (route_fare_quote, widened above) and prefills it — this is the
  -- server-side backstop, so a collected amount that genuinely departs
  -- from that quote (beyond the already-applied discount) needs a
  -- reason on record. Fails open (skips the check) whenever the quote
  -- itself can't be computed, e.g. a stop_pair route sold without
  -- stops chosen — never blocks a sale record_fare_quote can't price.
  BEGIN
    v_quote := route_fare_quote(p_route_id, p_board_stop_id, p_alight_stop_id, p_seats, false);
    v_expected := GREATEST(0, round((v_quote->>'total_pkr')::numeric * (1 - p_discount_pct / 100.0) - p_discount_value));
  EXCEPTION WHEN OTHERS THEN
    v_expected := NULL;
  END;
  v_override_reason := nullif(trim(coalesce(p_override_reason, '')), '');
  IF v_expected IS NOT NULL AND abs(p_total_amount_pkr - v_expected) > 1 AND v_override_reason IS NULL THEN
    RAISE EXCEPTION 'The fare collected (%) differs from the route''s usual fare (%) — enter a reason for the override.', round(p_total_amount_pkr), round(v_expected) USING ERRCODE = 'P0001';
  END IF;

  IF p_pickup_lat IS NOT NULL OR p_pickup_lng IS NOT NULL THEN
    IF p_pickup_lat IS NULL OR p_pickup_lng IS NULL THEN
      RAISE EXCEPTION 'Enter both pickup coordinates, or neither.' USING ERRCODE = 'P0001';
    END IF;
    IF p_pickup_lat < -90 OR p_pickup_lat > 90 OR p_pickup_lng < -180 OR p_pickup_lng > 180 THEN
      RAISE EXCEPTION 'Enter valid GPS coordinates for the pickup pin.' USING ERRCODE = 'P0001';
    END IF;
    v_pickup_approval := 'pending';
  END IF;

  IF p_return_leg_of IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id
      WHERE mb.id = p_return_leg_of AND mb.return_leg_of IS NULL AND can_manage_vehicle(vr.vehicle_id)
    ) THEN
      RAISE EXCEPTION 'The outbound booking for this return leg was not found.' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  v_available := route_seats_available(p_route_id, p_travel_date);
  IF p_seats > v_available THEN RAISE EXCEPTION 'Only % seat(s) left on that date.', v_available USING ERRCODE = 'P0001'; END IF;

  SELECT vc.vehicle_kind INTO v_vehicle_kind FROM vehicle_categories vc WHERE vc.id = v_vehicle.category_id;
  IF v_vehicle_kind = 'van' THEN
    IF p_seat_numbers IS NULL OR array_length(p_seat_numbers, 1) IS DISTINCT FROM p_seats THEN
      RAISE EXCEPTION 'Pick exactly % seat(s).', p_seats USING ERRCODE = 'P0001';
    END IF;
    IF EXISTS (SELECT 1 FROM unnest(p_seat_numbers) sn WHERE sn < 1 OR sn > route_effective_seats_for_date(p_route_id, p_travel_date)) THEN
      RAISE EXCEPTION 'That seat doesn''t exist on this vehicle.' USING ERRCODE = 'P0001';
    END IF;
  ELSIF p_seat_numbers IS NOT NULL THEN
    RAISE EXCEPTION 'This vehicle doesn''t use seat numbers.' USING ERRCODE = 'P0001';
  END IF;

  IF p_passengers IS NOT NULL THEN
    FOR v_passenger IN SELECT * FROM jsonb_array_elements(p_passengers) LOOP
      IF COALESCE((v_passenger->>'is_free_child')::boolean, false) THEN
        v_free_count := v_free_count + 1;
        IF p_seats = 1 AND COALESCE((v_passenger->>'age')::int, 99) > 2 THEN
          RAISE EXCEPTION 'With a single paid seat, only an infant (2 years or younger) can travel free — this child needs their own seat.' USING ERRCODE = 'P0001';
        END IF;
      END IF;
    END LOOP;
  END IF;

  v_ticket_no := generate_ticket_no();

  INSERT INTO manual_ride_bookings (
    route_id, counter_id, recorded_by_portal_user_id, travel_date, seats, passenger_name, passenger_mobile, board_stop_id, alight_stop_id,
    total_amount_pkr, payment_method, ticket_no, emergency_contact_phone, pickup_lat, pickup_lng, pickup_point, pickup_approval_status, return_leg_of,
    discount_pct, discount_value, fare_override_reason
  )
  VALUES (
    p_route_id, p_counter_id, v_portal_user_id, p_travel_date, p_seats, trim(p_passenger_name), nullif(trim(coalesce(p_passenger_mobile, '')), ''), p_board_stop_id, p_alight_stop_id,
    p_total_amount_pkr, p_payment_method, v_ticket_no, nullif(trim(coalesce(p_emergency_contact_phone, '')), ''), p_pickup_lat, p_pickup_lng, nullif(trim(coalesce(p_pickup_point, '')), ''), v_pickup_approval, p_return_leg_of,
    p_discount_pct, p_discount_value, v_override_reason
  )
  RETURNING id INTO v_id;

  IF p_seat_numbers IS NOT NULL THEN
    v_lo := seat_stop_order(p_board_stop_id, -1);
    v_hi := seat_stop_order(p_alight_stop_id, 2000000000);
    FOREACH v_sn IN ARRAY (SELECT array_agg(x ORDER BY x) FROM unnest(p_seat_numbers) x) LOOP
      PERFORM assert_seat_segment_free(p_route_id, p_travel_date, 'outbound', v_sn, v_lo, v_hi);
      INSERT INTO ride_booking_seat_numbers (manual_ride_booking_id, route_id, travel_date, direction, seat_number, board_order, alight_order)
      VALUES (v_id, p_route_id, p_travel_date, 'outbound', v_sn, v_lo, v_hi);
    END LOOP;
  END IF;

  IF p_passengers IS NOT NULL THEN
    FOR v_passenger IN SELECT * FROM jsonb_array_elements(p_passengers) LOOP
      IF COALESCE((v_passenger->>'is_free_child')::boolean, false) THEN
        INSERT INTO manual_ride_booking_passengers (manual_ride_booking_id, full_name, gender, age, is_free_child, seat_number)
        VALUES (v_id, v_passenger->>'full_name', nullif(v_passenger->>'gender', ''), (v_passenger->>'age')::int, true, NULL);
      ELSE
        v_paid_idx := v_paid_idx + 1;
        INSERT INTO manual_ride_booking_passengers (manual_ride_booking_id, full_name, gender, age, is_free_child, seat_number)
        VALUES (v_id, v_passenger->>'full_name', nullif(v_passenger->>'gender', ''), (v_passenger->>'age')::int, false,
          CASE WHEN p_seat_numbers IS NOT NULL AND array_length(p_seat_numbers, 1) >= v_paid_idx THEN p_seat_numbers[v_paid_idx] ELSE NULL END);
      END IF;
    END LOOP;
  END IF;

  SELECT * INTO v_fleet_staff FROM fleet_staff WHERE portal_user_id = v_portal_user_id AND fleet_id = v_vehicle.fleet_id;
  IF FOUND THEN
    SELECT * INTO v_payroll_settings FROM fleet_payroll_settings WHERE fleet_id = v_vehicle.fleet_id;
    v_commission_rate := COALESCE(v_fleet_staff.commission_amount_pkr, v_payroll_settings.default_commission_per_seat_pkr);
    IF v_commission_rate IS NOT NULL AND v_commission_rate > 0 AND COALESCE(v_payroll_settings.commission_eligibility, 'confirmed_paid') = 'confirmed_paid' THEN
      INSERT INTO fleet_staff_commissions (fleet_staff_id, manual_ride_booking_id, seats, amount_pkr)
      VALUES (v_fleet_staff.id, v_id, p_seats, v_commission_rate * p_seats);
    END IF;
  END IF;

  IF v_vehicle.commission_mode != 'monthly_lumpsum' THEN
    v_commission_pct := vehicle_commission_pct(v_vehicle.vehicle_type, v_route.classification);
    v_commission_amount := round(p_total_amount_pkr * v_commission_pct / 100, 2);
    IF v_commission_amount > 0 THEN
      v_vehicle_account := ensure_vehicle_account(v_vehicle.id);
      SELECT id INTO v_commission_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-4050' AND tenant_id = v_vehicle.tenant_id;
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
      VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
        'Marketplace commission — ' || v_route.origin || ' → ' || v_route.destination || ' counter seat sale (ticket ' || v_ticket_no || ')',
        v_commission_amount, v_commission_account, v_vehicle_account, v_vehicle.owner_name)
      RETURNING id INTO v_commission_voucher_id;
      UPDATE manual_ride_bookings SET commission_voucher_id = v_commission_voucher_id WHERE id = v_id;
      PERFORM check_seller_balance_notify('vehicle', v_vehicle.id);
    END IF;
  END IF;

  RETURN jsonb_build_object('id', v_id, 'ticket_no', v_ticket_no, 'pickup_approval_status', v_pickup_approval);
END;
$function$;

-- ============================================================
-- ITEM 5: record_manual_return_booking — same sales cutoff
-- ============================================================

CREATE OR REPLACE FUNCTION public.record_manual_return_booking(p_route_id uuid, p_travel_date date, p_seats integer, p_passenger_name character varying, p_total_amount_pkr numeric DEFAULT NULL::numeric, p_counter_id uuid DEFAULT NULL::uuid, p_passenger_mobile character varying DEFAULT NULL::character varying, p_payment_method character varying DEFAULT 'cash'::character varying, p_board_stop_id uuid DEFAULT NULL::uuid, p_seat_numbers integer[] DEFAULT NULL::integer[], p_emergency_contact_phone character varying DEFAULT NULL::character varying, p_passengers jsonb DEFAULT NULL::jsonb, p_outbound_leg_of uuid DEFAULT NULL::uuid, p_discount_pct numeric DEFAULT 0, p_discount_value numeric DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE; v_vehicle_kind varchar;
  v_stop route_stops%ROWTYPE; v_forward_fraction numeric; v_weekday int; v_available int;
  v_total decimal; v_id uuid; v_ticket_no varchar;
  v_passenger jsonb; v_paid_idx int := 0;
  v_sn int;
  v_board_city varchar; v_origin_city varchar;
  v_commission_pct decimal; v_commission_amount decimal; v_commission_account uuid; v_vehicle_account uuid; v_commission_voucher_id uuid;
  v_grace_minutes numeric; v_departure timestamptz;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_manage_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  IF NOT v_route.is_two_way THEN RAISE EXCEPTION 'This route does not run a separate return leg.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;
  IF p_discount_pct < 0 OR p_discount_pct > 100 THEN RAISE EXCEPTION 'Discount percentage must be between 0 and 100.' USING ERRCODE = 'P0001'; END IF;
  IF p_discount_value < 0 THEN RAISE EXCEPTION 'Discount amount cannot be negative.' USING ERRCODE = 'P0001'; END IF;

  v_weekday := extract(dow FROM p_travel_date)::int;
  IF NOT (v_weekday = ANY(COALESCE(v_route.return_days_of_week, v_route.days_of_week))) THEN
    RAISE EXCEPTION 'The return leg does not run on that day.' USING ERRCODE = 'P0001';
  END IF;

  -- Item 5, 2026-12-24: mirrors record_manual_booking's own guard —
  -- the return leg is just as capable of sitting "not started" for
  -- hours past its scheduled time with no cutoff at all.
  IF p_travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date
     AND v_route.return_departure_time IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM route_runs WHERE route_id = p_route_id AND direction = 'return' AND (started_at AT TIME ZONE 'Asia/Karachi')::date = p_travel_date)
  THEN
    SELECT COALESCE(value::numeric, 15) INTO v_grace_minutes FROM site_settings WHERE key = 'ghost_departure_grace_minutes' LIMIT 1;
    v_departure := (p_travel_date + v_route.return_departure_time) AT TIME ZONE 'Asia/Karachi';
    IF now() > v_departure + (v_grace_minutes * interval '1 minute') THEN
      RAISE EXCEPTION 'This return trip has not started and is past its %-minute selling window — reassign it from Dispatch, or confirm the bus genuinely departed first.', v_grace_minutes USING ERRCODE = 'P0001';
    END IF;
  END IF;

  IF p_counter_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM fleet_counters WHERE id = p_counter_id AND fleet_id = v_vehicle.fleet_id) THEN
    RAISE EXCEPTION 'That counter is not part of this vehicle''s fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF p_seats IS NULL OR p_seats <= 0 THEN RAISE EXCEPTION 'Enter at least one seat.' USING ERRCODE = 'P0001'; END IF;
  IF trim(coalesce(p_passenger_name, '')) = '' THEN RAISE EXCEPTION 'Enter the passenger''s name.' USING ERRCODE = 'P0001'; END IF;

  IF p_outbound_leg_of IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id
      WHERE mb.id = p_outbound_leg_of AND mb.direction = 'outbound' AND mb.return_leg_of IS NULL AND can_manage_vehicle(vr.vehicle_id)
    ) THEN
      RAISE EXCEPTION 'The outbound booking for this return leg was not found.' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  IF p_board_stop_id IS NOT NULL THEN
    SELECT * INTO v_stop FROM route_stops WHERE id = p_board_stop_id AND route_id = p_route_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real stop on this route.' USING ERRCODE = 'P0001'; END IF;
    v_forward_fraction := 1 - route_fraction_remaining(p_route_id, v_stop.lat, v_stop.lng);
  ELSE
    v_forward_fraction := 1;
  END IF;

  IF v_route.fare_mode = 'terminal_zone' THEN
    IF p_board_stop_id IS NOT NULL THEN
      SELECT fc.city INTO v_board_city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.id = p_board_stop_id;
    ELSE
      SELECT fc.city INTO v_board_city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.route_id = p_route_id ORDER BY rs.stop_order DESC LIMIT 1;
    END IF;
    SELECT fc.city INTO v_origin_city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.route_id = p_route_id ORDER BY rs.stop_order ASC LIMIT 1;
    v_total := COALESCE(p_total_amount_pkr, route_zone_fare_by_city(p_route_id, v_board_city, v_origin_city) * p_seats);
  ELSE
    v_total := COALESCE(p_total_amount_pkr, round(coalesce(v_route.fare_per_seat_pkr, 0) * p_seats * v_forward_fraction));
  END IF;
  v_total := GREATEST(0, round(v_total * (1 - p_discount_pct / 100.0) - p_discount_value));
  IF v_total IS NULL OR v_total < 0 THEN RAISE EXCEPTION 'Enter the fare collected.' USING ERRCODE = 'P0001'; END IF;

  v_available := return_seats_available(p_route_id, p_travel_date);
  IF p_seats > v_available THEN RAISE EXCEPTION 'Only % seat(s) left on the return leg for that date.', v_available USING ERRCODE = 'P0001'; END IF;

  SELECT vc.vehicle_kind INTO v_vehicle_kind FROM vehicle_categories vc WHERE vc.id = v_vehicle.category_id;
  IF v_vehicle_kind = 'van' THEN
    IF p_seat_numbers IS NULL OR array_length(p_seat_numbers, 1) IS DISTINCT FROM p_seats THEN
      RAISE EXCEPTION 'Pick exactly % seat(s).', p_seats USING ERRCODE = 'P0001';
    END IF;
    IF EXISTS (SELECT 1 FROM unnest(p_seat_numbers) sn WHERE sn < 1 OR sn > route_effective_seats_for_date(p_route_id, p_travel_date)) THEN
      RAISE EXCEPTION 'That seat doesn''t exist on this vehicle.' USING ERRCODE = 'P0001';
    END IF;
  ELSIF p_seat_numbers IS NOT NULL THEN
    RAISE EXCEPTION 'This vehicle doesn''t use seat numbers.' USING ERRCODE = 'P0001';
  END IF;

  v_ticket_no := generate_ticket_no();

  INSERT INTO manual_ride_bookings (
    route_id, counter_id, recorded_by_portal_user_id, travel_date, seats, passenger_name, passenger_mobile, board_stop_id,
    total_amount_pkr, payment_method, ticket_no, emergency_contact_phone, direction, return_leg_of, discount_pct, discount_value
  )
  VALUES (
    p_route_id, p_counter_id, v_portal_user_id, p_travel_date, p_seats, trim(p_passenger_name), nullif(trim(coalesce(p_passenger_mobile, '')), ''), p_board_stop_id,
    v_total, p_payment_method, v_ticket_no, nullif(trim(coalesce(p_emergency_contact_phone, '')), ''), 'return', p_outbound_leg_of, p_discount_pct, p_discount_value
  )
  RETURNING id INTO v_id;

  IF p_seat_numbers IS NOT NULL THEN
    FOREACH v_sn IN ARRAY (SELECT array_agg(x ORDER BY x) FROM unnest(p_seat_numbers) x) LOOP
      PERFORM assert_seat_segment_free(p_route_id, p_travel_date, 'return', v_sn, -1, 2000000000);
      INSERT INTO ride_booking_seat_numbers (manual_ride_booking_id, route_id, travel_date, direction, seat_number, board_order, alight_order)
      VALUES (v_id, p_route_id, p_travel_date, 'return', v_sn, -1, 2000000000);
    END LOOP;
  END IF;

  IF p_passengers IS NOT NULL THEN
    FOR v_passenger IN SELECT * FROM jsonb_array_elements(p_passengers) LOOP
      IF COALESCE((v_passenger->>'is_free_child')::boolean, false) THEN
        INSERT INTO manual_ride_booking_passengers (manual_ride_booking_id, full_name, gender, age, is_free_child, seat_number)
        VALUES (v_id, v_passenger->>'full_name', nullif(v_passenger->>'gender', ''), (v_passenger->>'age')::int, true, NULL);
      ELSE
        v_paid_idx := v_paid_idx + 1;
        INSERT INTO manual_ride_booking_passengers (manual_ride_booking_id, full_name, gender, age, is_free_child, seat_number)
        VALUES (v_id, v_passenger->>'full_name', nullif(v_passenger->>'gender', ''), (v_passenger->>'age')::int, false,
          CASE WHEN p_seat_numbers IS NOT NULL AND array_length(p_seat_numbers, 1) >= v_paid_idx THEN p_seat_numbers[v_paid_idx] ELSE NULL END);
      END IF;
    END LOOP;
  END IF;

  IF v_vehicle.commission_mode != 'monthly_lumpsum' THEN
    v_commission_pct := vehicle_commission_pct(v_vehicle.vehicle_type, v_route.classification);
    v_commission_amount := round(v_total * v_commission_pct / 100, 2);
    IF v_commission_amount > 0 THEN
      v_vehicle_account := ensure_vehicle_account(v_vehicle.id);
      SELECT id INTO v_commission_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-4050' AND tenant_id = v_vehicle.tenant_id;
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
      VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
        'Marketplace commission — ' || v_route.destination || ' → ' || v_route.origin || ' return counter seat sale (ticket ' || v_ticket_no || ')',
        v_commission_amount, v_commission_account, v_vehicle_account, v_vehicle.owner_name)
      RETURNING id INTO v_commission_voucher_id;
      UPDATE manual_ride_bookings SET commission_voucher_id = v_commission_voucher_id WHERE id = v_id;
      PERFORM check_seller_balance_notify('vehicle', v_vehicle.id);
    END IF;
  END IF;

  RETURN jsonb_build_object('id', v_id, 'ticket_no', v_ticket_no, 'total_amount_pkr', v_total);
END;
$function$;

-- ============================================================
-- ITEM 9: refund-tier cancel flow for counter bookings
-- ============================================================

ALTER TABLE manual_ride_bookings
  ADD COLUMN IF NOT EXISTS cancelled_at timestamptz,
  ADD COLUMN IF NOT EXISTS cancellation_reason text,
  ADD COLUMN IF NOT EXISTS is_late_cancellation boolean,
  ADD COLUMN IF NOT EXISTS refund_pct numeric,
  ADD COLUMN IF NOT EXISTS refund_amount_pkr numeric;

-- Shared math so the live cancel and its preview can never disagree —
-- same tiers-or-binary rule cancel_ride_booking already uses for a
-- rider's own cancellation (1153).
CREATE OR REPLACE FUNCTION public.manual_booking_cancellation_quote(p_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_booking manual_ride_bookings%ROWTYPE;
  v_route vehicle_routes%ROWTYPE;
  v_departure timestamptz;
  v_hours_before numeric;
  v_has_tiers boolean;
  v_refund_pct numeric := 100;
BEGIN
  SELECT * INTO v_booking FROM manual_ride_bookings WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = v_booking.route_id;
  IF NOT can_manage_vehicle(v_route.vehicle_id) THEN
    RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001';
  END IF;

  v_departure := (v_booking.travel_date + COALESCE(
    CASE WHEN v_booking.direction = 'return' THEN v_route.return_departure_time ELSE v_route.departure_time END, '00:00'::time
  )) AT TIME ZONE 'Asia/Karachi';
  SELECT EXISTS(SELECT 1 FROM route_refund_tiers WHERE route_id = v_route.id) INTO v_has_tiers;
  IF v_has_tiers THEN
    v_hours_before := extract(epoch FROM (v_departure - now())) / 3600;
    v_refund_pct := COALESCE(
      (SELECT refund_pct FROM route_refund_tiers WHERE route_id = v_route.id AND min_hours_before_departure <= v_hours_before ORDER BY min_hours_before_departure DESC LIMIT 1),
      0
    );
  ELSE
    v_refund_pct := CASE WHEN v_departure - now() < interval '2 hours' THEN 0 ELSE 100 END;
  END IF;

  RETURN jsonb_build_object(
    'refund_pct', v_refund_pct,
    'refund_amount_pkr', round(v_booking.total_amount_pkr * v_refund_pct / 100, 2),
    'total_amount_pkr', v_booking.total_amount_pkr
  );
END;
$function$;

DROP FUNCTION IF EXISTS public.cancel_manual_booking(uuid);

CREATE OR REPLACE FUNCTION public.cancel_manual_booking(p_id uuid, p_reason text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_booking manual_ride_bookings%ROWTYPE;
  v_commission_voucher vouchers%ROWTYPE;
  v_reversal_id uuid;
  v_quote jsonb;
  v_refund_pct numeric;
  v_refund_amount numeric;
BEGIN
  SELECT * INTO v_booking FROM manual_ride_bookings WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.id = v_booking.route_id AND can_manage_vehicle(vr.vehicle_id)) THEN
    RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001';
  END IF;
  IF v_booking.status = 'cancelled' THEN RAISE EXCEPTION 'This booking is already cancelled.' USING ERRCODE = 'P0001'; END IF;

  v_quote := manual_booking_cancellation_quote(p_id);
  v_refund_pct := (v_quote->>'refund_pct')::numeric;
  v_refund_amount := (v_quote->>'refund_amount_pkr')::numeric;

  UPDATE manual_ride_bookings SET status = 'cancelled', cancelled_at = now(), cancellation_reason = nullif(trim(coalesce(p_reason, '')), ''),
    is_late_cancellation = v_refund_pct < 100, refund_pct = v_refund_pct, refund_amount_pkr = v_refund_amount
  WHERE id = p_id;
  DELETE FROM ride_booking_seat_numbers WHERE manual_ride_booking_id = p_id;

  -- Item 9, 2026-12-24: this reversal used to always be 100% of the
  -- commission regardless of lateness — now scaled by the same
  -- refund_pct the passenger's own fare follows, and skipped entirely
  -- when the cancellation is late enough that nothing is refunded (the
  -- sale, and its commission, stand).
  IF v_booking.commission_voucher_id IS NOT NULL THEN
    SELECT * INTO v_commission_voucher FROM vouchers WHERE id = v_booking.commission_voucher_id;
    IF FOUND AND v_commission_voucher.reversed_by_voucher_id IS NULL AND v_refund_pct > 0 THEN
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name, reverses_voucher_id, reversal_reason)
      VALUES (v_commission_voucher.system, v_commission_voucher.voucher_type, (now() AT TIME ZONE 'Asia/Karachi')::date,
        (CASE WHEN v_refund_pct < 100 THEN round(v_refund_pct) || '% reversal of ' ELSE 'Reversal of ' END) || COALESCE(v_commission_voucher.voucher_no, 'voucher') || ' — counter booking cancelled',
        round(v_commission_voucher.amount_pkr * v_refund_pct / 100, 2), v_commission_voucher.to_account_id, v_commission_voucher.from_account_id, v_commission_voucher.party_name,
        v_commission_voucher.id, COALESCE(nullif(trim(p_reason), ''), 'Counter booking cancelled') || CASE WHEN v_refund_pct < 100 THEN ' (' || round(v_refund_pct) || '% refund)' ELSE '' END)
      RETURNING id INTO v_reversal_id;
      IF v_refund_pct = 100 THEN
        UPDATE vouchers SET reversed_by_voucher_id = v_reversal_id WHERE id = v_commission_voucher.id;
      END IF;
    END IF;
  END IF;

  RETURN jsonb_build_object('refund_pct', v_refund_pct, 'refund_amount_pkr', v_refund_amount, 'is_late_cancellation', v_refund_pct < 100);
END;
$function$;

-- ============================================================
-- ITEM 9: cash positions stop assuming a 100% refund on every cancel
-- ============================================================

CREATE OR REPLACE FUNCTION public.fleet_counter_cash_positions(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_result jsonb;
  v_is_owner boolean;
  v_role varchar;
  v_my_counter_id uuid;
BEGIN
  v_is_owner := EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id());
  SELECT fs.role, fs.counter_id INTO v_role, v_my_counter_id FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();

  IF NOT (
    v_is_owner
    OR fleet_staff_role_has_permission(p_fleet_id, v_role, 'cash')
    OR current_admin_permission('manage_parties')
  ) THEN
    RAISE EXCEPTION 'You do not have cash access on this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'counter_id', c.id, 'city', c.city, 'name', c.name,
    'total_collected_pkr', COALESCE(collected.amt, 0), 'total_remitted_pkr', COALESCE(remitted.amt, 0),
    'cash_in_hand_pkr', COALESCE(collected.amt, 0) - COALESCE(remitted.amt, 0)
  ) ORDER BY c.city), '[]'::jsonb) INTO v_result
  FROM fleet_counters c
  LEFT JOIN LATERAL (
    -- Item 9, 2026-12-24: a cancelled booking used to drop out of this
    -- sum entirely (same as if a full refund had been handed back,
    -- every time) — now it leaves behind whatever wasn't refunded.
    -- refund_amount_pkr IS NULL only for bookings cancelled before this
    -- migration, where "assume full refund" is the pre-existing behavior
    -- being preserved exactly, not a retroactive change.
    SELECT SUM(CASE
      WHEN mb.status = 'confirmed' THEN mb.total_amount_pkr
      WHEN mb.status = 'cancelled' THEN mb.total_amount_pkr - COALESCE(mb.refund_amount_pkr, mb.total_amount_pkr)
      ELSE 0
    END) AS amt
    FROM manual_ride_bookings mb
    WHERE mb.counter_id = c.id AND mb.payment_method = 'cash' AND mb.status IN ('confirmed', 'cancelled')
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r.amount_pkr) AS amt FROM fleet_counter_remittances r WHERE r.counter_id = c.id AND r.status = 'confirmed') remitted ON true
  WHERE c.fleet_id = p_fleet_id
    AND (v_is_owner OR current_admin_permission('manage_parties') OR v_role = 'accountant' OR c.id = v_my_counter_id);
  RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.fleet_vehicle_cash_positions(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_result jsonb; v_role varchar;
BEGIN
  SELECT fs.role INTO v_role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
  IF NOT (
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
    OR v_role = 'accountant'
    OR current_admin_permission('manage_parties')
  ) THEN
    RAISE EXCEPTION 'You do not have cash access on this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'vehicle_id', v.id, 'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type, 'vehicle_number', v.vehicle_number,
    'total_collected_pkr', COALESCE(collected.amt, 0), 'total_remitted_pkr', COALESCE(remitted.amt, 0),
    'cash_in_hand_pkr', COALESCE(collected.amt, 0) - COALESCE(remitted.amt, 0)
  ) ORDER BY v.owner_name), '[]'::jsonb) INTO v_result
  FROM vehicles v
  LEFT JOIN LATERAL (
    SELECT
      COALESCE((SELECT SUM(rb.total_amount_pkr) FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id
        WHERE vr.vehicle_id = v.id AND rb.announced_method = 'cash' AND rb.status = 'confirmed'), 0)
      -- Item 9: same refund-aware treatment as fleet_counter_cash_
      -- positions above, for a driver-sold (counter_id IS NULL) manual
      -- booking.
      + COALESCE((SELECT SUM(CASE
          WHEN mb.status = 'confirmed' OR mb.status = 'no_show' THEN mb.total_amount_pkr
          WHEN mb.status = 'cancelled' THEN mb.total_amount_pkr - COALESCE(mb.refund_amount_pkr, mb.total_amount_pkr)
          ELSE 0
        END) FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id
        WHERE vr.vehicle_id = v.id AND mb.payment_method = 'cash' AND mb.status IN ('confirmed', 'no_show', 'cancelled') AND mb.counter_id IS NULL), 0)
    AS amt
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r.amount_pkr) AS amt FROM vehicle_cash_remittances r WHERE r.vehicle_id = v.id) remitted ON true
  WHERE v.fleet_id = p_fleet_id AND v.is_active;
  RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.fleet_pl_report(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_vehicles jsonb := '[]'::jsonb;
  v_fleet_today_profit decimal := 0; v_fleet_month_profit decimal := 0;
  v_cash_in_counters decimal := 0; v_cash_with_drivers decimal := 0;
  r record; v_summary jsonb; v_today_exp decimal; v_month_exp decimal;
BEGIN
  IF NOT fleet_viewer_is_owner_or_accountant(p_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can view this report.' USING ERRCODE = 'P0001';
  END IF;

  FOR r IN SELECT v.id, v.owner_name, v.vehicle_type, v.vehicle_number FROM vehicles v WHERE v.fleet_id = p_fleet_id AND v.is_active
  LOOP
    v_summary := vehicle_dashboard_summary(r.id);

    SELECT COALESCE(SUM(amount_pkr) FILTER (WHERE expense_date = v_today), 0),
           COALESCE(SUM(amount_pkr) FILTER (WHERE date_trunc('month', expense_date) = date_trunc('month', v_today)), 0)
      INTO v_today_exp, v_month_exp FROM vehicle_expenses WHERE vehicle_id = r.id;

    v_vehicles := v_vehicles || jsonb_build_object(
      'vehicle_id', r.id, 'owner_name', r.owner_name, 'vehicle_type', r.vehicle_type, 'vehicle_number', r.vehicle_number,
      'today_earnings_pkr', v_summary->'today_earnings_pkr', 'today_expenses_pkr', v_today_exp,
      'today_profit_pkr', (v_summary->>'today_earnings_pkr')::decimal - v_today_exp,
      'month_earnings_pkr', v_summary->'month_earnings_pkr', 'month_expenses_pkr', v_month_exp,
      'month_profit_pkr', (v_summary->>'month_earnings_pkr')::decimal - v_month_exp,
      'wallet_balance_pkr', v_summary->'balance_pkr'
    );
    v_fleet_today_profit := v_fleet_today_profit + (v_summary->>'today_earnings_pkr')::decimal - v_today_exp;
    v_fleet_month_profit := v_fleet_month_profit + (v_summary->>'month_earnings_pkr')::decimal - v_month_exp;
  END LOOP;

  -- Same formula fleet_counter_cash_positions uses per-counter, summed
  -- fleet-wide (now refund-aware too, item 9).
  SELECT COALESCE(SUM(collected.amt), 0) - COALESCE(SUM(remitted.amt), 0) INTO v_cash_in_counters
  FROM fleet_counters c
  LEFT JOIN LATERAL (
    SELECT SUM(CASE
      WHEN mb.status = 'confirmed' THEN mb.total_amount_pkr
      WHEN mb.status = 'cancelled' THEN mb.total_amount_pkr - COALESCE(mb.refund_amount_pkr, mb.total_amount_pkr)
      ELSE 0
    END) AS amt
    FROM manual_ride_bookings mb
    WHERE mb.counter_id = c.id AND mb.payment_method = 'cash' AND mb.status IN ('confirmed', 'cancelled')
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r2.amount_pkr) AS amt FROM fleet_counter_remittances r2 WHERE r2.counter_id = c.id AND r2.status = 'confirmed') remitted ON true
  WHERE c.fleet_id = p_fleet_id;

  -- Same formula fleet_vehicle_cash_positions uses per-vehicle, summed
  -- fleet-wide (now refund-aware too, item 9).
  SELECT COALESCE(SUM(collected.amt), 0) - COALESCE(SUM(remitted.amt), 0) INTO v_cash_with_drivers
  FROM vehicles v
  LEFT JOIN LATERAL (
    SELECT
      COALESCE((SELECT SUM(rb.total_amount_pkr) FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id
        WHERE vr.vehicle_id = v.id AND rb.announced_method = 'cash' AND rb.status = 'confirmed'), 0)
      + COALESCE((SELECT SUM(CASE
          WHEN mb.status = 'confirmed' OR mb.status = 'no_show' THEN mb.total_amount_pkr
          WHEN mb.status = 'cancelled' THEN mb.total_amount_pkr - COALESCE(mb.refund_amount_pkr, mb.total_amount_pkr)
          ELSE 0
        END) FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id
        WHERE vr.vehicle_id = v.id AND mb.payment_method = 'cash' AND mb.status IN ('confirmed', 'no_show', 'cancelled') AND mb.counter_id IS NULL), 0)
    AS amt
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r3.amount_pkr) AS amt FROM vehicle_cash_remittances r3 WHERE r3.vehicle_id = v.id) remitted ON true
  WHERE v.fleet_id = p_fleet_id AND v.is_active;

  RETURN jsonb_build_object(
    'vehicles', v_vehicles, 'fleet_today_profit_pkr', v_fleet_today_profit, 'fleet_month_profit_pkr', v_fleet_month_profit,
    'cash_in_counters_pkr', v_cash_in_counters, 'cash_with_drivers_pkr', v_cash_with_drivers
  );
END;
$function$;
