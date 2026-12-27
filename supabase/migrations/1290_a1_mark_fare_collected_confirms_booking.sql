-- A1 fix, Dec 27 retest, continued: pay_at_boarding bookings now start
-- as reserved_unpaid (1288/1289), not confirmed. This function is the
-- other half -- it's what staff/driver call once cash is actually in
-- hand, and it used to only stamp fare_collected_at without touching
-- status at all (because status was already 'confirmed' from the
-- moment of booking under the old, buggy flow). Now it does the real
-- confirm: flips status, stamps confirmed_at, joins the ride group via
-- route_participants, and posts the per-order commission voucher --
-- all of which place_ride_booking used to do immediately and now
-- defers to this point, so money only posts once cash is actually
-- collected.
CREATE OR REPLACE FUNCTION public.mark_fare_collected_at_boarding(p_booking_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  b ride_bookings%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
  v_commission_pct numeric; v_expected_commission numeric; v_commission_account uuid; v_commission_voucher_id uuid;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = b.route_id;
  IF NOT (is_route_administrator(b.route_id) OR is_route_operator(b.route_id)) THEN
    RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001';
  END IF;
  IF b.announced_method != 'pay_at_boarding' THEN RAISE EXCEPTION 'This booking is not a pay-at-boarding fare.' USING ERRCODE = 'P0001'; END IF;
  IF b.fare_collected_at IS NOT NULL THEN RETURN; END IF;

  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  UPDATE ride_bookings
  SET fare_collected_at = now(), fare_collected_by = current_portal_user_id(),
      status = CASE WHEN status = 'reserved_unpaid' THEN 'confirmed' ELSE status END,
      confirmed_at = CASE WHEN status = 'reserved_unpaid' THEN now() ELSE confirmed_at END,
      seat_accepted_at = CASE WHEN status = 'reserved_unpaid' THEN now() ELSE seat_accepted_at END
  WHERE id = p_booking_id;

  IF b.status = 'reserved_unpaid' THEN
    INSERT INTO route_participants (route_id, portal_user_id, is_active)
    VALUES (b.route_id, b.portal_user_id, true)
    ON CONFLICT (route_id, portal_user_id) DO UPDATE SET is_active = true;

    IF v_vehicle.commission_mode = 'per_order' THEN
      v_commission_pct := vehicle_commission_pct(v_vehicle.vehicle_type, v_route.classification);
      v_expected_commission := round(b.total_amount_pkr * v_commission_pct / 100, 2);
      IF v_expected_commission > 0 THEN
        SELECT id INTO v_commission_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-4050' AND tenant_id = v_vehicle.tenant_id;
        INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
        VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
          'Marketplace commission — ' || v_route.origin || ' → ' || v_route.destination || ' ride (pay at boarding, collected)', v_expected_commission, v_commission_account, ensure_vehicle_account(v_vehicle.id), v_vehicle.owner_name)
        RETURNING id INTO v_commission_voucher_id;
        UPDATE ride_bookings SET commission_voucher_id = v_commission_voucher_id WHERE id = p_booking_id;
      END IF;
    END IF;
  END IF;
END;
$function$;
