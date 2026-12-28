-- Migration 1309, Part J item 1 (overnight order Dec 28, "New features"
-- list): "SMS/WhatsApp ticket and reminder (build behind a provider
-- setting, no real sends)".
--
-- No SMS/WhatsApp Business API account exists anywhere in this project
-- (nativeWhatsApp.ts is a USER-initiated "share this file to WhatsApp"
-- flow for a donor receipt — a tap-to-attach helper, not a business-
-- initiated automated message, and not reusable here). "No real sends"
-- is explicit in the order text, so this is built as a real, durable
-- log of what WOULD be sent, gated by a provider setting that defaults
-- off — not a fake provider that pretends to call an API. No code path
-- anywhere in this migration makes an outbound network call. Wiring a
-- real worker that reads 'queued' rows here and actually calls Twilio/
-- WhatsApp Business API is the next step once a real account exists —
-- explicitly not attempted tonight, there being nothing real to test
-- it against.
--
-- Two trigger points, matching "ticket and reminder" exactly:
-- 1. place_ride_booking (true-latest body: 1304) — one line added
--    right before its existing final RETURN, enqueueing a ticket-
--    confirmation message. CREATE OR REPLACE below is the FULL verbatim
--    1304 body with only that one addition — this function's signature
--    has changed release to release (most recently 1298/1299 adding
--    p_seat_type/p_passenger_genders), so this copies the real current
--    body rather than risk dropping a param most other call sites
--    already pass.
-- 2. run_departure_reminder_sweep — new, standalone, does not touch any
--    existing function. Scheduled the same way run_route_proximity_
--    alerts (857) and run_ghost_departure_sweep (968) already are.
--
-- Dedup for the reminder sweep reuses notification_dispatch_log itself
-- (NOT EXISTS a prior row for this ref_id) rather than adding a new
-- column to ride_bookings — no schema change to that table tonight.

CREATE TABLE IF NOT EXISTS notification_dispatch_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  channel varchar NOT NULL CHECK (channel IN ('sms', 'whatsapp')),
  event_type varchar NOT NULL,
  recipient_mobile varchar NOT NULL,
  ref_type varchar,
  ref_id uuid,
  body text NOT NULL,
  status varchar NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'skipped_disabled')),
  tenant_id uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS notification_dispatch_log_created_idx ON notification_dispatch_log(created_at DESC);
CREATE INDEX IF NOT EXISTS notification_dispatch_log_ref_idx ON notification_dispatch_log(ref_type, ref_id);
ALTER TABLE notification_dispatch_log ENABLE ROW LEVEL SECURITY;
CREATE POLICY "notification_dispatch_log_admin_read" ON notification_dispatch_log FOR SELECT TO authenticated
  USING (current_admin_permission('manage_parties'));
-- No INSERT/UPDATE/DELETE policy — SECURITY DEFINER helper only.

