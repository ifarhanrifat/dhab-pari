-- Ticket correction for counter (manual) bookings (item 3 from Rizwan's
-- live test of qastaffpeshawar, 2026-12-24): "No ticket correction: name,
-- phone, boarding stop, drop-off stop and fare can't be edited." Today
-- the only edit mechanism is reschedule_manual_booking (date + optional
-- seat reassignment), with no way to fix a misspelled name, wrong phone,
-- wrong stop or a fare entered wrong at the counter -- and its own toast
-- always reads "booking rescheduled" even when only the seat moved and
-- the date never changed (fixed on the frontend side of this same item,
-- not here).
--
-- correct_manual_booking() reuses the exact 3-line can_manage_vehicle /
-- fleet_staff_accountant_blocked / is_my_counter_or_admin gate every
-- other manual-booking-write RPC already uses, logs a changelog entry
-- via the existing fleet_audit_log (log_fleet_action) -- the
-- fleet-scoped, portal_user-identified audit trail already used for
-- counter_remittance_recorded etc., not the unrelated admin-finance
-- audit_log (021/023) which doesn't cover this table or this actor
-- identity -- and, when the fare actually changes, posts a correcting
-- marketplace-commission voucher for the delta so the commission
-- voucher record_manual_booking already posted at sale time doesn't go
-- silently stale (mirrors the reversal voucher cancel_manual_booking
-- already posts on a cancellation, just for a delta instead of a full
-- reverse). Counter cash itself needs no separate adjustment --
-- fleet_counter_cash_positions already sums total_amount_pkr live on
-- every load, confirmed by reading it directly.

CREATE OR REPLACE FUNCTION public.correct_manual_booking(
  p_id uuid,
  p_passenger_name character varying,
  p_passenger_mobile character varying DEFAULT NULL::character varying,
  p_board_stop_id uuid DEFAULT NULL::uuid,
  p_alight_stop_id uuid DEFAULT NULL::uuid,
  p_total_amount_pkr numeric DEFAULT NULL::numeric
)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  IF NOT is_my_counter_or_admin(mb.counter_id) THEN RAISE EXCEPTION 'You can only manage bookings sold at your own terminal.' USING ERRCODE = 'P0001'; END IF;
  IF mb.status != 'confirmed' THEN RAISE EXCEPTION 'This booking can no longer be corrected.' USING ERRCODE = 'P0001'; END IF;
  -- "available until boarding" (Rizwan's words) -- once boarded, a name/
  -- fare/stop correction can no longer change what already happened.
  IF mb.boarded_at IS NOT NULL THEN RAISE EXCEPTION 'This passenger has already boarded.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v FROM vehicles WHERE id = r.vehicle_id;

  IF v_new_name = '' THEN RAISE EXCEPTION 'Enter the passenger''s name.' USING ERRCODE = 'P0001'; END IF;
  IF p_total_amount_pkr IS NULL OR p_total_amount_pkr < 0 THEN RAISE EXCEPTION 'Enter the fare collected.' USING ERRCODE = 'P0001'; END IF;

  -- Boarding/alighting stop changes shift this booking's seat segment
  -- (board_order/alight_order) -- re-validate and recompute it the same
  -- way reschedule_manual_booking already does, excluding this
  -- booking's own seat row from the overlap check by deleting and
  -- re-inserting rather than updating in place (buses with no specific
  -- seat numbers have no rows here, so this is a no-op for them).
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

  UPDATE manual_ride_bookings SET
    passenger_name = v_new_name, passenger_mobile = v_new_mobile,
    board_stop_id = p_board_stop_id, alight_stop_id = p_alight_stop_id,
    total_amount_pkr = p_total_amount_pkr
  WHERE id = p_id;

  -- Fare changed and a commission voucher was already posted at sale
  -- time (record_manual_booking) -- correct it by the delta rather than
  -- leaving it silently stale, same reversal-voucher convention
  -- cancel_manual_booking already uses, just for a partial amount.
  IF p_total_amount_pkr IS DISTINCT FROM mb.total_amount_pkr AND mb.commission_voucher_id IS NOT NULL THEN
    SELECT amount_pkr INTO v_old_commission FROM vouchers WHERE id = mb.commission_voucher_id AND reversed_by_voucher_id IS NULL;
    IF FOUND THEN
      v_commission_pct := vehicle_commission_pct(v.vehicle_type, r.classification);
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
  END IF;

  PERFORM log_fleet_action(v.fleet_id, 'manual_booking_corrected', jsonb_build_object('manual_ride_booking_id', p_id, 'ticket_no', mb.ticket_no, 'changes', v_changes));
END;
$function$;

GRANT EXECUTE ON FUNCTION public.correct_manual_booking(uuid, character varying, character varying, uuid, uuid, numeric) TO authenticated;
REVOKE ALL ON FUNCTION public.correct_manual_booking(uuid, character varying, character varying, uuid, uuid, numeric) FROM PUBLIC, anon;

-- The Found-booking list had no boarding/drop-off stop fields at all
-- (confirmed: FoundBooking never selected them) -- the correction form
-- needs both the raw id (to prefill the stop picker) and a label (to
-- show without a second round trip) for each.
CREATE OR REPLACE FUNCTION public.fleet_search_bookings(p_fleet_id uuid, p_query text DEFAULT NULL::text, p_travel_date date DEFAULT NULL::date, p_status text DEFAULT NULL::text)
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
      'board_stop_id', mb.board_stop_id, 'board_stop_label', bs.label, 'alight_stop_id', mb.alight_stop_id, 'alight_stop_label', als.label
    ) AS row
    FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
    LEFT JOIN vehicle_categories vc ON vc.id = v.category_id
    LEFT JOIN route_stops bs ON bs.id = mb.board_stop_id
    LEFT JOIN route_stops als ON als.id = mb.alight_stop_id
    WHERE v.fleet_id = p_fleet_id
      AND (p_travel_date IS NULL OR mb.travel_date = p_travel_date)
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
      'board_stop_id', rb.board_stop_id, 'board_stop_label', bs.label, 'alight_stop_id', rb.alight_stop_id, 'alight_stop_label', als.label
    ) AS row
    FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
    LEFT JOIN vehicle_categories vc ON vc.id = v.category_id
    JOIN portal_users pu ON pu.id = rb.portal_user_id
    LEFT JOIN route_stops bs ON bs.id = rb.board_stop_id
    LEFT JOIN route_stops als ON als.id = rb.alight_stop_id
    WHERE v.fleet_id = p_fleet_id
      AND (p_travel_date IS NULL OR rb.travel_date = p_travel_date)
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
