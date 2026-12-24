-- Dec 24 review, Plan 1 (security), items 1.2-1.4 backend half. 1.1 was
-- pure frontend (route/data gating already proven live elsewhere in this
-- app, see fleet/page.tsx, vehicles/page.tsx, offers/page.tsx same day).
--
-- No parameter list changes on any existing function below, so no
-- DROP FUNCTION is needed before these CREATE OR REPLACE statements.

-- 1.2: record_manual_booking already forced a terminal_staff booking onto
-- their own counter server-side (S2 fix) -- but it did so by silently
-- rewriting whatever the client sent, never refusing it. The review's
-- own acceptance test ("a booking sent with another counter's id is
-- refused by the server") wants a hard refusal, not a silent correction
-- -- also the more useful signal if a client is ever sending the wrong
-- id by mistake or otherwise.
CREATE OR REPLACE FUNCTION public.record_manual_booking(p_route_id uuid, p_travel_date date, p_seats integer, p_passenger_name character varying, p_total_amount_pkr numeric, p_counter_id uuid DEFAULT NULL::uuid, p_passenger_mobile character varying DEFAULT NULL::character varying, p_payment_method character varying DEFAULT 'cash'::character varying, p_board_stop_id uuid DEFAULT NULL::uuid, p_alight_stop_id uuid DEFAULT NULL::uuid, p_seat_numbers integer[] DEFAULT NULL::integer[], p_emergency_contact_phone character varying DEFAULT NULL::character varying, p_passengers jsonb DEFAULT NULL::jsonb, p_pickup_lat numeric DEFAULT NULL::numeric, p_pickup_lng numeric DEFAULT NULL::numeric, p_pickup_point character varying DEFAULT NULL::character varying, p_return_leg_of uuid DEFAULT NULL::uuid, p_discount_pct numeric DEFAULT 0, p_discount_value numeric DEFAULT 0, p_override_reason text DEFAULT NULL::text)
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

  -- 1.2, 2026-12-24: a terminal_staff member with an assigned counter can
  -- only ever sell against their own counter -- refuse server-side if the
  -- client sent anything else (previously silently rewritten instead).
  SELECT * INTO v_fleet_staff FROM fleet_staff WHERE portal_user_id = v_portal_user_id AND fleet_id = v_vehicle.fleet_id;
  IF FOUND AND v_fleet_staff.role = 'terminal_staff' AND v_fleet_staff.counter_id IS NOT NULL
     AND p_counter_id IS DISTINCT FROM v_fleet_staff.counter_id THEN
    RAISE EXCEPTION 'You can only record bookings at your own counter.' USING ERRCODE = 'P0001';
  END IF;

  IF p_board_stop_id IS NULL
     AND p_travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date
     AND EXISTS (SELECT 1 FROM route_runs WHERE route_id = p_route_id AND direction = 'outbound' AND ended_at IS NULL AND (started_at AT TIME ZONE 'Asia/Karachi')::date = p_travel_date)
  THEN
    RAISE EXCEPTION 'This bus has already left % today — sell a seat for a stop further along the route, or a different date.', v_route.origin USING ERRCODE = 'P0001';
  END IF;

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

-- 1.3: admin's block button and hard delete on the bus page both wrote
-- straight to the vehicles table from the client with no audit trail,
-- and delete was irreversible. Route both through RPCs that log to the
-- vehicle's own fleet's audit log (same fleet_audit_log table/viewer the
-- driver-reassignment action already writes to and the Staff page
-- already shows), and turn delete into an archive.
ALTER TABLE vehicles ADD COLUMN IF NOT EXISTS archived_at timestamptz;
ALTER TABLE vehicles ADD COLUMN IF NOT EXISTS archived_by uuid REFERENCES admin_users(id);

CREATE OR REPLACE FUNCTION public.admin_toggle_vehicle_active(p_vehicle_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_vehicle vehicles%ROWTYPE; v_new_state boolean;
BEGIN
  IF NOT current_admin_permission('manage_parties') THEN RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = p_vehicle_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found.' USING ERRCODE = 'P0001'; END IF;
  v_new_state := NOT v_vehicle.is_active;
  UPDATE vehicles SET is_active = v_new_state WHERE id = p_vehicle_id;
  INSERT INTO audit_log (table_name, record_id, action, record_data, old_data, system, summary, actor_id, actor_name, tenant_id)
  VALUES ('vehicles', p_vehicle_id, CASE WHEN v_new_state THEN 'unblock' ELSE 'block' END,
    jsonb_build_object('is_active', v_new_state), jsonb_build_object('is_active', v_vehicle.is_active), 'donors_projects',
    (CASE WHEN v_new_state THEN 'Unblocked vehicle ' ELSE 'Blocked vehicle ' END) || COALESCE(v_vehicle.vehicle_number, v_vehicle.vehicle_type) || ' — ' || v_vehicle.owner_name,
    current_admin_user_id(), current_admin_name(), v_vehicle.tenant_id);
  IF v_vehicle.fleet_id IS NOT NULL THEN
    PERFORM log_fleet_action(v_vehicle.fleet_id, CASE WHEN v_new_state THEN 'vehicle_unblocked_by_admin' ELSE 'vehicle_blocked_by_admin' END,
      jsonb_build_object('vehicle_id', p_vehicle_id, 'admin_name', current_admin_name()));
  END IF;
  RETURN v_new_state;
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_archive_vehicle(p_vehicle_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_vehicle vehicles%ROWTYPE;
BEGIN
  IF NOT current_admin_permission('delete_transactions') THEN RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = p_vehicle_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found.' USING ERRCODE = 'P0001'; END IF;
  IF v_vehicle.archived_at IS NOT NULL THEN RAISE EXCEPTION 'This vehicle is already archived.' USING ERRCODE = 'P0001'; END IF;
  UPDATE vehicles SET archived_at = now(), archived_by = current_admin_user_id(), is_active = false WHERE id = p_vehicle_id;
  INSERT INTO audit_log (table_name, record_id, action, record_data, system, summary, actor_id, actor_name, tenant_id)
  VALUES ('vehicles', p_vehicle_id, 'archive', to_jsonb(v_vehicle), 'donors_projects',
    'Archived vehicle ' || COALESCE(v_vehicle.vehicle_number, v_vehicle.vehicle_type) || ' — ' || v_vehicle.owner_name,
    current_admin_user_id(), current_admin_name(), v_vehicle.tenant_id);
  IF v_vehicle.fleet_id IS NOT NULL THEN
    PERFORM log_fleet_action(v_vehicle.fleet_id, 'vehicle_archived_by_admin', jsonb_build_object('vehicle_id', p_vehicle_id, 'admin_name', current_admin_name()));
  END IF;
END;
$function$;

-- 1.4: cancel_manual_booking already computes and stores a real
-- refund_pct/refund_amount_pkr from the owner's refund tiers (item 9).
-- cancel_ride_booking computes the same thing, but only when the RIDER
-- cancels their own confirmed booking -- a fleet manager/terminal staff
-- cancelling the same booking fell through to the 100% default and
-- never persisted refund_pct/refund_amount_pkr at all (no columns for
-- it even existed). Widened to cover staff too, and the figures are now
-- stored so a later search can show what was actually decided.
ALTER TABLE ride_bookings ADD COLUMN IF NOT EXISTS refund_pct numeric;
ALTER TABLE ride_bookings ADD COLUMN IF NOT EXISTS refund_amount_pkr numeric;

CREATE OR REPLACE FUNCTION public.ride_booking_cancellation_quote(p_booking_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  b ride_bookings%ROWTYPE; r vehicle_routes%ROWTYPE;
  v_portal_user_id uuid := current_portal_user_id();
  v_departure timestamptz; v_hours_before numeric; v_has_tiers boolean;
  v_refund_pct numeric := 100;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM vehicle_routes WHERE id = b.route_id;
  IF NOT (
    (v_portal_user_id IS NOT NULL AND b.portal_user_id = v_portal_user_id)
    OR COALESCE(current_admin_permission('post_transactions'), false)
    OR can_manage_vehicle(r.vehicle_id)
  ) THEN
    RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001';
  END IF;

  IF b.status != 'confirmed' THEN
    RETURN jsonb_build_object('refund_pct', 100, 'refund_amount_pkr', b.total_amount_pkr, 'total_amount_pkr', b.total_amount_pkr);
  END IF;

  -- Mirrors cancel_ride_booking's own computation exactly, so this
  -- preview always matches what cancelling actually does.
  v_departure := (b.travel_date + COALESCE(r.departure_time, '00:00'::time)) AT TIME ZONE 'Asia/Karachi';
  SELECT EXISTS(SELECT 1 FROM route_refund_tiers WHERE route_id = r.id) INTO v_has_tiers;
  IF v_has_tiers THEN
    v_hours_before := extract(epoch FROM (v_departure - now())) / 3600;
    v_refund_pct := COALESCE(
      (SELECT refund_pct FROM route_refund_tiers WHERE route_id = r.id AND min_hours_before_departure <= v_hours_before ORDER BY min_hours_before_departure DESC LIMIT 1),
      0
    );
  ELSE
    v_refund_pct := CASE WHEN v_departure - now() < interval '2 hours' THEN 0 ELSE 100 END;
  END IF;

  RETURN jsonb_build_object('refund_pct', v_refund_pct, 'refund_amount_pkr', round(b.total_amount_pkr * v_refund_pct / 100, 2), 'total_amount_pkr', b.total_amount_pkr);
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
    IF v.portal_user_id IS NOT NULL THEN
      INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
      VALUES (v.portal_user_id, 'ride_booking_cancelled', 'A rider cancelled',
        'A seat booking for ' || r.origin || ' → ' || r.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' was cancelled'
          || (CASE WHEN v_is_ghost THEN ' (the route never departed).' WHEN v_late AND v_refund_pct = 0 THEN ' (late — no refund).' WHEN v_late THEN ' (late — ' || round(v_refund_pct) || '% refund).' ELSE '.' END), '/my-vehicle');
    END IF;
  ELSE
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (b.portal_user_id, 'ride_booking_cancelled', 'Your booking was cancelled',
      'Your seat booking for ' || r.origin || ' → ' || r.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' was cancelled.'
        || COALESCE(' ' || trim(p_reason), ''), '/accounts');
  END IF;

  RETURN jsonb_build_object('status', 'cancelled', 'was_late', v_late, 'refund_pct', v_refund_pct, 'reversed', b.status = 'confirmed' AND v_refund_pct > 0);
END;
$function$;

-- 1.4: the staff booking-search list never showed what a cancelled
-- booking was cancelled for or what refund it carried, for either
-- booking source -- "appears in the booking's history" needs this.
CREATE OR REPLACE FUNCTION public.fleet_search_bookings(p_fleet_id uuid, p_query text DEFAULT NULL::text, p_travel_date date DEFAULT NULL::date, p_status text DEFAULT NULL::text, p_route_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_result jsonb; v_q text := nullif(trim(coalesce(p_query, '')), '');
BEGIN
  IF NOT (EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id())) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(row ORDER BY row->>'travel_date' DESC), '[]'::jsonb) INTO v_result FROM (
    SELECT jsonb_build_object(
      'id', mb.id, 'source', 'manual', 'passenger_name', mb.passenger_name, 'passenger_mobile', mb.passenger_mobile,
      'route_id', mb.route_id, 'origin', vr.origin, 'destination', vr.destination, 'owner_name', v.owner_name,
      'travel_date', mb.travel_date, 'seats', mb.seats, 'amount_pkr', mb.total_amount_pkr,
      'status', mb.status, 'payment_method', mb.payment_method, 'counter_id', mb.counter_id,
      'vehicle_id', v.id, 'is_van_kind', vc.vehicle_kind = 'van', 'total_seats', v.total_seats, 'is_sleeper', v.is_sleeper,
      'seat_numbers', (SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.manual_ride_booking_id = mb.id),
      'ticket_no', mb.ticket_no, 'boarded_at', mb.boarded_at, 'vehicle_number', v.vehicle_number, 'service_code', vr.service_code,
      'emergency_contact_phone', mb.emergency_contact_phone, 'luggage_note', mb.luggage_note,
      'seat_accepted_at', NULL::timestamptz, 'dropped_off_at', mb.dropped_off_at,
      'board_stop_id', mb.board_stop_id, 'board_stop_label', bs.label, 'alight_stop_id', mb.alight_stop_id, 'alight_stop_label', als.label,
      'discount_pct', mb.discount_pct, 'discount_value', mb.discount_value,
      'cancellation_reason', mb.cancellation_reason, 'refund_pct', mb.refund_pct, 'refund_amount_pkr', mb.refund_amount_pkr, 'cancelled_at', mb.cancelled_at
    ) AS row
    FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
    LEFT JOIN vehicle_categories vc ON vc.id = v.category_id
    LEFT JOIN route_stops bs ON bs.id = mb.board_stop_id
    LEFT JOIN route_stops als ON als.id = mb.alight_stop_id
    WHERE v.fleet_id = p_fleet_id
      AND (p_travel_date IS NULL OR mb.travel_date = p_travel_date)
      AND (p_route_id IS NULL OR mb.route_id = p_route_id)
      AND (v_q IS NULL OR mb.passenger_name ILIKE '%' || v_q || '%' OR mb.passenger_mobile ILIKE '%' || v_q || '%' OR mb.ticket_no ILIKE '%' || v_q || '%')
      AND (
        (p_status IS NULL AND mb.status = 'confirmed')
        OR p_status = 'all'
        OR (p_status = 'confirmed' AND mb.status = 'confirmed')
        OR (p_status = 'cancelled' AND mb.status = 'cancelled')
        OR (p_status = 'no_show' AND mb.status = 'no_show')
      )

    UNION ALL

    SELECT jsonb_build_object(
      'id', rb.id, 'source', 'app', 'passenger_name', pu.full_name, 'passenger_mobile', pu.mobile,
      'route_id', rb.route_id, 'origin', vr.origin, 'destination', vr.destination, 'owner_name', v.owner_name,
      'travel_date', rb.travel_date, 'seats', rb.seats, 'amount_pkr', rb.total_amount_pkr,
      'status', rb.status, 'payment_method', rb.announced_method, 'counter_id', NULL,
      'vehicle_id', v.id, 'is_van_kind', vc.vehicle_kind = 'van', 'total_seats', v.total_seats, 'is_sleeper', v.is_sleeper,
      'seat_numbers', (SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.ride_booking_id = rb.id),
      'ticket_no', rb.ticket_no, 'boarded_at', rb.boarded_at, 'vehicle_number', v.vehicle_number, 'service_code', vr.service_code,
      'emergency_contact_phone', NULL, 'luggage_note', rb.luggage_note,
      'seat_accepted_at', rb.seat_accepted_at, 'dropped_off_at', rb.dropped_off_at,
      'board_stop_id', rb.board_stop_id, 'board_stop_label', bs.label, 'alight_stop_id', rb.alight_stop_id, 'alight_stop_label', als.label,
      'discount_pct', NULL::numeric, 'discount_value', NULL::numeric,
      'cancellation_reason', rb.cancellation_reason, 'refund_pct', rb.refund_pct, 'refund_amount_pkr', rb.refund_amount_pkr, 'cancelled_at', rb.cancelled_at
    ) AS row
    FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
    LEFT JOIN vehicle_categories vc ON vc.id = v.category_id
    JOIN portal_users pu ON pu.id = rb.portal_user_id
    LEFT JOIN route_stops bs ON bs.id = rb.board_stop_id
    LEFT JOIN route_stops als ON als.id = rb.alight_stop_id
    WHERE v.fleet_id = p_fleet_id
      AND (p_travel_date IS NULL OR rb.travel_date = p_travel_date)
      AND (p_route_id IS NULL OR rb.route_id = p_route_id)
      AND (v_q IS NULL OR pu.full_name ILIKE '%' || v_q || '%' OR pu.mobile ILIKE '%' || v_q || '%' OR rb.ticket_no ILIKE '%' || v_q || '%')
      AND (
        (p_status IS NULL AND rb.status IN ('announced', 'confirmed'))
        OR p_status = 'all'
        OR (p_status = 'confirmed' AND rb.status = 'confirmed')
        OR (p_status = 'pending' AND rb.status = 'announced')
        OR (p_status = 'cancelled' AND rb.status IN ('cancelled', 'rejected'))
        OR (p_status = 'no_show' AND rb.status = 'no_show')
      )
  ) rows;
  RETURN v_result;
END;
$function$;
