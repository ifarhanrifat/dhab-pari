-- Phase 1 (Security) of Rizwan's 2026-12-24 combined terminal-staff/owner audit.
-- NOT YET APPLIED. Dry-run verified via rolled-back transactions only.
-- Do not run against the live database without an explicit go.
--
-- S1. Three RPCs reachable from owner-only pages fell through to the broad
--     can_manage_vehicle() check (true for ANY fleet_staff row, any role)
--     instead of the narrower can_administer_vehicle() (owner, real fleet
--     owner, or fleet_staff.role = 'fleet_manager' only) that every sibling
--     schedule-editing RPC already uses. Deliberately NOT touching
--     is_route_owner() itself or can_manage_vehicle() — both are shared by
--     60+ call sites across this schema (confirmed via grep) and changing
--     either would have unpredictable blast radius; instead each of the two
--     RPCs that go through is_route_owner() gets its own narrow, additive
--     can_administer_vehicle() check layered on top, matching the existing
--     fleet_staff_accountant_blocked()-on-top-of-can_manage_vehicle() pattern.
-- S2. record_manual_booking() never checked p_counter_id against the
--     caller's own fleet_staff.counter_id — only that the counter belonged
--     to the vehicle's fleet. A terminal_staff account could attribute a
--     sale to any counter in the fleet, or to no counter at all. Now forces
--     p_counter_id to the caller's own counter when they're terminal_staff
--     with an assigned counter (overriding whatever the client sent,
--     including NULL), rather than merely rejecting a mismatch.
-- S5. fleet_counter_remittances had no concept of who physically received
--     the cash and no confirmation step — unlike the parallel
--     route_driver_cash_handovers mechanism. Adds status/received_by/
--     confirmed_by/confirmed_at, a new fleet_cash_receivers() lookup (no
--     existing RPC was both open enough and narrow enough to reuse), and a
--     confirm step gated specifically to the named receiver or owner/
--     accountant — stricter than route_driver_cash_handovers' own confirm
--     step, which is open to anyone with cash access on the counter. Not
--     tightening the driver-handover confirm to match, since that wasn't
--     asked for — flagging only.
--
-- S3 and S4 need no schema change — see the frontend-only fixes shipped
-- alongside this migration. S3's live data correction (resetting a QA
-- fleet's terminal_staff cash/staff_payroll grants) is included below as a
-- separate, clearly optional statement.

