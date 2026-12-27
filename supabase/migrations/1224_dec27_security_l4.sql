-- Dec 27 signed-in test run, L4 (MEDIUM): cancelling an unpaid
-- pay-at-boarding booking recorded and showed "full refund Rs 3,500"
-- even though nothing was ever collected (place_ride_booking creates a
-- pay-at-boarding booking already status='confirmed' with no voucher
-- at all -- payment only actually happens later, via
-- mark_fare_collected_at_boarding setting fare_collected_at).
-- cancel_ride_booking already correctly skips reversing a voucher that
-- was never created, but it set refund_pct/refund_amount_pkr --
-- and worded the fleet-side notification -- off b.status='confirmed'
-- alone, with no check for whether anything had actually been paid.
create or replace function public.cancel_ride_booking(p_booking_id uuid, p_reason text)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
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
  v_had_payment boolean;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found' USING ERRCODE = 'P0001'; END IF;
  IF b.status = 'cancelled' THEN RAISE EXCEPTION 'This booking is already cancelled.' USING ERRCODE = 'P0001'; END IF;
  IF b.status = 'rejected' THEN RAISE EXCEPTION 'This booking was already declined.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM vehicle_routes WHERE id = b.route_id;
  SELECT * INTO v FROM vehicles WHERE id = r.vehicle_id;

  v_had_payment := NOT (b.announced_method = 'pay_at_boarding' AND b.fare_collected_at IS NULL);

  v_is_rider := v_portal_user_id IS NOT NULL AND b.portal_user_id = v_portal_user_id;
  v_is_driver := v.portal_user_id IS NOT NULL AND v.portal_user_id = v_portal_user_id;
  v_is_admin := is_admin_of_vehicle_village(r.vehicle_id, 'post_transactions');
  v_is_fleet_manager := is_route_administrator(b.route_id) OR is_route_operator(b.route_id);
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
    cancellation_reason = COALESCE(trim(p_reason), CASE WHEN v_is_ghost THEN 'Bus never departed' ELSE NULL END), is_late_cancellation = v_had_payment AND v_late,
    refund_pct = CASE WHEN b.status = 'confirmed' AND v_had_payment THEN v_refund_pct ELSE NULL END,
    refund_amount_pkr = CASE WHEN b.status = 'confirmed' AND v_had_payment THEN round(b.total_amount_pkr * v_refund_pct / 100, 2) ELSE NULL END
  WHERE id = p_booking_id;
  DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = p_booking_id;
  DELETE FROM ride_booking_catch_locations WHERE ride_booking_id = p_booking_id;

  IF v_is_rider AND NOT v_is_driver THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
    SELECT rec.portal_user_id, 'ride_booking_cancelled', 'A rider cancelled', 'ایک مسافر نے بکنگ منسوخ کر دی',
      'A seat booking for ' || r.origin || ' → ' || r.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' was cancelled'
        || (CASE WHEN NOT v_had_payment THEN ' (nothing had been paid — no refund).' WHEN v_is_ghost THEN ' (the route never departed).' WHEN v_late AND v_refund_pct = 0 THEN ' (late — no refund).' WHEN v_late THEN ' (late — ' || round(v_refund_pct) || '% refund).' ELSE '.' END),
      to_char(b.travel_date, 'DD Mon YYYY') || ' کو ' || COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کی ایک نشست کی بکنگ منسوخ کر دی گئی'
        || (CASE WHEN NOT v_had_payment THEN ' (کچھ ادا نہیں کیا گیا تھا — کوئی واپسی نہیں)۔' WHEN v_is_ghost THEN ' (سفر کبھی روانہ نہیں ہوا)۔' WHEN v_late AND v_refund_pct = 0 THEN ' (تاخیر سے — کوئی واپسی نہیں)۔' WHEN v_late THEN ' (تاخیر سے — ' || round(v_refund_pct) || '% واپسی)۔' ELSE '۔' END),
      '/portal/fleet/bookings?route=' || r.id, v.tenant_id
    FROM fleet_ops_recipients(r.id) rec;
  ELSE
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (b.portal_user_id, 'ride_booking_cancelled', 'Your booking was cancelled',
      'Your seat booking for ' || r.origin || ' → ' || r.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' was cancelled.'
        || COALESCE(' ' || trim(p_reason), ''), '/accounts');
  END IF;

  RETURN jsonb_build_object('status', 'cancelled', 'was_late', v_had_payment AND v_late, 'refund_pct', CASE WHEN v_had_payment THEN v_refund_pct ELSE NULL END, 'reversed', b.status = 'confirmed' AND v_refund_pct > 0 AND v_had_payment);
END;
$function$;
