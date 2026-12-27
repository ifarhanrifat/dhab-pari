-- F2, Dec 27 fix order: "Booking lookup without an account (ticket
-- number + mobile shows ticket, allows cancel with refund tier
-- shown)." ticket_no is a 'DP-' + 7-char base-36 code (generate_ticket_
-- no, migration 1185) -- 36^7 (~78 billion) combinations, so an exact
-- ticket_no + passenger_mobile match is not realistically guessable;
-- that match IS the authorization here, there being no portal session
-- to check instead.
--
-- lookup_ride_booking_by_ticket mirrors the read side a signed-in
-- rider already gets elsewhere, plus what cancel_ride_booking's refund
-- percentage WOULD be right now, so the cancel screen can show the
-- real policy before the rider commits (F5) instead of only after.
CREATE OR REPLACE FUNCTION public.lookup_ride_booking_by_ticket(p_ticket_no text, p_mobile text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  b ride_bookings%ROWTYPE; r vehicle_routes%ROWTYPE; v vehicles%ROWTYPE;
  v_has_tiers boolean; v_refund_pct_if_cancelled_now numeric := 100;
  v_departure timestamptz; v_hours_before numeric;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE ticket_no = trim(p_ticket_no) AND passenger_mobile = trim(p_mobile);
  IF NOT FOUND THEN RAISE EXCEPTION 'No booking found for that ticket number and mobile number.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM vehicle_routes WHERE id = b.route_id;
  SELECT * INTO v FROM vehicles WHERE id = r.vehicle_id;

  IF b.status = 'confirmed' THEN
    v_departure := (b.travel_date + COALESCE(CASE WHEN b.direction = 'return' THEN r.return_departure_time ELSE r.departure_time END, '00:00'::time)) AT TIME ZONE 'Asia/Karachi';
    SELECT EXISTS(SELECT 1 FROM route_refund_tiers WHERE route_id = r.id) INTO v_has_tiers;
    IF v_has_tiers THEN
      v_hours_before := extract(epoch FROM (v_departure - now())) / 3600;
      v_refund_pct_if_cancelled_now := COALESCE(
        (SELECT refund_pct FROM route_refund_tiers WHERE route_id = r.id AND min_hours_before_departure <= v_hours_before ORDER BY min_hours_before_departure DESC LIMIT 1),
        0
      );
    ELSE
      v_refund_pct_if_cancelled_now := CASE WHEN r.departure_time IS NOT NULL AND v_departure - now() < interval '2 hours' THEN 0 ELSE 100 END;
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'booking_id', b.id, 'ticket_no', b.ticket_no, 'status', b.status, 'direction', b.direction,
    'origin', CASE WHEN b.direction = 'return' THEN r.destination ELSE r.origin END,
    'origin_ur', CASE WHEN b.direction = 'return' THEN r.destination_ur ELSE r.origin_ur END,
    'destination', CASE WHEN b.direction = 'return' THEN r.origin ELSE r.destination END,
    'destination_ur', CASE WHEN b.direction = 'return' THEN r.origin_ur ELSE r.destination_ur END,
    'departure_time', CASE WHEN b.direction = 'return' THEN r.return_departure_time ELSE r.departure_time END,
    'travel_date', b.travel_date, 'seats', b.seats, 'amount_pkr', b.total_amount_pkr,
    'passenger_name', b.passenger_name, 'boarded_at', b.boarded_at, 'dropped_off_at', b.dropped_off_at,
    'can_cancel', b.status NOT IN ('cancelled', 'rejected') AND b.boarded_at IS NULL,
    'refund_pct_if_cancelled_now', CASE WHEN b.status = 'confirmed' THEN v_refund_pct_if_cancelled_now ELSE NULL END,
    'refund_pct', b.refund_pct, 'refund_amount_pkr', b.refund_amount_pkr, 'cancellation_reason', b.cancellation_reason,
    'has_refund_tiers', COALESCE(v_has_tiers, false)
  );
END;
$function$;