CREATE OR REPLACE FUNCTION public.enqueue_notification_dispatch(p_channel varchar, p_event_type varchar, p_recipient_mobile varchar, p_ref_type varchar, p_ref_id uuid, p_body text, p_tenant_id uuid DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_enabled boolean;
BEGIN
  IF p_recipient_mobile IS NULL THEN RETURN; END IF;
  -- Scalar subquery, not `FROM site_settings WHERE key = ... LIMIT 1`
  -- — this key has never been seeded, and that shape silently leaves
  -- v_enabled NULL forever instead of falling back to false (the exact
  -- "missing row defeats COALESCE" trap documented in 956/1171).
  SELECT COALESCE((SELECT value::boolean FROM site_settings WHERE key = 'sms_whatsapp_notifications_enabled' LIMIT 1), false) INTO v_enabled;
  INSERT INTO notification_dispatch_log (channel, event_type, recipient_mobile, ref_type, ref_id, body, status, tenant_id)
  VALUES (p_channel, p_event_type, p_recipient_mobile, p_ref_type, p_ref_id, p_body, CASE WHEN v_enabled THEN 'queued' ELSE 'skipped_disabled' END, p_tenant_id);
END;
$$;
REVOKE ALL ON FUNCTION enqueue_notification_dispatch(varchar, varchar, varchar, varchar, uuid, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION enqueue_notification_dispatch(varchar, varchar, varchar, varchar, uuid, text, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.place_ride_booking(p_route_id uuid, p_travel_date date, p_seats integer, p_method character varying, p_proof_url text, p_board_stop_id uuid DEFAULT NULL::uuid, p_alight_stop_id uuid DEFAULT NULL::uuid, p_seat_numbers integer[] DEFAULT NULL::integer[], p_board_lat numeric DEFAULT NULL::numeric, p_board_lng numeric DEFAULT NULL::numeric, p_passenger_name character varying DEFAULT NULL::character varying, p_passenger_mobile character varying DEFAULT NULL::character varying, p_trip_group_id uuid DEFAULT NULL::uuid, p_seat_type character varying DEFAULT NULL::character varying, p_passenger_genders character varying[] DEFAULT NULL::character varying[])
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
  v_commission_account uuid;
  v_commission_voucher_id uuid;
  v_board_stop route_stops%ROWTYPE;
  v_alight_stop route_stops%ROWTYPE;
  v_segment_fraction numeric := 1;
  v_is_catch boolean := false;
  v_catch_expires_at timestamptz;
  v_feas jsonb;
  v_lo int; v_hi int; v_sn int; v_i int; v_gender varchar;
  v_board_city varchar; v_alight_city varchar;
  v_status varchar;
  v_seat_accepted_at timestamptz;
  v_hold_expires_at timestamptz;
  v_pair_fare numeric; v_mid_rate numeric; v_is_round_trip boolean := false; v_discount_pct numeric := 0;
  v_not_run_reason text;
  v_conflict record; v_my_seat int; v_my_portal_user_id uuid; v_other_seat int; v_other_portal_user_id uuid;
  v_fleet_allows_unpaid boolean; v_open_unpaid_count int;
  v_ladies_warning_seats int[] := '{}'::int[];
  v_notify_mobile varchar;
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

  IF NOT v_is_catch AND p_board_stop_id IS NULL AND p_travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date
     AND v_route.departure_time IS NOT NULL
     AND now() > ((p_travel_date + v_route.departure_time) AT TIME ZONE 'Asia/Karachi') - interval '15 minutes'
  THEN
    RAISE EXCEPTION 'Today''s % departure at % closes to new bookings 15 minutes before departure — pick a different date, book from a later stop, or use "Catch this ride" if the bus is genuinely still on the road.',
      v_route.origin, to_char(v_route.departure_time, 'HH12:MI AM') USING ERRCODE = 'P0001';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_route_id::text || p_travel_date::text || 'outbound', 0));

  v_available := route_seats_available(p_route_id, p_travel_date);
  IF p_seats > v_available THEN
    RAISE EXCEPTION 'Only % seat(s) left on that date.', v_available USING ERRCODE = 'P0001';
  END IF;

  IF p_seat_type IS NOT NULL AND p_seat_type NOT IN ('window', 'aisle', 'ladies') THEN
    RAISE EXCEPTION 'Not a valid seat type.' USING ERRCODE = 'P0001';
  END IF;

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
      v_per_seat := round(haversine_km(v_board_stop.lat::numeric, v_board_stop.lng::numeric, v_alight_stop.lat::numeric, v_alight_stop.lng::numeric) * v_mid_rate);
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
    SELECT allow_pay_at_boarding INTO v_fleet_allows_unpaid FROM fleets WHERE id = v_vehicle.fleet_id;
    IF NOT COALESCE(v_fleet_allows_unpaid, false) THEN
      RAISE EXCEPTION 'Pay at boarding is not available on this route. Pay online, or book at the terminal instead.' USING ERRCODE = 'P0001';
    END IF;
    IF p_seats > 4 THEN
      RAISE EXCEPTION 'Pay-at-boarding holds are limited to 4 seats — pay online or book at the terminal for more.' USING ERRCODE = 'P0001';
    END IF;
    SELECT count(*) INTO v_open_unpaid_count FROM ride_bookings WHERE portal_user_id = v_portal_user_id AND status = 'reserved_unpaid';
    IF v_open_unpaid_count >= 2 THEN
      RAISE EXCEPTION 'You already have 2 unpaid seat holds open — pay or cancel one before reserving another.' USING ERRCODE = 'P0001';
    END IF;
    IF EXISTS (SELECT 1 FROM ride_bookings WHERE portal_user_id = v_portal_user_id AND route_id = p_route_id AND travel_date = p_travel_date AND status = 'reserved_unpaid') THEN
      RAISE EXCEPTION 'You already have an unpaid seat hold on this trip.' USING ERRCODE = 'P0001';
    END IF;
    v_status := 'reserved_unpaid'; v_seat_accepted_at := NULL; v_hold_expires_at := NULL;
  ELSIF p_proof_url IS NOT NULL THEN
    v_status := 'announced'; v_seat_accepted_at := NULL;
    v_hold_expires_at := GREATEST(now() + interval '10 minutes', LEAST(
      now() + interval '2 hours',
      COALESCE((p_travel_date + v_route.departure_time) AT TIME ZONE 'Asia/Karachi' - interval '3 hours', now() + interval '2 hours')
    ));
  ELSE
    v_status := 'announced'; v_seat_accepted_at := NULL; v_hold_expires_at := NULL;
  END IF;

  IF p_seat_numbers IS NOT NULL THEN
    v_i := 0;
    FOREACH v_sn IN ARRAY p_seat_numbers LOOP
      v_i := v_i + 1;
      v_gender := CASE WHEN p_passenger_genders IS NOT NULL AND v_i <= array_length(p_passenger_genders, 1)
        THEN nullif(trim(p_passenger_genders[v_i]), '') ELSE NULL END;
      IF ladies_seat_violation(v_vehicle.id, v_sn, v_gender) THEN
        v_ladies_warning_seats := array_append(v_ladies_warning_seats, v_sn);
      END IF;
    END LOOP;
  END IF;

  INSERT INTO ride_bookings (route_id, portal_user_id, travel_date, seats, total_amount_pkr, status, announced_amount_pkr, announced_method, announced_proof_url, announced_at, board_stop_id, alight_stop_id, is_mid_route_catch, catch_request_expires_at, ticket_no, passenger_name, passenger_mobile, trip_group_id, seat_accepted_at, payment_hold_expires_at, confirmed_at, seat_type)
  VALUES (p_route_id, v_portal_user_id, p_travel_date, p_seats, v_total, v_status, v_total, p_method, p_proof_url, now(), p_board_stop_id, p_alight_stop_id, v_is_catch, v_catch_expires_at, v_ticket_no, nullif(trim(p_passenger_name), ''), nullif(trim(p_passenger_mobile), ''), p_trip_group_id, v_seat_accepted_at, v_hold_expires_at, CASE WHEN v_status = 'confirmed' THEN now() ELSE NULL END, p_seat_type)
  RETURNING id INTO v_booking_id;

  IF p_seat_numbers IS NOT NULL THEN
    v_lo := seat_stop_order(p_board_stop_id, -1);
    v_hi := seat_stop_order(p_alight_stop_id, 2000000000);
    v_i := 0;
    FOREACH v_sn IN ARRAY p_seat_numbers LOOP
      v_i := v_i + 1;
      v_gender := CASE WHEN p_passenger_genders IS NOT NULL AND v_i <= array_length(p_passenger_genders, 1)
        THEN nullif(trim(p_passenger_genders[v_i]), '') ELSE NULL END;
      PERFORM assert_seat_segment_free(p_route_id, p_travel_date, 'outbound', v_sn, v_lo, v_hi);
      INSERT INTO ride_booking_seat_numbers (ride_booking_id, route_id, travel_date, direction, seat_number, board_order, alight_order, gender)
      VALUES (v_booking_id, p_route_id, p_travel_date, 'outbound', v_sn, v_lo, v_hi, v_gender);
    END LOOP;
  END IF;

  IF v_is_catch THEN
    INSERT INTO ride_booking_catch_locations (ride_booking_id, lat, lng) VALUES (v_booking_id, p_board_lat, p_board_lng);
  END IF;

  IF v_status = 'confirmed' THEN
    INSERT INTO route_participants (route_id, portal_user_id, is_active)
    VALUES (p_route_id, v_portal_user_id, true)
    ON CONFLICT (route_id, portal_user_id) DO UPDATE SET is_active = true;

    IF v_vehicle.commission_mode = 'per_order' AND v_expected_commission > 0 THEN
      SELECT id INTO v_commission_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-4050' AND tenant_id = v_vehicle.tenant_id;
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
      VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
        'Marketplace commission — ' || v_route.origin || ' → ' || v_route.destination || ' ride (pay at boarding)', v_expected_commission, v_commission_account, ensure_vehicle_account(v_vehicle.id), v_vehicle.owner_name)
      RETURNING id INTO v_commission_voucher_id;
      UPDATE ride_bookings SET commission_voucher_id = v_commission_voucher_id WHERE id = v_booking_id;
    END IF;
  END IF;

  IF array_length(v_ladies_warning_seats, 1) > 0 THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
    SELECT rec.portal_user_id, 'ladies_seat_warning', 'Ladies seat booked by another gender', 'خواتین کی نشست پر دوسری جنس کی بکنگ',
      'Seat(s) ' || array_to_string(v_ladies_warning_seats, ', ') || ' on ' || v_route.origin || ' → ' || v_route.destination || ' (' || to_char(p_travel_date, 'DD Mon') || ') are marked ladies-only but were booked for a different gender. Not blocked — just a heads-up.',
      to_char(p_travel_date, 'DD Mon') || ' کو ' || COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' پر نشست(یں) ' || array_to_string(v_ladies_warning_seats, '، ') || ' خواتین کے لیے مخصوص ہیں لیکن دوسری جنس کے لیے بک ہوئیں۔ روکا نہیں گیا — صرف اطلاع ہے۔',
      '/portal/fleet/bookings?route=' || p_route_id, v_vehicle.tenant_id
    FROM fleet_ops_recipients(p_route_id) rec;
  END IF;

  IF p_seat_numbers IS NOT NULL AND p_passenger_genders IS NOT NULL THEN
    FOR v_conflict IN
      SELECT DISTINCT ON (c.portal_user_id, c.other_portal_user_id) c.*
      FROM route_seat_adjacency_conflicts(p_route_id, p_travel_date, 'outbound') c
      WHERE c.booking_id = v_booking_id OR c.other_booking_id = v_booking_id
    LOOP
      v_my_seat := CASE WHEN v_conflict.booking_id = v_booking_id THEN v_conflict.seat_number ELSE v_conflict.other_seat_number END;
      v_my_portal_user_id := CASE WHEN v_conflict.booking_id = v_booking_id THEN v_conflict.portal_user_id ELSE v_conflict.other_portal_user_id END;
      v_other_seat := CASE WHEN v_conflict.booking_id = v_booking_id THEN v_conflict.other_seat_number ELSE v_conflict.seat_number END;
      v_other_portal_user_id := CASE WHEN v_conflict.booking_id = v_booking_id THEN v_conflict.other_portal_user_id ELSE v_conflict.portal_user_id END;

      IF v_my_portal_user_id IS NOT NULL THEN
        INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
        VALUES (v_my_portal_user_id, 'seat_gender_adjacency_notice', 'Seating notice', 'نشست سے متعلق اطلاع',
          'Your seat ' || v_my_seat || ' is next to seat ' || v_other_seat || ', booked by someone travelling alone of the opposite gender. This is just a heads-up — your booking is unaffected.',
          'آپ کی نشست ' || v_my_seat || ' نشست ' || v_other_seat || ' کے ساتھ ہے، جو مخالف جنس کے تنہا مسافر نے بک کی ہے۔ یہ محض اطلاع ہے — آپ کی بکنگ متاثر نہیں ہوئی۔',
          '/portal/marketplace/trips');
      END IF;
      IF v_other_portal_user_id IS NOT NULL THEN
        INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
        VALUES (v_other_portal_user_id, 'seat_gender_adjacency_notice', 'Seating notice', 'نشست سے متعلق اطلاع',
          'A new booking was made in seat ' || v_my_seat || ', next to your seat ' || v_other_seat || '. That passenger is travelling alone and is the opposite gender. This is just a heads-up — your booking is unaffected.',
          'نشست ' || v_my_seat || ' پر نئی بکنگ ہوئی، جو آپ کی نشست ' || v_other_seat || ' کے ساتھ ہے۔ وہ مسافر تنہا سفر کر رہا ہے اور مخالف جنس کا ہے۔ یہ محض اطلاع ہے — آپ کی بکنگ متاثر نہیں ہوئی۔',
          '/portal/marketplace/trips');
      END IF;
      IF v_vehicle.portal_user_id IS NOT NULL OR true THEN
        INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
        SELECT rec.portal_user_id, 'seat_gender_adjacency_notice', 'Mixed-gender adjacent seats', 'مخلوط جنس ملحقہ نشستیں',
          'Seats ' || LEAST(v_my_seat, v_other_seat) || ' and ' || GREATEST(v_my_seat, v_other_seat) || ' on ' || v_route.origin || ' → ' || v_route.destination || ' (' || to_char(p_travel_date, 'DD Mon') || ') are adjacent, single-traveller, opposite-gender bookings. Heads-up only — no action needed unless a rider asks to move.',
          to_char(p_travel_date, 'DD Mon') || ' کو ' || COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' پر نشستیں ' || LEAST(v_my_seat, v_other_seat) || ' اور ' || GREATEST(v_my_seat, v_other_seat) || ' ملحقہ، تنہا مسافر، مخالف جنس بکنگز ہیں۔ صرف اطلاع ہے۔',
          '/portal/fleet/bookings?route=' || p_route_id, v_vehicle.tenant_id
        FROM fleet_ops_recipients(p_route_id) rec;
      END IF;
    END LOOP;
  END IF;

  IF v_vehicle.portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_vehicle.portal_user_id,
      CASE WHEN v_is_catch THEN 'route_catch_request' WHEN v_status = 'reserved_unpaid' THEN 'route_seat_held_unpaid' WHEN v_status = 'confirmed' THEN 'route_seat_booked_pay_at_boarding' ELSE 'route_seat_booked' END,
      CASE WHEN v_is_catch THEN 'Someone is trying to catch your ride' WHEN v_status = 'reserved_unpaid' THEN 'Seat held — unpaid' WHEN v_status = 'confirmed' THEN 'New seat booked — pay at boarding' ELSE 'New seat booked — confirm once paid' END,
      CASE WHEN v_is_catch THEN 'کوئی آپ کا سفر پکڑنا چاہتا ہے' WHEN v_status = 'reserved_unpaid' THEN 'نشست محفوظ — ادائیگی باقی' WHEN v_status = 'confirmed' THEN 'نئی نشست بک ہوئی — سوار ہوتے وقت ادائیگی' ELSE 'نئی نشست بک ہوئی — تصدیق کریں' END,
      (CASE WHEN v_is_catch THEN p_seats || ' seat(s) requested near your current position — view their live location before accepting.'
        WHEN v_status = 'reserved_unpaid' THEN p_seats || ' seat(s) held for ' || to_char(p_travel_date, 'DD Mon') || ' — Rs ' || round(v_total) || '. Not yet paid — this hold releases automatically if unpaid 30 minutes before departure.'
        WHEN v_status = 'confirmed' THEN p_seats || ' seat(s) for ' || to_char(p_travel_date, 'DD Mon') || ' — Rs ' || round(v_total) || '. They''ll pay at boarding — mark it collected once you have the fare.'
        ELSE p_seats || ' seat(s) for ' || to_char(p_travel_date, 'DD Mon') || ' — Rs ' || round(v_total) || '. Confirm their seat once they''ve paid you directly, to add them to your ride group.' END)
        || ' Ticket ' || v_ticket_no || '.',
      (CASE WHEN v_is_catch THEN p_seats || ' نشست(یں) آپ کی موجودہ پوزیشن کے قریب درخواست کی گئیں — قبول کرنے سے پہلے ان کی براہ راست لوکیشن دیکھیں۔'
        WHEN v_status = 'reserved_unpaid' THEN p_seats || ' نشست(یں) ' || to_char(p_travel_date, 'DD Mon') || ' کے لیے محفوظ — روپے ' || round(v_total) || '۔ ابھی ادائیگی نہیں ہوئی — روانگی سے 30 منٹ پہلے تک ادا نہ ہونے پر یہ خودکار طور پر خالی ہو جائے گی۔'
        WHEN v_status = 'confirmed' THEN p_seats || ' نشست(یں) ' || to_char(p_travel_date, 'DD Mon') || ' کے لیے — روپے ' || round(v_total) || '۔ سوار ہوتے وقت ادائیگی ہوگی — رقم ملنے پر وصول شدہ نشان لگائیں۔'
        ELSE p_seats || ' نشست(یں) ' || to_char(p_travel_date, 'DD Mon') || ' کے لیے — روپے ' || round(v_total) || '۔ براہ راست ادائیگی ملنے پر ان کی نشست کی تصدیق کریں تاکہ وہ آپ کے سفری گروپ میں شامل ہو جائیں۔' END)
        || ' ٹکٹ ' || v_ticket_no || '۔',
      '/portal/my-vehicle/routes');
  END IF;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
  SELECT rec.portal_user_id, 'route_new_booking', 'New booking', 'نئی بکنگ',
    p_seats || ' seat(s) booked on ' || v_route.origin || ' → ' || v_route.destination || ' for ' || to_char(p_travel_date, 'DD Mon') || ' — Rs ' || round(v_total) || '. Ticket ' || v_ticket_no || '.',
    to_char(p_travel_date, 'DD Mon') || ' کے لیے ' || COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination)
      || ' پر ' || p_seats || ' نشست(یں) بک ہوئیں — روپے ' || round(v_total) || '۔ ٹکٹ ' || v_ticket_no || '۔',
    '/portal/fleet/bookings?route=' || p_route_id, v_vehicle.tenant_id
  FROM fleet_ops_recipients(p_route_id) rec
  WHERE rec.portal_user_id IS DISTINCT FROM v_vehicle.portal_user_id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
  VALUES (v_portal_user_id,
    CASE WHEN v_status = 'confirmed' THEN 'ride_booking_confirmed' WHEN v_status = 'reserved_unpaid' THEN 'ride_booking_held_unpaid' ELSE 'ride_booking_pending' END,
    CASE WHEN v_status = 'confirmed' THEN 'Seat confirmed — pay at boarding' WHEN v_status = 'reserved_unpaid' THEN 'Seat held — payment due at boarding' ELSE 'Seat booked — not confirmed yet' END,
    CASE WHEN v_status = 'confirmed' THEN 'نشست کنفرم — سوار ہوتے وقت ادائیگی' WHEN v_status = 'reserved_unpaid' THEN 'نشست محفوظ — ادائیگی باقی — سوار ہوتے وقت ادا کریں' ELSE 'نشست بک — ابھی کنفرم نہیں ہوئی' END,
    (CASE WHEN v_status = 'confirmed' THEN 'Your seat is confirmed. Pay the fare when you board — live map, chat and boarding are already open.'
      WHEN v_status = 'reserved_unpaid' THEN 'Your seat is held, not yet confirmed. Pay the fare when you board to confirm it — the live map, chat and QR unlock once paid or boarded. This hold releases automatically if still unpaid 30 minutes before departure.'
      WHEN p_proof_url IS NOT NULL THEN 'Your transfer is awaiting the owner or accountant''s approval — usually within 2 hours, and always before 3 hours ahead of departure. You''ll be notified either way.'
      ELSE 'Pay the driver directly to confirm this seat. Until the driver confirms your payment, another paying rider could take it, and you won''t yet see the live map/chat/group for this ride.' END)
      || ' Ticket ' || v_ticket_no || '.'
      || (CASE WHEN p_seat_type IS NOT NULL THEN ' Seat preference: ' || p_seat_type || '.' ELSE '' END),
    (CASE WHEN v_status = 'confirmed' THEN 'آپ کی نشست کنفرم ہو گئی ہے۔ سوار ہوتے وقت کرایہ ادا کریں — لائیو نقشہ، چیٹ اور بورڈنگ پہلے سے کھلے ہیں۔'
      WHEN v_status = 'reserved_unpaid' THEN 'آپ کی نشست محفوظ ہے، ابھی کنفرم نہیں ہوئی۔ سوار ہوتے وقت کرایہ ادا کر کے اسے کنفرم کریں — ادائیگی یا سوار ہونے کے بعد لائیو نقشہ، چیٹ اور QR کھلیں گے۔ روانگی سے 30 منٹ پہلے تک ادا نہ ہونے پر یہ خودکار طور پر خالی ہو جائے گی۔'
      WHEN p_proof_url IS NOT NULL THEN 'آپ کی ٹرانسفر مالک یا اکاؤنٹنٹ کی منظوری کا انتظار کر رہی ہے — عام طور پر 2 گھنٹے میں، اور روانگی سے 3 گھنٹے پہلے تک ضرور۔ ہر صورت میں آپ کو مطلع کیا جائے گا۔'
      ELSE 'یہ نشست پکی کرنے کے لیے ڈرائیور کو براہ راست ادائیگی کریں۔ جب تک ڈرائیور آپ کی ادائیگی کی تصدیق نہ کرے، کوئی اور ادائیگی کرنے والا مسافر یہ نشست لے سکتا ہے، اور آپ کو ابھی اس سفر کا لائیو نقشہ/چیٹ/گروپ نظر نہیں آئے گا۔' END)
      || ' ٹکٹ ' || v_ticket_no || '۔'
      || (CASE WHEN p_seat_type = 'window' THEN ' نشست کی ترجیح: کھڑکی۔' WHEN p_seat_type = 'aisle' THEN ' نشست کی ترجیح: راہداری۔' WHEN p_seat_type = 'ladies' THEN ' نشست کی ترجیح: خواتین کی نشست۔' WHEN p_seat_type IS NOT NULL THEN ' نشست کی ترجیح: ' || p_seat_type || '۔' ELSE '' END),
    '/portal/marketplace/trips');

  -- Part J item 1: WhatsApp/SMS "ticket" message, behind the provider
  -- setting (enqueue_notification_dispatch itself decides queued vs.
  -- skipped_disabled — no real send either way). Fires regardless of
  -- v_status since a ticket number exists the moment this booking is
  -- created, not only once it's fully confirmed — matches the in-app
  -- notification immediately above, which does the same.
  v_notify_mobile := COALESCE(nullif(trim(p_passenger_mobile), ''), (SELECT mobile FROM portal_users WHERE id = v_portal_user_id));
  PERFORM enqueue_notification_dispatch('whatsapp', 'ride_ticket_confirmed', v_notify_mobile, 'ride_booking', v_booking_id,
    'Your ticket ' || v_ticket_no || ' for ' || v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(p_travel_date, 'DD Mon') || ' is booked.',
    v_vehicle.tenant_id);

  RETURN jsonb_build_object('booking_id', v_booking_id, 'total', v_total, 'is_mid_route_catch', v_is_catch, 'ticket_no', v_ticket_no, 'status', v_status, 'round_trip_discount_applied', v_is_round_trip, 'seat_type', p_seat_type, 'payment_hold_expires_at', v_hold_expires_at, 'ladies_seat_warning_seats', to_jsonb(v_ladies_warning_seats));