-- ============================================================
-- S1a. set_route_day_delay — mark/clear a route's delay for a day.
--      Was: can_manage_vehicle (any fleet_staff role). Now: can_administer_vehicle.
-- ============================================================
CREATE OR REPLACE FUNCTION public.set_route_day_delay(p_route_id uuid, p_travel_date date, p_direction character varying DEFAULT 'outbound'::character varying, p_delay_minutes integer DEFAULT NULL::integer, p_note character varying DEFAULT NULL::character varying)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_vehicle_id uuid; v_route vehicle_routes%ROWTYPE; v_was_delayed boolean;
  v_origin_ur varchar; v_destination_ur varchar;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_administer_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'Only a fleet manager or the owner can mark a delay.' USING ERRCODE = 'P0001'; END IF;
  v_origin_ur := COALESCE(v_route.origin_ur, v_route.origin);
  v_destination_ur := COALESCE(v_route.destination_ur, v_route.destination);

  v_was_delayed := EXISTS (SELECT 1 FROM route_day_delays WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction);

  IF p_delay_minutes IS NULL OR p_delay_minutes <= 0 THEN
    DELETE FROM route_day_delays WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction;
    IF v_was_delayed THEN
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
      SELECT DISTINCT rb.portal_user_id, 'route_delay_cleared', 'Back on time', 'وقت پر واپس آ گئی',
        v_route.origin || ' → ' || v_route.destination || ' is running on time again.',
        v_origin_ur || ' سے ' || v_destination_ur || ' کا سفر دوبارہ وقت پر چل رہا ہے۔',
        '/portal/marketplace/route/' || p_route_id
      FROM ride_bookings rb WHERE rb.route_id = p_route_id AND rb.travel_date = p_travel_date AND rb.direction = p_direction
        AND rb.status IN ('announced', 'confirmed');
    END IF;
  ELSE
    INSERT INTO route_day_delays (route_id, travel_date, direction, delay_minutes, note, marked_by, auto_detected)
    VALUES (p_route_id, p_travel_date, p_direction, p_delay_minutes, nullif(trim(coalesce(p_note, '')), ''), current_portal_user_id(), false)
    ON CONFLICT (route_id, travel_date, direction) DO UPDATE SET
      delay_minutes = p_delay_minutes, note = nullif(trim(coalesce(p_note, '')), ''), marked_by = current_portal_user_id(), marked_at = now(), auto_detected = false;

    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    SELECT DISTINCT rb.portal_user_id, 'route_delayed', 'Running late', 'تاخیر سے چل رہی ہے',
      v_route.origin || ' → ' || v_route.destination || ' is running about ' || p_delay_minutes || ' minutes late.'
        || CASE WHEN p_note IS NOT NULL AND trim(p_note) != '' THEN ' ' || p_note ELSE '' END,
      v_origin_ur || ' سے ' || v_destination_ur || ' کا سفر تقریباً ' || p_delay_minutes || ' منٹ تاخیر سے چل رہا ہے۔'
        || CASE WHEN p_note IS NOT NULL AND trim(p_note) != '' THEN ' ' || p_note ELSE '' END,
      '/portal/marketplace/route/' || p_route_id
    FROM ride_bookings rb WHERE rb.route_id = p_route_id AND rb.travel_date = p_travel_date AND rb.direction = p_direction
      AND rb.status IN ('announced', 'confirmed');
  END IF;
END;
$function$;

-- ============================================================
-- S1b. create_route_stop (both live overloads) — add an explicit
--      administer-level check on top of the existing is_route_owner()
--      check (left untouched — it's shared by 60+ other call sites).
-- ============================================================
CREATE OR REPLACE FUNCTION public.create_route_stop(p_route_id uuid, p_label character varying, p_label_ur character varying, p_lat numeric, p_lng numeric, p_village_id uuid DEFAULT NULL::uuid, p_stop_order integer DEFAULT NULL::integer)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_id uuid; v_order int;
BEGIN
  IF NOT is_route_owner(p_route_id) THEN RAISE EXCEPTION 'You can only manage stops on your own route.' USING ERRCODE = 'P0001'; END IF;
  IF NOT EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.id = p_route_id AND can_administer_vehicle(vr.vehicle_id)) THEN
    RAISE EXCEPTION 'Only a fleet manager or the owner can arrange stops.' USING ERRCODE = 'P0001';
  END IF;
  IF coalesce(trim(p_label), '') = '' THEN RAISE EXCEPTION 'Enter a stop name.' USING ERRCODE = 'P0001'; END IF;
  IF p_lat IS NULL OR p_lng IS NULL THEN RAISE EXCEPTION 'Pick a point on the map.' USING ERRCODE = 'P0001'; END IF;

  v_order := coalesce(p_stop_order, (SELECT coalesce(max(stop_order), 0) + 1 FROM route_stops WHERE route_id = p_route_id));

  INSERT INTO route_stops (route_id, village_id, label, label_ur, lat, lng, stop_order)
  VALUES (p_route_id, p_village_id, trim(p_label), nullif(trim(coalesce(p_label_ur, '')), ''), p_lat, p_lng, v_order)
  RETURNING id INTO v_id;

  IF p_village_id IS NOT NULL THEN
    UPDATE villages SET lat = p_lat, lng = p_lng WHERE id = p_village_id AND lat IS NULL AND lng IS NULL;
  END IF;

  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_route_stop(p_route_id uuid, p_label character varying, p_label_ur character varying, p_lat numeric, p_lng numeric, p_village_id uuid DEFAULT NULL::uuid, p_stop_order integer DEFAULT NULL::integer, p_counter_id uuid DEFAULT NULL::uuid, p_arrival_time time without time zone DEFAULT NULL::time without time zone, p_departure_time time without time zone DEFAULT NULL::time without time zone)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_id uuid; v_order int; v_counter fleet_counters%ROWTYPE; v_lat numeric; v_lng numeric;