-- Mirrors cancel_ride_booking's rider-cancelling-their-own-confirmed-
-- seat path exactly (refund tiers, ghost-departure 100% override,
-- reversal vouchers against the SAME accounts the original payment
-- posted to) -- deliberately a separate function rather than a risky
-- refactor of cancel_ride_booking, which is already live and tested.
-- There is no portal session here by design, so none of the driver/
-- admin/fleet_manager branches that function has apply; the ticket_no
-- + mobile match is the only identity there is, and it only ever acts
-- as "the rider."
CREATE OR REPLACE FUNCTION public.cancel_ride_booking_by_ticket(p_ticket_no text, p_mobile text, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  b ride_bookings%ROWTYPE; r vehicle_routes%ROWTYPE; v vehicles%ROWTYPE;
  v_departure timestamptz; v_within_cutoff boolean; v_late boolean := false; v_is_ghost boolean := false;
  v_escalation_min numeric; v_reversal_id uuid; v_refund_pct numeric := 100; v_hours_before numeric;
  v_has_tiers boolean; v_had_payment boolean;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE ticket_no = trim(p_ticket_no) AND passenger_mobile = trim(p_mobile) FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'No booking found for that ticket number and mobile number.' USING ERRCODE = 'P0001'; END IF;
  IF b.status = 'cancelled' THEN RAISE EXCEPTION 'This booking is already cancelled.' USING ERRCODE = 'P0001'; END IF;
  IF b.status = 'rejected' THEN RAISE EXCEPTION 'This booking was already declined.' USING ERRCODE = 'P0001'; END IF;
  IF b.boarded_at IS NOT NULL THEN RAISE EXCEPTION 'This booking has already boarded and can''t be cancelled.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM vehicle_routes WHERE id = b.route_id;
  SELECT * INTO v FROM vehicles WHERE id = r.vehicle_id;

  v_had_payment := NOT (b.announced_method = 'pay_at_boarding' AND b.fare_collected_at IS NULL);

  IF b.route_id IS NOT NULL AND b.direction = 'outbound' THEN
    SELECT COALESCE(value::numeric, 45) INTO v_escalation_min FROM site_settings WHERE key = 'ghost_departure_escalation_minutes' LIMIT 1;
    SELECT true INTO v_is_ghost FROM route_day_delays
      WHERE route_id = b.route_id AND travel_date = b.travel_date AND direction = 'outbound'
        AND auto_detected AND pre_departure AND delay_minutes >= v_escalation_min
      LIMIT 1;
  END IF;

  IF b.status = 'confirmed' AND NOT COALESCE(v_is_ghost, false) THEN
    v_departure := (b.travel_date + COALESCE(CASE WHEN b.direction = 'return' THEN r.return_departure_time ELSE r.departure_time END, '00:00'::time)) AT TIME ZONE 'Asia/Karachi';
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
        (CASE WHEN v_refund_pct < 100 THEN round(v_refund_pct) || '% reversal of ' ELSE 'Reversal of ' END) || voucher_no || ' — ride booking cancelled (ticket lookup): ' || COALESCE(trim(p_reason), 'no reason given'),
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
        (CASE WHEN v_refund_pct < 100 THEN round(v_refund_pct) || '% reversal of ' ELSE 'Reversal of ' END) || voucher_no || ' — ride booking cancelled (ticket lookup): ' || COALESCE(trim(p_reason), 'no reason given'),
        round(amount_pkr * v_refund_pct / 100, 2), to_account_id, from_account_id, party_name, id,
        COALESCE(trim(p_reason), 'Ride booking cancelled') || CASE WHEN v_refund_pct < 100 THEN ' (' || round(v_refund_pct) || '% refund)' ELSE '' END
      FROM vouchers WHERE id = b.gross_voucher_id
      RETURNING id INTO v_reversal_id;
      IF v_refund_pct = 100 THEN
        UPDATE vouchers SET reversed_by_voucher_id = v_reversal_id WHERE id = b.gross_voucher_id;
      END IF;
    END IF;
  END IF;

  UPDATE ride_bookings SET status = 'cancelled', cancelled_at = now(), cancelled_by_portal_user_id = NULL,
    cancellation_reason = COALESCE(trim(p_reason), CASE WHEN v_is_ghost THEN 'Bus never departed' ELSE NULL END), is_late_cancellation = v_had_payment AND v_late,
    refund_pct = CASE WHEN b.status = 'confirmed' AND v_had_payment THEN v_refund_pct ELSE NULL END,
    refund_amount_pkr = CASE WHEN b.status = 'confirmed' AND v_had_payment THEN round(b.total_amount_pkr * v_refund_pct / 100, 2) ELSE NULL END
  WHERE id = b.id;
  DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = b.id;
  DELETE FROM ride_booking_catch_locations WHERE ride_booking_id = b.id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
  SELECT rec.portal_user_id, 'ride_booking_cancelled', 'A rider cancelled', 'ایک مسافر نے بکنگ منسوخ کر دی',
    'A seat booking for ' || r.origin || ' → ' || r.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' was cancelled (via ticket lookup)'
      || (CASE WHEN NOT v_had_payment THEN ' (nothing had been paid — no refund).' WHEN v_is_ghost THEN ' (the route never departed).' WHEN v_late AND v_refund_pct = 0 THEN ' (late — no refund).' WHEN v_late THEN ' (late — ' || round(v_refund_pct) || '% refund).' ELSE '.' END),
    to_char(b.travel_date, 'DD Mon YYYY') || ' کو ' || COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کی ایک نشست کی بکنگ منسوخ کر دی گئی (ٹکٹ تلاش کے ذریعے)'
      || (CASE WHEN NOT v_had_payment THEN ' (کچھ ادا نہیں کیا گیا تھا — کوئی واپسی نہیں)۔' WHEN v_is_ghost THEN ' (سفر کبھی روانہ نہیں ہوا)۔' WHEN v_late AND v_refund_pct = 0 THEN ' (تاخیر سے — کوئی واپسی نہیں)۔' WHEN v_late THEN ' (تاخیر سے — ' || round(v_refund_pct) || '% واپسی)۔' ELSE '۔' END),
    '/portal/fleet/bookings?route=' || r.id, v.tenant_id
  FROM fleet_ops_recipients(r.id) rec;

  RETURN jsonb_build_object('status', 'cancelled', 'was_late', v_had_payment AND v_late, 'refund_pct', CASE WHEN v_had_payment THEN v_refund_pct ELSE NULL END, 'reversed', b.status = 'confirmed' AND v_refund_pct > 0 AND v_had_payment);
END;
$function$;

GRANT EXECUTE ON FUNCTION public.lookup_ride_booking_by_ticket(text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_ride_booking_by_ticket(text, text, text) TO anon, authenticated;