END;
$function$;

-- New, standalone — does not touch any existing function. Fires a
-- WhatsApp/SMS "departure reminder" once per booking, inside a
-- configurable window before scheduled departure, deduped against
-- notification_dispatch_log itself rather than a new ride_bookings
-- column.
CREATE OR REPLACE FUNCTION public.run_departure_reminder_sweep() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE
  v_window_min numeric;
  r record;
BEGIN
  SELECT COALESCE((SELECT value::numeric FROM site_settings WHERE key = 'departure_reminder_minutes_before' LIMIT 1), 60) INTO v_window_min;

  FOR r IN
    SELECT rb.id AS booking_id, rb.ticket_no, rb.passenger_mobile, rb.portal_user_id,
      vr.origin, vr.destination, v.tenant_id
    FROM ride_bookings rb
    JOIN vehicle_routes vr ON vr.id = rb.route_id
    JOIN vehicles v ON v.id = vr.vehicle_id
    WHERE rb.direction = 'outbound' AND rb.travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date
      AND rb.status IN ('announced', 'confirmed', 'reserved_unpaid')
      AND vr.departure_time IS NOT NULL
      AND now() BETWEEN ((rb.travel_date + vr.departure_time) AT TIME ZONE 'Asia/Karachi' - (v_window_min * interval '1 minute'))
        AND ((rb.travel_date + vr.departure_time) AT TIME ZONE 'Asia/Karachi')
      AND NOT EXISTS (SELECT 1 FROM notification_dispatch_log d WHERE d.ref_type = 'ride_booking_reminder' AND d.ref_id = rb.id)
  LOOP
    PERFORM enqueue_notification_dispatch('whatsapp', 'ride_departure_reminder',
      COALESCE(nullif(trim(r.passenger_mobile), ''), (SELECT mobile FROM portal_users WHERE id = r.portal_user_id)),
      'ride_booking_reminder', r.booking_id,
      'Reminder: your bus for ' || r.origin || ' → ' || r.destination || ' departs soon. Ticket ' || r.ticket_no || '.',
      r.tenant_id);
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION run_departure_reminder_sweep() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION run_departure_reminder_sweep() TO authenticated;

-- Same scheduling pattern as route-proximity-alerts (857) and
-- ghost-departure-sweep (968) — every 5 minutes is frequent enough
-- against a default 60-minute window without being noisy.
SELECT cron.schedule('departure-reminder-sweep', '*/5 * * * *', $$SELECT run_departure_reminder_sweep()$$);
