CREATE OR REPLACE FUNCTION public.book_standalone_return_seat(p_route_id uuid, p_travel_date date, p_board_stop_id uuid DEFAULT NULL::uuid, p_method character varying DEFAULT 'cash'::character varying, p_proof_url text DEFAULT NULL::text, p_seat_number integer DEFAULT NULL::integer, p_passenger_name character varying DEFAULT NULL::character varying, p_passenger_mobile character varying DEFAULT NULL::character varying, p_trip_group_id uuid DEFAULT NULL::uuid, p_passenger_gender character varying DEFAULT NULL::character varying)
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
  v_origin_stop route_stops%ROWTYPE;
  v_available int;
  v_forward_fraction numeric;
  v_total decimal;
  v_booking_id uuid;
  v_ticket_no varchar;
  v_commission_pct decimal;
  v_expected_commission decimal;
  v_commission_account uuid;
  v_commission_voucher_id uuid;
  v_stop_label text;
  v_weekday int;
  v_lo int; v_hi int;
  v_board_city varchar; v_origin_city varchar;
  v_pair_fare numeric; v_mid_rate numeric;
  v_status varchar;
  v_seat_accepted_at timestamptz;
  v_hold_expires_at timestamptz;
  v_not_run_reason text;
  v_gender varchar;
  v_conflict record; v_my_seat int; v_my_portal_user_id uuid; v_other_seat int; v_other_portal_user_id uuid;
  v_fleet_allows_unpaid boolean; v_open_unpaid_count int;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND OR NOT v_route.is_active OR NOT v_route.is_two_way THEN RAISE EXCEPTION 'Route not found' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  IF v_vehicle.tenant_id != my_tenant_id() AND NOT has_share_agreement(v_vehicle.tenant_id, my_tenant_id(), 'route') THEN
    RAISE EXCEPTION 'This route is not shared with your village yet.' USING ERRCODE = 'P0001';
  END IF;

  IF p_travel_date < (now() AT TIME ZONE 'Asia/Karachi')::date THEN RAISE EXCEPTION 'Pick a date in the future.' USING ERRCODE = 'P0001'; END IF;
  IF v_route.one_off_date IS NOT NULL AND p_travel_date != v_route.one_off_date THEN
    RAISE EXCEPTION 'This ride only runs once, on %.', to_char(v_route.one_off_date, 'DD Mon YYYY') USING ERRCODE = 'P0001';
  END IF;

  v_weekday := extract(dow FROM p_travel_date)::int;
  IF NOT (v_weekday = ANY(COALESCE(v_route.return_days_of_week, v_route.days_of_week))) THEN
    RAISE EXCEPTION 'The return leg does not run on that day.' USING ERRCODE = 'P0001';
  END IF;

  SELECT not_run_reason INTO v_not_run_reason FROM route_day_delays
    WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = 'return' AND not_run;
  IF FOUND THEN
    RAISE EXCEPTION 'This return departure did not run — %', COALESCE(v_not_run_reason, 'no reason given') USING ERRCODE = 'P0001';
  END IF;

  IF p_travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date THEN
    IF EXISTS (SELECT 1 FROM route_runs WHERE route_id = p_route_id AND direction = 'return' AND ended_at IS NULL AND (started_at AT TIME ZONE 'Asia/Karachi')::date = p_travel_date) THEN
      RAISE EXCEPTION 'This return trip has already left — contact the driver directly, or pick a different date.' USING ERRCODE = 'P0001';
    END IF;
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

  PERFORM pg_advisory_xact_lock(hashtextextended(p_route_id::text || p_travel_date::text || 'return', 0));

  v_available := return_seats_available(p_route_id, p_travel_date);
  IF v_available <= 0 THEN RAISE EXCEPTION 'No seats are free on the return leg for that date.' USING ERRCODE = 'P0001'; END IF;

  SELECT vc.vehicle_kind INTO v_vehicle_kind FROM vehicle_categories vc WHERE vc.id = v_vehicle.category_id;
  IF v_vehicle_kind = 'van' THEN
    IF p_seat_number IS NULL OR p_seat_number < 1 OR p_seat_number > route_effective_seats_for_date(p_route_id, p_travel_date) THEN
      RAISE EXCEPTION 'Pick a real seat on this vehicle.' USING ERRCODE = 'P0001';
    END IF;
  ELSIF p_seat_number IS NOT NULL THEN
    RAISE EXCEPTION 'This vehicle doesn''t use seat numbers.' USING ERRCODE = 'P0001';
  END IF;

  IF p_method NOT IN ('cash', 'pay_at_boarding', 'bank', 'easypaisa', 'jazzcash') THEN
    RAISE EXCEPTION 'Not a valid payment method.' USING ERRCODE = 'P0001';
  END IF;
  IF p_method IN ('bank', 'easypaisa', 'jazzcash') AND p_proof_url IS NULL THEN
    RAISE EXCEPTION 'Attach proof of payment for a bank/easypaisa/jazzcash transfer.' USING ERRCODE = 'P0001';
  END IF;

  IF v_route.fare_mode = 'terminal_zone' THEN
    IF p_board_stop_id IS NOT NULL THEN
      SELECT fc.city INTO v_board_city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.id = p_board_stop_id;
    ELSE
      SELECT fc.city INTO v_board_city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.route_id = p_route_id ORDER BY rs.stop_order DESC LIMIT 1;
    END IF;
    SELECT fc.city INTO v_origin_city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.route_id = p_route_id ORDER BY rs.stop_order ASC LIMIT 1;
    v_total := route_zone_fare_by_city(p_route_id, v_board_city, v_origin_city);
  ELSIF v_route.fare_mode = 'stop_pair' THEN
    SELECT * INTO v_origin_stop FROM route_stops WHERE route_id = p_route_id ORDER BY stop_order ASC LIMIT 1;
    IF p_board_stop_id IS NULL THEN
      SELECT * INTO v_stop FROM route_stops WHERE route_id = p_route_id ORDER BY stop_order DESC LIMIT 1;
    END IF;
    IF v_stop.id IS NULL OR v_origin_stop.id IS NULL THEN
      RAISE EXCEPTION 'Pick a stop — this route is priced stop-to-stop.' USING ERRCODE = 'P0001';
    END IF;
    SELECT fare_pkr INTO v_pair_fare FROM route_stop_fares
      WHERE route_id = p_route_id AND from_stop_id = LEAST(v_stop.id, v_origin_stop.id) AND to_stop_id = GREATEST(v_stop.id, v_origin_stop.id);
    IF v_pair_fare IS NOT NULL THEN
      v_total := v_pair_fare;
    ELSE
      v_mid_rate := (COALESCE(v_route.fare_per_km_min_pkr, 0) + COALESCE(v_route.fare_per_km_max_pkr, 0)) / 2;
      v_total := round(haversine_km(v_stop.lat::numeric, v_stop.lng::numeric, v_origin_stop.lat::numeric, v_origin_stop.lng::numeric) * v_mid_rate);
    END IF;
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

  IF p_method = 'pay_at_boarding' THEN
    -- A1 fix, Dec 27 retest: same reserved_unpaid gating as
    -- place_ride_booking -- see that migration's comment for why.
    SELECT allow_pay_at_boarding INTO v_fleet_allows_unpaid FROM fleets WHERE id = v_vehicle.fleet_id;
    IF NOT COALESCE(v_fleet_allows_unpaid, false) THEN
      RAISE EXCEPTION 'Pay at boarding is not available on this route. Pay online, or book at the terminal instead.' USING ERRCODE = 'P0001';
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
      COALESCE((p_travel_date + v_route.return_departure_time) AT TIME ZONE 'Asia/Karachi' - interval '3 hours', now() + interval '2 hours')
    ));
  ELSE
    v_status := 'announced'; v_seat_accepted_at := NULL; v_hold_expires_at := NULL;
  END IF;

  INSERT INTO ride_bookings (route_id, portal_user_id, travel_date, seats, total_amount_pkr, status, announced_amount_pkr, announced_method, announced_proof_url, announced_at, direction, ticket_no, passenger_name, passenger_mobile, trip_group_id, seat_accepted_at, payment_hold_expires_at, confirmed_at)
  VALUES (p_route_id, v_portal_user_id, p_travel_date, 1, v_total, v_status, v_total, p_method, p_proof_url, now(), 'return', v_ticket_no, nullif(trim(p_passenger_name), ''), nullif(trim(p_passenger_mobile), ''), p_trip_group_id, v_seat_accepted_at, v_hold_expires_at, CASE WHEN v_status = 'confirmed' THEN now() ELSE NULL END)
  RETURNING id INTO v_booking_id;

  IF p_seat_number IS NOT NULL THEN
    v_lo := -1;
    v_hi := seat_stop_order(p_board_stop_id, 2000000000);
    v_gender := nullif(trim(p_passenger_gender), '');
    PERFORM assert_seat_segment_free(p_route_id, p_travel_date, 'return', p_seat_number, v_lo, v_hi);
    INSERT INTO ride_booking_seat_numbers (ride_booking_id, route_id, travel_date, direction, seat_number, board_order, alight_order, gender)
    VALUES (v_booking_id, p_route_id, p_travel_date, 'return', p_seat_number, v_lo, v_hi, v_gender);
  END IF;

  IF v_status = 'confirmed' THEN
    INSERT INTO route_participants (route_id, portal_user_id, is_active)
    VALUES (p_route_id, v_portal_user_id, true)
    ON CONFLICT (route_id, portal_user_id) DO UPDATE SET is_active = true;

    IF v_vehicle.commission_mode = 'per_order' AND v_expected_commission > 0 THEN
      SELECT id INTO v_commission_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-4050' AND tenant_id = v_vehicle.tenant_id;
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
      VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
        'Marketplace commission — ' || v_route.destination || ' → ' || v_route.origin || ' standalone return seat (paid directly to driver)', v_expected_commission, v_commission_account, ensure_vehicle_account(v_vehicle.id), v_vehicle.owner_name)
      RETURNING id INTO v_commission_voucher_id;
      UPDATE ride_bookings SET commission_voucher_id = v_commission_voucher_id WHERE id = v_booking_id;
    END IF;
  END IF;

  -- F4: non-blocking heads-up when this booking's seat lands next to a
  -- different, single-traveller, opposite-gender booking.
  IF p_seat_number IS NOT NULL AND v_gender IS NOT NULL THEN
    FOR v_conflict IN
      SELECT DISTINCT ON (c.portal_user_id, c.other_portal_user_id) c.*
      FROM route_seat_adjacency_conflicts(p_route_id, p_travel_date, 'return') c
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
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
      SELECT rec.portal_user_id, 'seat_gender_adjacency_notice', 'Mixed-gender adjacent seats', 'مخلوط جنس ملحقہ نشستیں',
        'Seats ' || LEAST(v_my_seat, v_other_seat) || ' and ' || GREATEST(v_my_seat, v_other_seat) || ' on ' || v_route.destination || ' → ' || v_route.origin || ' (' || to_char(p_travel_date, 'DD Mon') || ') are adjacent, single-traveller, opposite-gender bookings. Heads-up only — no action needed unless a rider asks to move.',
        to_char(p_travel_date, 'DD Mon') || ' کو ' || COALESCE(v_route.destination_ur, v_route.destination) || ' سے ' || COALESCE(v_route.origin_ur, v_route.origin) || ' پر نشستیں ' || LEAST(v_my_seat, v_other_seat) || ' اور ' || GREATEST(v_my_seat, v_other_seat) || ' ملحقہ، تنہا مسافر، مخالف جنس بکنگز ہیں۔ صرف اطلاع ہے۔',
        '/portal/fleet/bookings?route=' || p_route_id, v_vehicle.tenant_id
      FROM fleet_ops_recipients(p_route_id) rec;
    END LOOP;
  END IF;

  IF v_vehicle.portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_vehicle.portal_user_id,
      CASE WHEN v_status = 'reserved_unpaid' THEN 'route_seat_held_unpaid' WHEN v_status = 'confirmed' THEN 'route_seat_booked_pay_at_boarding' ELSE 'route_seat_booked' END,
      CASE WHEN v_status = 'reserved_unpaid' THEN 'Seat held — unpaid' WHEN v_status = 'confirmed' THEN 'New one-way return seat booked — pay at boarding' ELSE 'New one-way return seat booked — confirm once paid' END,
      CASE WHEN v_status = 'reserved_unpaid' THEN 'نشست محفوظ — ادائیگی باقی' WHEN v_status = 'confirmed' THEN 'نئی ایک طرفہ واپسی نشست بک ہوئی — سوار ہوتے وقت ادائیگی' ELSE 'نئی ایک طرفہ واپسی نشست بک ہوئی — تصدیق کریں' END,
      '1 seat from ' || v_stop_label || ' on ' || to_char(p_travel_date, 'DD Mon') || ' — Rs ' || round(v_total) || '.'
        || CASE WHEN v_status = 'reserved_unpaid' THEN ' Not yet paid — this hold releases automatically if unpaid 30 minutes before departure.' WHEN v_status = 'confirmed' THEN ' They''ll pay at boarding — mark it collected once you have the fare.' ELSE ' Confirm their seat once they''ve paid you directly.' END
        || ' Ticket ' || v_ticket_no || '.',
      v_stop_label || ' سے 1 نشست ' || to_char(p_travel_date, 'DD Mon') || ' کے لیے — روپے ' || round(v_total) || '۔'
        || CASE WHEN v_status = 'reserved_unpaid' THEN ' ابھی ادائیگی نہیں ہوئی — روانگی سے 30 منٹ پہلے تک ادا نہ ہونے پر یہ خودکار طور پر خالی ہو جائے گی۔' WHEN v_status = 'confirmed' THEN ' سوار ہوتے وقت ادائیگی ہوگی — رقم ملنے پر وصول شدہ نشان لگائیں۔' ELSE ' براہ راست ادائیگی ملنے پر نشست کی تصدیق کریں۔' END
        || ' ٹکٹ ' || v_ticket_no || '۔',
      '/portal/my-vehicle/routes');
  END IF;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
  SELECT rec.portal_user_id, 'route_new_booking', 'New booking', 'نئی بکنگ',
    '1 standalone return seat booked on ' || v_route.destination || ' → ' || v_route.origin || ' for ' || to_char(p_travel_date, 'DD Mon') || ' — Rs ' || round(v_total) || '. Ticket ' || v_ticket_no || '.',
    to_char(p_travel_date, 'DD Mon') || ' کے لیے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' سے ' || COALESCE(v_route.origin_ur, v_route.origin)
      || ' پر 1 ایک طرفہ واپسی نشست بک ہوئی — روپے ' || round(v_total) || '۔ ٹکٹ ' || v_ticket_no || '۔',
    '/portal/fleet/bookings?route=' || p_route_id, v_vehicle.tenant_id
  FROM fleet_ops_recipients(p_route_id) rec
  WHERE rec.portal_user_id IS DISTINCT FROM v_vehicle.portal_user_id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
  VALUES (v_portal_user_id,
    CASE WHEN v_status = 'confirmed' THEN 'ride_booking_confirmed' WHEN v_status = 'reserved_unpaid' THEN 'ride_booking_held_unpaid' ELSE 'ride_booking_pending' END,
    CASE WHEN v_status = 'confirmed' THEN 'Seat confirmed — pay at boarding' WHEN v_status = 'reserved_unpaid' THEN 'Seat held — payment due at boarding' ELSE 'Seat booked — not confirmed yet' END,
    CASE WHEN v_status = 'confirmed' THEN 'نشست کنفرم — سوار ہوتے وقت ادائیگی' WHEN v_status = 'reserved_unpaid' THEN 'نشست محفوظ — ادائیگی باقی — سوار ہوتے وقت ادا کریں' ELSE 'نشست بک — ابھی کنفرم نہیں ہوئی' END,
    (CASE WHEN v_status = 'confirmed' THEN 'Your seat is confirmed. Pay the fare when you board — live map, chat and boarding are already open.'
      WHEN v_status = 'reserved_unpaid' THEN 'Your seat is held, not yet confirmed. Pay the fare when you board to confirm it. This hold releases automatically if still unpaid 30 minutes before departure.'
      WHEN p_proof_url IS NOT NULL THEN 'Your transfer is awaiting the owner or accountant''s approval — usually within 2 hours, and always before 3 hours ahead of departure. You''ll be notified either way.'
      ELSE 'Pay the driver directly to confirm this seat. Until the driver confirms your payment, another paying rider could take it.' END)
      || ' Ticket ' || v_ticket_no || '.',
    (CASE WHEN v_status = 'confirmed' THEN 'آپ کی نشست کنفرم ہو گئی ہے۔ سوار ہوتے وقت کرایہ ادا کریں — لائیو نقشہ، چیٹ اور بورڈنگ پہلے سے کھلے ہیں۔'
      WHEN v_status = 'reserved_unpaid' THEN 'آپ کی نشست محفوظ ہے، ابھی کنفرم نہیں ہوئی۔ سوار ہوتے وقت کرایہ ادا کر کے اسے کنفرم کریں۔ روانگی سے 30 منٹ پہلے تک ادا نہ ہونے پر یہ خودکار طور پر خالی ہو جائے گی۔'
      WHEN p_proof_url IS NOT NULL THEN 'آپ کی ٹرانسفر مالک یا اکاؤنٹنٹ کی منظوری کا انتظار کر رہی ہے — عام طور پر 2 گھنٹے میں، اور روانگی سے 3 گھنٹے پہلے تک ضرور۔ ہر صورت میں آپ کو مطلع کیا جائے گا۔'
      ELSE 'یہ نشست پکی کرنے کے لیے ڈرائیور کو براہ راست ادائیگی کریں۔ جب تک ڈرائیور آپ کی ادائیگی کی تصدیق نہ کرے، کوئی اور ادائیگی کرنے والا مسافر یہ نشست لے سکتا ہے۔' END)
      || ' ٹکٹ ' || v_ticket_no || '۔',
    '/portal/marketplace/trips');

  RETURN jsonb_build_object('booking_id', v_booking_id, 'total', v_total, 'ticket_no', v_ticket_no, 'status', v_status);
END;
$function$