BEGIN
  IF NOT is_route_owner(p_route_id) THEN RAISE EXCEPTION 'You can only manage stops on your own route.' USING ERRCODE = 'P0001'; END IF;
  IF NOT EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.id = p_route_id AND can_administer_vehicle(vr.vehicle_id)) THEN
    RAISE EXCEPTION 'Only a fleet manager or the owner can arrange stops.' USING ERRCODE = 'P0001';
  END IF;
  IF coalesce(trim(p_label), '') = '' THEN RAISE EXCEPTION 'Enter a stop name.' USING ERRCODE = 'P0001'; END IF;

  v_lat := p_lat; v_lng := p_lng;
  IF p_counter_id IS NOT NULL THEN
    SELECT * INTO v_counter FROM fleet_counters fc
      JOIN vehicle_routes vr ON vr.id = p_route_id JOIN vehicles v ON v.id = vr.vehicle_id
      WHERE fc.id = p_counter_id AND fc.fleet_id = v.fleet_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'That terminal is not part of this route''s fleet.' USING ERRCODE = 'P0001'; END IF;
    v_lat := COALESCE(p_lat, v_counter.lat); v_lng := COALESCE(p_lng, v_counter.lng);
  END IF;
  IF v_lat IS NULL OR v_lng IS NULL THEN RAISE EXCEPTION 'Pick a point on the map.' USING ERRCODE = 'P0001'; END IF;

  v_order := coalesce(p_stop_order, (SELECT coalesce(max(stop_order), 0) + 1 FROM route_stops WHERE route_id = p_route_id));

  INSERT INTO route_stops (route_id, village_id, label, label_ur, lat, lng, stop_order, counter_id, arrival_time, departure_time)
  VALUES (p_route_id, p_village_id, trim(p_label), nullif(trim(coalesce(p_label_ur, '')), ''), v_lat, v_lng, v_order, p_counter_id, p_arrival_time, p_departure_time)
  RETURNING id INTO v_id;

  IF p_village_id IS NOT NULL THEN
    UPDATE villages SET lat = v_lat, lng = v_lng WHERE id = p_village_id AND lat IS NULL AND lng IS NULL;
  END IF;

  RETURN v_id;
END;
$function$;

-- ============================================================
-- S1c. driver_request_substitute — "hand off today's trip to someone else."
-- ============================================================
CREATE OR REPLACE FUNCTION public.driver_request_substitute(p_route_id uuid, p_substitute_vehicle_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT is_route_owner(p_route_id) THEN RAISE EXCEPTION 'You can only hand off your own route.' USING ERRCODE = 'P0001'; END IF;
  IF NOT EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.id = p_route_id AND can_administer_vehicle(vr.vehicle_id)) THEN
    RAISE EXCEPTION 'Only a fleet manager or the owner can hand off today''s trip.' USING ERRCODE = 'P0001';
  END IF;
  PERFORM assign_route_substitute(p_route_id, p_substitute_vehicle_id, 'driver_requested');
END;
$function$;

