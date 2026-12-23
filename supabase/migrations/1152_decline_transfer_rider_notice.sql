-- Applied live and verified 2026-12-23.
-- decline_ride_booking_seat's rider notice always said "The driver
-- could not confirm your seat... settle directly with the driver",
-- even for a bank/easypaisa/jazzcash transfer the owner or accountant
-- rejected — wrong actor (a driver never touches a transfer decision,
-- see 1151) and wrong next step (nothing was "settled with the
-- driver" for a transfer; the rider should chase the owner about the
-- money they already sent). Branches the notice on announced_method
-- now; non-transfer methods keep today's exact wording. Also adds
-- title_ur/body_ur, which this notification never had before.
--
-- Only the final INSERT ... portal_notifications changed; everything
-- above it is untouched from the live 1151 version.

CREATE OR REPLACE FUNCTION public.decline_ride_booking_seat(p_booking_id uuid, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE b ride_bookings%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND OR b.route_id IS NULL THEN RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = b.route_id;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  IF b.announced_method IN ('bank', 'easypaisa', 'jazzcash') THEN
    IF NOT fleet_viewer_is_owner_or_accountant(v_vehicle.fleet_id) THEN
      RAISE EXCEPTION 'Only the fleet owner or accountant can reject a payment transfer.' USING ERRCODE = 'P0001';
    END IF;
  ELSIF NOT (is_route_owner(b.route_id) OR is_route_operator(b.route_id) OR can_manage_vehicle(v_route.vehicle_id)) THEN
    RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001';
  END IF;
  IF b.status != 'announced' THEN RAISE EXCEPTION 'This booking is not awaiting confirmation.' USING ERRCODE = 'P0001'; END IF;

  UPDATE ride_bookings SET status = 'rejected', rejected_reason = p_reason, payment_hold_expires_at = NULL WHERE id = p_booking_id;
  DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = p_booking_id;
  DELETE FROM ride_booking_catch_locations WHERE ride_booking_id = p_booking_id;

  IF b.announced_method IN ('bank', 'easypaisa', 'jazzcash') THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (b.portal_user_id, 'ride_booking_rejected', 'Your seat request could not be confirmed', 'آپ کی سیٹ کی درخواست کی تصدیق نہیں ہو سکی',
      'The owner or accountant could not confirm your transfer for ' || v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || '.' || COALESCE(' ' || p_reason, '') || ' If you already sent the money, contact the owner.',
      'مالک یا اکاؤنٹنٹ آپ کی رقم کی منتقلی ' || v_route.origin || ' → ' || v_route.destination || ' بتاریخ ' || to_char(b.travel_date, 'DD Mon YYYY') || ' کی تصدیق نہ کر سکے۔' || COALESCE(' ' || p_reason, '') || ' اگر رقم پہلے ہی بھیجی جا چکی ہے تو مالک سے رابطہ کریں۔',
      '/portal/marketplace/trips');
  ELSE
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (b.portal_user_id, 'ride_booking_rejected', 'Your seat request could not be confirmed', 'آپ کی سیٹ کی درخواست کی تصدیق نہیں ہو سکی',
      'The driver could not confirm your seat for ' || v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || '.' || COALESCE(' ' || p_reason, '') || ' Your payment was not taken through the app — settle directly with the driver if anything was already paid.',
      'ڈرائیور آپ کی سیٹ ' || v_route.origin || ' → ' || v_route.destination || ' بتاریخ ' || to_char(b.travel_date, 'DD Mon YYYY') || ' کی تصدیق نہ کر سکا۔' || COALESCE(' ' || p_reason, '') || ' آپ کی ادائیگی ایپ کے ذریعے نہیں لی گئی — اگر کچھ ادا کیا جا چکا ہے تو براہ راست ڈرائیور سے رابطہ کریں۔',
      '/portal/marketplace/trips');
  END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.decline_ride_booking_seat(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.decline_ride_booking_seat(uuid, text) TO authenticated;
