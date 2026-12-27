-- G6, overnight order Dec 28: no real sales cutoff existed anywhere --
-- a counter could sell a seat on a trip that hadn't started 6 hours
-- after its scheduled departure (record_manual_booking/_return only
-- ever checked a GLOBAL site_settings value meant for a different
-- purpose -- ghost_departure_grace_minutes, used elsewhere to flag a
-- route as delayed -- and even that only applied when selling the
-- origin stop, defaulting to 15 minutes), while a rider in the app
-- could book right up until the literal departure second with no
-- buffer at all, and a rider trying to board further down the route
-- (a later stop, where the bus genuinely hasn't arrived yet) was
-- wrongly blocked by the same departure-time check meant for origin
-- boarding only.
--
-- Fix: a real, owner-configurable per-fleet counter grace window
-- (fleets.counter_sale_grace_minutes, default 30 minutes past
-- scheduled departure for a trip with no route_run yet) replaces the
-- borrowed global setting for this one purpose -- the global
-- ghost_departure_grace_minutes stays exactly as it was for its own,
-- separate "flag this route as delayed" use elsewhere. The rider app
-- gets a real pre-departure buffer (15 minutes) for origin boarding,
-- and later-stop boarding is exempted from the origin departure-time
-- check entirely, instead of being blocked by it.

alter table fleets add column if not exists counter_sale_grace_minutes integer not null default 30
  check (counter_sale_grace_minutes >= 0 and counter_sale_grace_minutes <= 1440);

create or replace function public.set_fleet_sale_cutoff(p_fleet_id uuid, p_grace_minutes integer)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
begin
  IF NOT EXISTS (SELECT 1 FROM fleets WHERE id = p_fleet_id AND owning_portal_user_id = current_portal_user_id()) THEN
    RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF p_grace_minutes IS NULL OR p_grace_minutes < 0 OR p_grace_minutes > 1440 THEN
    RAISE EXCEPTION 'Enter a grace window between 0 and 1440 minutes.' USING ERRCODE = 'P0001';
  END IF;
  UPDATE fleets SET counter_sale_grace_minutes = p_grace_minutes WHERE id = p_fleet_id;
end;
$function$;

revoke all on function public.set_fleet_sale_cutoff(uuid, integer) from public;
grant execute on function public.set_fleet_sale_cutoff(uuid, integer) to authenticated, service_role;

-- record_manual_booking: swap the borrowed global ghost-departure
-- setting for the fleet's own counter_sale_grace_minutes (default 30,
-- not 15), the owner-configurable version of the same check.
create or replace function public.record_manual_booking(p_route_id uuid, p_travel_date date, p_seats integer, p_passenger_name character varying, p_total_amount_pkr numeric, p_counter_id uuid DEFAULT NULL::uuid, p_passenger_mobile character varying DEFAULT NULL::character varying, p_payment_method character varying DEFAULT 'cash'::character varying, p_board_stop_id uuid DEFAULT NULL::uuid, p_alight_stop_id uuid DEFAULT NULL::uuid, p_seat_numbers integer[] DEFAULT NULL::integer[], p_emergency_contact_phone character varying DEFAULT NULL::character varying, p_passengers jsonb DEFAULT NULL::jsonb, p_pickup_lat numeric DEFAULT NULL::numeric, p_pickup_lng numeric DEFAULT NULL::numeric, p_pickup_point character varying DEFAULT NULL::character varying, p_return_leg_of uuid DEFAULT NULL::uuid, p_discount_pct numeric DEFAULT 0, p_discount_value numeric DEFAULT 0, p_override_reason text DEFAULT NULL::text)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE; v_vehicle_kind varchar;
  v_available int; v_id uuid; v_ticket_no varchar;
  v_passenger jsonb; v_paid_idx int := 0; v_free_count int := 0;
  v_lo int; v_hi int; v_sn int; v_weekday int;
  v_fleet_staff fleet_staff%ROWTYPE;
  v_pickup_approval varchar;
  v_payroll_settings fleet_payroll_settings%ROWTYPE; v_commission_rate decimal;
  v_commission_pct decimal; v_commission_amount decimal; v_commission_account uuid; v_vehicle_account uuid; v_commission_voucher_id uuid;
  v_grace_minutes numeric; v_departure timestamptz;
  v_quote jsonb; v_expected numeric; v_override_reason text;
  v_not_run_reason text;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_manage_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  IF fleet_staff_accountant_blocked(v_route.vehicle_id) THEN RAISE EXCEPTION 'Accountants do not handle bookings on this fleet.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  SELECT * INTO v_fleet_staff FROM fleet_staff WHERE portal_user_id = v_portal_user_id AND fleet_id = v_vehicle.fleet_id;
  IF FOUND AND v_fleet_staff.role = 'terminal_staff' AND v_fleet_staff.counter_id IS NOT NULL
     AND p_counter_id IS DISTINCT FROM v_fleet_staff.counter_id THEN
    RAISE EXCEPTION 'You can only record bookings at your own counter.' USING ERRCODE = 'P0001';
  END IF;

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

  IF p_board_stop_id IS NULL
     AND p_travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date
     AND EXISTS (SELECT 1 FROM route_runs WHERE route_id = p_route_id AND direction = 'outbound' AND ended_at IS NULL AND (started_at AT TIME ZONE 'Asia/Karachi')::date = p_travel_date)
  THEN
    RAISE EXCEPTION 'This bus has already left % today — sell a seat for a stop further along the route, or a different date.', v_route.origin USING ERRCODE = 'P0001';
  END IF;

  IF p_travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date
     AND v_route.departure_time IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM route_runs WHERE route_id = p_route_id AND direction = 'outbound' AND ended_at IS NULL AND (started_at AT TIME ZONE 'Asia/Karachi')::date = p_travel_date)
  THEN
    -- G6: this fleet's own owner-set grace window (default 30 minutes),
    -- not the global ghost-departure setting borrowed before.
    SELECT COALESCE(f.counter_sale_grace_minutes, 30) INTO v_grace_minutes FROM fleets f WHERE f.id = v_vehicle.fleet_id;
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

  v_override_reason := nullif(trim(coalesce(p_override_reason, '')), '');
  BEGIN
    v_quote := route_fare_quote(p_route_id, p_board_stop_id, p_alight_stop_id, p_seats, false);
    v_expected := GREATEST(0, round((v_quote->>'total_pkr')::numeric * (1 - p_discount_pct / 100.0) - p_discount_value));
  EXCEPTION WHEN OTHERS THEN
    v_expected := NULL;
  END;
  IF v_expected IS NOT NULL AND abs(p_total_amount_pkr - v_expected) > 1 AND v_override_reason IS NULL THEN
    RAISE EXCEPTION 'The fare collected (%) differs from the route''s usual fare (%) — enter a reason for the override.', round(p_total_amount_pkr), round(v_expected) USING ERRCODE = 'P0001';
  ELSIF v_expected IS NULL AND v_override_reason IS NULL THEN
    RAISE EXCEPTION 'The route''s usual fare couldn''t be calculated — enter a reason for the fare entered.' USING ERRCODE = 'P0001';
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

  PERFORM pg_advisory_xact_lock(hashtextextended(p_route_id::text || p_travel_date::text || 'outbound', 0));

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