-- ============================================================
-- S2. record_manual_booking — force the counter attribution for terminal_staff.
-- ============================================================
CREATE OR REPLACE FUNCTION public.record_manual_booking(p_route_id uuid, p_travel_date date, p_seats integer, p_passenger_name character varying, p_total_amount_pkr numeric, p_counter_id uuid DEFAULT NULL::uuid, p_passenger_mobile character varying DEFAULT NULL::character varying, p_payment_method character varying DEFAULT 'cash'::character varying, p_board_stop_id uuid DEFAULT NULL::uuid, p_alight_stop_id uuid DEFAULT NULL::uuid, p_seat_numbers integer[] DEFAULT NULL::integer[], p_emergency_contact_phone character varying DEFAULT NULL::character varying, p_passengers jsonb DEFAULT NULL::jsonb, p_pickup_lat numeric DEFAULT NULL::numeric, p_pickup_lng numeric DEFAULT NULL::numeric, p_pickup_point character varying DEFAULT NULL::character varying, p_return_leg_of uuid DEFAULT NULL::uuid, p_discount_pct numeric DEFAULT 0, p_discount_value numeric DEFAULT 0)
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

  IF p_counter_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM fleet_counters WHERE id = p_counter_id AND fleet_id = v_vehicle.fleet_id) THEN
    RAISE EXCEPTION 'That counter is not part of this vehicle''s fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF p_seats IS NULL OR p_seats <= 0 THEN RAISE EXCEPTION 'Enter at least one seat.' USING ERRCODE = 'P0001'; END IF;
  IF trim(coalesce(p_passenger_name, '')) = '' THEN RAISE EXCEPTION 'Enter the passenger''s name.' USING ERRCODE = 'P0001'; END IF;
  IF p_total_amount_pkr IS NULL OR p_total_amount_pkr < 0 THEN RAISE EXCEPTION 'Enter the fare collected.' USING ERRCODE = 'P0001'; END IF;
  IF p_discount_pct < 0 OR p_discount_pct > 100 THEN RAISE EXCEPTION 'Discount percentage must be between 0 and 100.' USING ERRCODE = 'P0001'; END IF;
  IF p_discount_value < 0 THEN RAISE EXCEPTION 'Discount amount cannot be negative.' USING ERRCODE = 'P0001'; END IF;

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
    discount_pct, discount_value
  )
  VALUES (
    p_route_id, p_counter_id, v_portal_user_id, p_travel_date, p_seats, trim(p_passenger_name), nullif(trim(coalesce(p_passenger_mobile, '')), ''), p_board_stop_id, p_alight_stop_id,
    p_total_amount_pkr, p_payment_method, v_ticket_no, nullif(trim(coalesce(p_emergency_contact_phone, '')), ''), p_pickup_lat, p_pickup_lng, nullif(trim(coalesce(p_pickup_point, '')), ''), v_pickup_approval, p_return_leg_of,
    p_discount_pct, p_discount_value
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
-- S5. Counter-remittance receiver + confirmation, mirroring
--     route_driver_cash_handovers / confirm_route_driver_handover.
-- ============================================================
ALTER TABLE public.fleet_counter_remittances
  ADD COLUMN IF NOT EXISTS status varchar NOT NULL DEFAULT 'confirmed' CHECK (status IN ('pending', 'confirmed')),
  ADD COLUMN IF NOT EXISTS received_by_portal_user_id uuid REFERENCES portal_users(id),
  ADD COLUMN IF NOT EXISTS confirmed_by uuid REFERENCES portal_users(id),
  ADD COLUMN IF NOT EXISTS confirmed_at timestamptz;

DROP FUNCTION IF EXISTS public.record_counter_remittance(uuid, numeric, text);

CREATE OR REPLACE FUNCTION public.record_counter_remittance(p_counter_id uuid, p_amount_pkr numeric, p_received_by uuid, p_note text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_id uuid;
  v_fleet_id uuid;
  v_is_owner boolean;
  v_role varchar;
  v_my_counter_id uuid;
BEGIN
  SELECT c.fleet_id INTO v_fleet_id FROM fleet_counters c WHERE c.id = p_counter_id;
  IF v_fleet_id IS NULL THEN RAISE EXCEPTION 'Counter not found.' USING ERRCODE = 'P0001'; END IF;

  v_is_owner := EXISTS (SELECT 1 FROM fleets f WHERE f.id = v_fleet_id AND f.owning_portal_user_id = v_portal_user_id);
  SELECT fs.role, fs.counter_id INTO v_role, v_my_counter_id FROM fleet_staff fs WHERE fs.fleet_id = v_fleet_id AND fs.portal_user_id = v_portal_user_id;

  IF NOT (
    v_is_owner
    OR v_role = 'accountant'
    OR (fleet_staff_role_has_permission(v_fleet_id, v_role, 'cash') AND v_my_counter_id = p_counter_id)
  ) THEN
    RAISE EXCEPTION 'You do not have remittance access on this counter.' USING ERRCODE = 'P0001';
  END IF;

  IF p_amount_pkr IS NULL OR p_amount_pkr <= 0 THEN RAISE EXCEPTION 'Enter a real amount.' USING ERRCODE = 'P0001'; END IF;

  IF p_received_by IS NULL OR NOT (
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = v_fleet_id AND f.owning_portal_user_id = p_received_by)
    OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = v_fleet_id AND fs.portal_user_id = p_received_by AND fs.role = 'accountant')
  ) THEN
    RAISE EXCEPTION 'Pick who you handed this cash to.' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO fleet_counter_remittances (counter_id, amount_pkr, note, recorded_by_portal_user_id, received_by_portal_user_id, status)
  VALUES (p_counter_id, p_amount_pkr, nullif(trim(coalesce(p_note, '')), ''), v_portal_user_id, p_received_by, 'pending')
  RETURNING id INTO v_id;
  PERFORM log_fleet_action(v_fleet_id, 'counter_remittance_recorded', jsonb_build_object('counter_id', p_counter_id, 'amount_pkr', p_amount_pkr, 'received_by', p_received_by));
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.fleet_cash_receivers(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT CASE WHEN
      EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (
        SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id()
          AND (fs.role = 'accountant' OR fleet_staff_role_has_permission(p_fleet_id, fs.role, 'cash'))
      )
    THEN (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('portal_user_id', x.portal_user_id, 'full_name', x.full_name, 'role', x.role) ORDER BY (x.role = 'owner') DESC, x.full_name), '[]'::jsonb)
      FROM (
        SELECT f.owning_portal_user_id AS portal_user_id, pu.full_name, 'owner' AS role
        FROM fleets f JOIN portal_users pu ON pu.id = f.owning_portal_user_id
        WHERE f.id = p_fleet_id
        UNION ALL
        SELECT fs.portal_user_id, pu.full_name, 'accountant'
        FROM fleet_staff fs JOIN portal_users pu ON pu.id = fs.portal_user_id
        WHERE fs.fleet_id = p_fleet_id AND fs.role = 'accountant'
      ) x
    )
    ELSE '[]'::jsonb
  END;
