-- Dec 27 fix order, M5 (money): correct_manual_booking's commission-
-- delta correction read the OLD commission off the original booking
-- voucher's stored amount_pkr, which is never updated after the first
-- correction posts its delta -- a second correction on the same
-- booking recomputed the delta against that same stale original
-- amount instead of the fare actually on record after the first
-- correction, so each further correction re-counted the earlier
-- delta on top of the new one (the deltas compound). mb.total_amount_
-- pkr (read before this function's own UPDATE runs) always holds the
-- correct current fare regardless of how many times it's been
-- corrected before, so deriving the "old" commission from it via the
-- same formula used everywhere else removes the dependency on the
-- voucher's frozen amount entirely.
create or replace function public.correct_manual_booking(p_id uuid, p_passenger_name character varying, p_passenger_mobile character varying DEFAULT NULL::character varying, p_board_stop_id uuid DEFAULT NULL::uuid, p_alight_stop_id uuid DEFAULT NULL::uuid, p_total_amount_pkr numeric DEFAULT NULL::numeric)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  mb manual_ride_bookings%ROWTYPE;
  r vehicle_routes%ROWTYPE;
  v vehicles%ROWTYPE;
  v_new_name varchar := trim(coalesce(p_passenger_name, ''));
  v_new_mobile varchar := nullif(trim(coalesce(p_passenger_mobile, '')), '');
  v_changes jsonb := '[]'::jsonb;
  v_lo int; v_hi int; v_sn int; v_seat_numbers int[];
  v_old_commission numeric; v_new_commission numeric; v_commission_pct numeric; v_commission_delta numeric;
  v_commission_account uuid; v_vehicle_account uuid;
BEGIN
  SELECT * INTO mb FROM manual_ride_bookings WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM vehicle_routes WHERE id = mb.route_id;
  IF NOT can_manage_vehicle(r.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  IF fleet_staff_accountant_blocked(r.vehicle_id) THEN RAISE EXCEPTION 'Accountants do not handle bookings on this fleet.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v FROM vehicles WHERE id = r.vehicle_id;
  IF NOT is_my_counter_or_admin(mb.counter_id, v.fleet_id) THEN RAISE EXCEPTION 'You can only manage bookings sold at your own terminal.' USING ERRCODE = 'P0001'; END IF;
  IF mb.status != 'confirmed' THEN RAISE EXCEPTION 'This booking can no longer be corrected.' USING ERRCODE = 'P0001'; END IF;
  -- "available until boarding" (Rizwan's words) -- once boarded, a name/
  -- fare/stop correction can no longer change what already happened.
  IF mb.boarded_at IS NOT NULL THEN RAISE EXCEPTION 'This passenger has already boarded.' USING ERRCODE = 'P0001'; END IF;

  IF v_new_name = '' THEN RAISE EXCEPTION 'Enter the passenger''s name.' USING ERRCODE = 'P0001'; END IF;
  IF p_total_amount_pkr IS NULL OR p_total_amount_pkr < 0 THEN RAISE EXCEPTION 'Enter the fare collected.' USING ERRCODE = 'P0001'; END IF;

  IF p_board_stop_id IS DISTINCT FROM mb.board_stop_id OR p_alight_stop_id IS DISTINCT FROM mb.alight_stop_id THEN
    v_lo := seat_stop_order(p_board_stop_id, -1);
    v_hi := seat_stop_order(p_alight_stop_id, 2000000000);
    SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) INTO v_seat_numbers
      FROM ride_booking_seat_numbers sn WHERE sn.manual_ride_booking_id = p_id;
    IF v_seat_numbers IS NOT NULL THEN
      DELETE FROM ride_booking_seat_numbers WHERE manual_ride_booking_id = p_id;
      FOREACH v_sn IN ARRAY v_seat_numbers LOOP
        PERFORM assert_seat_segment_free(mb.route_id, mb.travel_date, mb.direction, v_sn, v_lo, v_hi);
        INSERT INTO ride_booking_seat_numbers (manual_ride_booking_id, route_id, travel_date, direction, seat_number, board_order, alight_order)
        VALUES (p_id, mb.route_id, mb.travel_date, mb.direction, v_sn, v_lo, v_hi);
      END LOOP;
    END IF;
  END IF;

  IF v_new_name IS DISTINCT FROM mb.passenger_name THEN
    v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'passenger_name', 'old', mb.passenger_name, 'new', v_new_name));
  END IF;
  IF v_new_mobile IS DISTINCT FROM mb.passenger_mobile THEN
    v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'passenger_mobile', 'old', mb.passenger_mobile, 'new', v_new_mobile));
  END IF;
  IF p_board_stop_id IS DISTINCT FROM mb.board_stop_id THEN
    v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'board_stop_id', 'old', mb.board_stop_id, 'new', p_board_stop_id));
  END IF;
  IF p_alight_stop_id IS DISTINCT FROM mb.alight_stop_id THEN
    v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'alight_stop_id', 'old', mb.alight_stop_id, 'new', p_alight_stop_id));
  END IF;
  IF p_total_amount_pkr IS DISTINCT FROM mb.total_amount_pkr THEN
    v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'total_amount_pkr', 'old', mb.total_amount_pkr, 'new', p_total_amount_pkr));
  END IF;

  IF jsonb_array_length(v_changes) = 0 THEN RETURN; END IF;

  IF p_total_amount_pkr IS DISTINCT FROM mb.total_amount_pkr AND mb.commission_voucher_id IS NOT NULL THEN
    v_commission_pct := vehicle_commission_pct(v.vehicle_type, r.classification);
    v_old_commission := round(mb.total_amount_pkr * v_commission_pct / 100, 2);
    v_new_commission := round(p_total_amount_pkr * v_commission_pct / 100, 2);
    v_commission_delta := v_new_commission - v_old_commission;
    IF v_commission_delta != 0 THEN
      v_vehicle_account := ensure_vehicle_account(v.id);
      SELECT id INTO v_commission_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-4050' AND tenant_id = v.tenant_id;
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
      VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
        'Fare correction adjustment — ' || r.origin || ' → ' || r.destination || ' counter ticket ' || COALESCE(mb.ticket_no, mb.id::text),
        abs(v_commission_delta),
        CASE WHEN v_commission_delta > 0 THEN v_commission_account ELSE v_vehicle_account END,
        CASE WHEN v_commission_delta > 0 THEN v_vehicle_account ELSE v_commission_account END,
        v.owner_name);
    END IF;
  END IF;

  UPDATE manual_ride_bookings SET
    passenger_name = v_new_name, passenger_mobile = v_new_mobile,
    board_stop_id = p_board_stop_id, alight_stop_id = p_alight_stop_id,
    total_amount_pkr = p_total_amount_pkr
  WHERE id = p_id;

  PERFORM log_fleet_action(v.fleet_id, 'manual_booking_corrected', jsonb_build_object('manual_ride_booking_id', p_id, 'ticket_no', mb.ticket_no, 'changes', v_changes));
END;
$function$;