create or replace function public.record_manual_return_booking(p_route_id uuid, p_travel_date date, p_seats integer, p_passenger_name character varying, p_total_amount_pkr numeric DEFAULT NULL::numeric, p_counter_id uuid DEFAULT NULL::uuid, p_passenger_mobile character varying DEFAULT NULL::character varying, p_payment_method character varying DEFAULT 'cash'::character varying, p_board_stop_id uuid DEFAULT NULL::uuid, p_seat_numbers integer[] DEFAULT NULL::integer[], p_emergency_contact_phone character varying DEFAULT NULL::character varying, p_passengers jsonb DEFAULT NULL::jsonb, p_outbound_leg_of uuid DEFAULT NULL::uuid, p_discount_pct numeric DEFAULT 0, p_discount_value numeric DEFAULT 0, p_override_reason text DEFAULT NULL::text)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE; v_vehicle_kind varchar;
  v_stop route_stops%ROWTYPE; v_forward_fraction numeric; v_weekday int; v_available int;
  v_total decimal; v_expected decimal; v_override_reason text; v_id uuid; v_ticket_no varchar;
  v_passenger jsonb; v_paid_idx int := 0;
  v_sn int;
  v_board_city varchar; v_origin_city varchar;
  v_commission_pct decimal; v_commission_amount decimal; v_commission_account uuid; v_vehicle_account uuid; v_commission_voucher_id uuid;
  v_grace_minutes numeric; v_departure timestamptz;
  v_outbound_date date;
  v_fleet_staff fleet_staff%ROWTYPE;
  v_payroll_settings fleet_payroll_settings%ROWTYPE; v_commission_rate decimal;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_manage_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  IF NOT v_route.is_two_way THEN RAISE EXCEPTION 'This route does not run a separate return leg.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  IF NOT is_my_counter_or_admin(p_counter_id, v_vehicle.fleet_id) THEN
    RAISE EXCEPTION 'You can only sell at your own counter.' USING ERRCODE = 'P0001';
  END IF;

  IF p_discount_pct < 0 OR p_discount_pct > 100 THEN RAISE EXCEPTION 'Discount percentage must be between 0 and 100.' USING ERRCODE = 'P0001'; END IF;
  IF p_discount_value < 0 THEN RAISE EXCEPTION 'Discount amount cannot be negative.' USING ERRCODE = 'P0001'; END IF;

  IF p_travel_date < (now() AT TIME ZONE 'Asia/Karachi')::date THEN RAISE EXCEPTION 'Pick a date in the future.' USING ERRCODE = 'P0001'; END IF;
  IF v_route.one_off_date IS NOT NULL AND p_travel_date != v_route.one_off_date THEN
    RAISE EXCEPTION 'This ride only runs once, on %.', to_char(v_route.one_off_date, 'DD Mon YYYY') USING ERRCODE = 'P0001';
  END IF;

  v_weekday := extract(dow FROM p_travel_date)::int;
  IF NOT (v_weekday = ANY(COALESCE(v_route.return_days_of_week, v_route.days_of_week))) THEN
    RAISE EXCEPTION 'The return leg does not run on that day.' USING ERRCODE = 'P0001';
  END IF;

  IF p_travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date
     AND v_route.return_departure_time IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM route_runs WHERE route_id = p_route_id AND direction = 'return' AND (started_at AT TIME ZONE 'Asia/Karachi')::date = p_travel_date)
  THEN
    -- G6: same owner-configurable grace window as the outbound leg.
    SELECT COALESCE(f.counter_sale_grace_minutes, 30) INTO v_grace_minutes FROM fleets f WHERE f.id = v_vehicle.fleet_id;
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
    SELECT travel_date INTO v_outbound_date FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id
      WHERE mb.id = p_outbound_leg_of AND mb.direction = 'outbound' AND mb.return_leg_of IS NULL AND can_manage_vehicle(vr.vehicle_id);
    IF v_outbound_date IS NULL THEN RAISE EXCEPTION 'The outbound booking for this return leg was not found.' USING ERRCODE = 'P0001'; END IF;
    IF p_travel_date < v_outbound_date THEN
      RAISE EXCEPTION 'The return date can''t be before the outbound date (%).', to_char(v_outbound_date, 'DD Mon YYYY') USING ERRCODE = 'P0001';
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
    v_expected := route_zone_fare_by_city(p_route_id, v_board_city, v_origin_city) * p_seats;
  ELSE
    v_expected := round(coalesce(v_route.fare_per_seat_pkr, 0) * p_seats * v_forward_fraction);
  END IF;
  v_expected := GREATEST(0, round(v_expected * (1 - p_discount_pct / 100.0) - p_discount_value));

  v_override_reason := nullif(trim(coalesce(p_override_reason, '')), '');
  IF p_total_amount_pkr IS NOT NULL AND abs(p_total_amount_pkr - v_expected) > 1 AND v_override_reason IS NULL THEN
    RAISE EXCEPTION 'The fare collected (%) differs from the route''s usual return fare (%) — enter a reason for the override.', round(p_total_amount_pkr), round(v_expected) USING ERRCODE = 'P0001';
  END IF;
  v_total := COALESCE(p_total_amount_pkr, v_expected);
  IF v_total IS NULL OR v_total < 0 THEN RAISE EXCEPTION 'Enter the fare collected.' USING ERRCODE = 'P0001'; END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_route_id::text || p_travel_date::text || 'return', 0));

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
    total_amount_pkr, payment_method, ticket_no, emergency_contact_phone, direction, return_leg_of, discount_pct, discount_value, fare_override_reason
  )
  VALUES (
    p_route_id, p_counter_id, v_portal_user_id, p_travel_date, p_seats, trim(p_passenger_name), nullif(trim(coalesce(p_passenger_mobile, '')), ''), p_board_stop_id,
    v_total, p_payment_method, v_ticket_no, nullif(trim(coalesce(p_emergency_contact_phone, '')), ''), 'return', p_outbound_leg_of, p_discount_pct, p_discount_value, v_override_reason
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

-- place_ride_booking: the rider app had no pre-departure buffer at all
-- (could book one second before departure), and the same
-- already-passed-departure check wrongly blocked a later-stop
-- booking too (only origin boarding should ever be judged against the
-- route's own departure time).
--
-- IMPORTANT: this function was last redefined by 1299 (B6 ladies-seat
-- warn-not-block), which itself builds on 1288 (A1 reserved_unpaid).
-- The body below is 1299's in full, with ONLY the departure-time check
-- changed -- reproducing from 1283 here would have silently reverted
-- both of those features. New trailing param -> old signature must be
-- dropped first (PostgREST overload hazard, confirmed repeatedly this
-- session) -- but this migration adds no new param, so CREATE OR
-- REPLACE alone is enough; signature is unchanged from 1299.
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

  -- G6: a 15-minute buffer before departure, origin boarding only --
  -- boarding at a later stop (p_board_stop_id set) is no longer judged
  -- against the route's origin departure time at all, since the bus
  -- genuinely hasn't reached that stop yet; "catch this ride" already
  -- has its own live-position eligibility check elsewhere.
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

  RETURN jsonb_build_object('booking_id', v_booking_id, 'total', v_total, 'is_mid_route_catch', v_is_catch, 'ticket_no', v_ticket_no, 'status', v_status, 'round_trip_discount_applied', v_is_round_trip, 'seat_type', p_seat_type, 'payment_hold_expires_at', v_hold_expires_at, 'ladies_seat_warning_seats', to_jsonb(v_ladies_warning_seats));
END;
$function$;