$function$;

CREATE OR REPLACE FUNCTION public.fleet_pending_counter_remittances(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', r.id, 'amount_pkr', r.amount_pkr, 'note', r.note, 'created_at', r.created_at,
    'counter_label', fc.city || COALESCE(' · ' || fc.name, ''),
    'recorded_by_name', pu.full_name
  ) ORDER BY r.created_at), '[]'::jsonb)
  FROM fleet_counter_remittances r
  JOIN fleet_counters fc ON fc.id = r.counter_id
  LEFT JOIN portal_users pu ON pu.id = r.recorded_by_portal_user_id
  WHERE fc.fleet_id = p_fleet_id AND r.status = 'pending'
    AND (
      r.received_by_portal_user_id = current_portal_user_id()
      OR EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR (SELECT fs.role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id()) = 'accountant'
    );
$function$;

CREATE OR REPLACE FUNCTION public.confirm_counter_remittance(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_counter_id uuid; v_fleet_id uuid; v_received_by uuid; v_portal_user_id uuid := current_portal_user_id(); v_role varchar;
BEGIN
  SELECT counter_id, received_by_portal_user_id INTO v_counter_id, v_received_by
    FROM fleet_counter_remittances WHERE id = p_id AND status = 'pending' FOR UPDATE;
  IF v_counter_id IS NULL THEN RAISE EXCEPTION 'Remittance not found or already confirmed.' USING ERRCODE = 'P0001'; END IF;

  SELECT fc.fleet_id INTO v_fleet_id FROM fleet_counters fc WHERE fc.id = v_counter_id;
  SELECT fs.role INTO v_role FROM fleet_staff fs WHERE fs.fleet_id = v_fleet_id AND fs.portal_user_id = v_portal_user_id;

  IF NOT (
    v_received_by = v_portal_user_id
    OR EXISTS (SELECT 1 FROM fleets f WHERE f.id = v_fleet_id AND f.owning_portal_user_id = v_portal_user_id)
    OR v_role = 'accountant'
  ) THEN
    RAISE EXCEPTION 'Only the person this was handed to, or the owner/accountant, can confirm it.' USING ERRCODE = 'P0001';
  END IF;

  UPDATE fleet_counter_remittances SET status = 'confirmed', confirmed_by = v_portal_user_id, confirmed_at = now() WHERE id = p_id;
  PERFORM log_fleet_action(v_fleet_id, 'counter_remittance_confirmed', jsonb_build_object('remittance_id', p_id, 'counter_id', v_counter_id));
END;
$function$;

GRANT EXECUTE ON FUNCTION public.set_route_day_delay(uuid, date, varchar, integer, varchar) TO authenticated;
REVOKE ALL ON FUNCTION public.set_route_day_delay(uuid, date, varchar, integer, varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_route_stop(uuid, varchar, varchar, numeric, numeric, uuid, integer) TO authenticated;
REVOKE ALL ON FUNCTION public.create_route_stop(uuid, varchar, varchar, numeric, numeric, uuid, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_route_stop(uuid, varchar, varchar, numeric, numeric, uuid, integer, uuid, time, time) TO authenticated;
REVOKE ALL ON FUNCTION public.create_route_stop(uuid, varchar, varchar, numeric, numeric, uuid, integer, uuid, time, time) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.driver_request_substitute(uuid, uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.driver_request_substitute(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_manual_booking(uuid, date, integer, varchar, numeric, uuid, varchar, varchar, uuid, uuid, integer[], varchar, jsonb, numeric, numeric, varchar, uuid, numeric, numeric) TO authenticated;
REVOKE ALL ON FUNCTION public.record_manual_booking(uuid, date, integer, varchar, numeric, uuid, varchar, varchar, uuid, uuid, integer[], varchar, jsonb, numeric, numeric, varchar, uuid, numeric, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_counter_remittance(uuid, numeric, uuid, text) TO authenticated;
REVOKE ALL ON FUNCTION public.record_counter_remittance(uuid, numeric, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fleet_cash_receivers(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.fleet_cash_receivers(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fleet_pending_counter_remittances(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.fleet_pending_counter_remittances(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.confirm_counter_remittance(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.confirm_counter_remittance(uuid) FROM PUBLIC, anon;

-- ============================================================
-- S3. Data correction, approved by Rizwan 2026-12-24.
-- Live audit found terminal_staff on fleet "QA Peshawar-Karachi Coaches"
-- (0ad2186e-6cd6-4369-81f2-74bda2d30558) was explicitly granted cash +
-- staff_payroll on 2026-12-22 by the fleet owner — not a shipped code
-- default (no seed path exists anywhere in this schema; every fresh
-- fleet/staff starts all-false). Rizwan's decision: staff_payroll off
-- (a terminal_staff member should not be setting/paying salaries
-- fleet-wide), cash stays on (it's what lets them hand over their own
-- counter's money — already narrowed to their own counter by 1160).
UPDATE fleet_role_permissions SET can_edit = false
  WHERE fleet_id = '0ad2186e-6cd6-4369-81f2-74bda2d30558'
    AND role = 'terminal_staff' AND module = 'staff_payroll';
