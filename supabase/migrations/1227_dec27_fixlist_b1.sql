-- Dec 27 fix order, B1 (broken flow): a rider who submitted bank/
-- Easypaisa transfer proof got auto-cancelled by the 20-minute "driver
-- didn't respond" sweep anyway, because submit_booking_payment_proof
-- never set payment_hold_expires_at (the column exists and
-- run_payment_hold_expiry_sweep already handles it correctly -- this
-- is the one path that places proof on a booking without going
-- through place_ride_booking's own proof-at-booking-time branch, which
-- already sets the hold using this same formula, migration 1172).
create or replace function public.submit_booking_payment_proof(p_booking_id uuid, p_method character varying, p_proof_url text)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE b ride_bookings%ROWTYPE; r vehicle_routes%ROWTYPE; v vehicles%ROWTYPE; v_hold_expires_at timestamptz; v_departure timestamptz;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id AND portal_user_id = current_portal_user_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That is not your booking.' USING ERRCODE = 'P0001'; END IF;
  IF b.status != 'announced' THEN RAISE EXCEPTION 'This booking is no longer waiting for payment.' USING ERRCODE = 'P0001'; END IF;
  IF trim(coalesce(p_proof_url, '')) = '' THEN RAISE EXCEPTION 'Upload your payment screenshot.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO r FROM vehicle_routes WHERE id = b.route_id;
  v_departure := (b.travel_date + COALESCE(CASE WHEN b.direction = 'return' THEN r.return_departure_time ELSE r.departure_time END, '00:00'::time)) AT TIME ZONE 'Asia/Karachi';
  v_hold_expires_at := GREATEST(now() + interval '10 minutes', LEAST(now() + interval '2 hours', COALESCE(v_departure - interval '3 hours', now() + interval '2 hours')));

  UPDATE ride_bookings SET announced_method = p_method, announced_proof_url = p_proof_url, payment_hold_expires_at = v_hold_expires_at WHERE id = p_booking_id;

  SELECT * INTO v FROM vehicles WHERE id = r.vehicle_id;
  IF v.portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (v.portal_user_id, 'route_seat_booked', 'Payment proof received',
      'A rider sent payment proof for their seat on ' || r.origin || ' → ' || r.destination || ' — review and confirm once paid.', '/portal/my-vehicle/routes');
  END IF;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
  SELECT rec.portal_user_id, 'route_payment_proof_waiting', 'Transfer claim waiting for review', 'ٹرانسفر کی تصدیق کا انتظار',
    'A bank/Easypaisa transfer claim for ' || r.origin || ' → ' || r.destination || ' is waiting for review before the hold expires.',
    COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کے لیے بینک/ایزی پیسہ ٹرانسفر کی تصدیق جائزے کا انتظار کر رہی ہے — مہلت ختم ہونے سے پہلے دیکھیں۔',
    '/portal/fleet/payment-approvals', v.tenant_id
  FROM fleet_payment_recipients(r.vehicle_id) rec
  WHERE rec.portal_user_id IS DISTINCT FROM v.portal_user_id;
END;
$function$;

-- A row with proof (and therefore now always a hold, per the fix
-- above) is run_payment_hold_expiry_sweep's job, not this 20-minute
-- "driver never responded" one -- without this exclusion the shorter
-- sweep raced the hold and cancelled a booking someone had already
-- paid into, before the driver/owner even got a chance to review it.
create or replace function public.run_ride_booking_response_sweep()
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_minutes int; r record;
BEGIN
  SELECT COALESCE(value::int, 20) INTO v_minutes FROM site_settings WHERE key = 'ride_booking_response_minutes' LIMIT 1;

  FOR r IN SELECT id, portal_user_id, route_id FROM ride_bookings
    WHERE status = 'announced' AND seat_accepted_at IS NULL AND NOT is_mid_route_catch
      AND announced_proof_url IS NULL AND payment_hold_expires_at IS NULL
      AND created_at < now() - (v_minutes || ' minutes')::interval
  LOOP
    UPDATE ride_bookings SET status = 'cancelled', rejected_reason = 'Expired — the driver did not respond in time.' WHERE id = r.id;
    DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = r.id;
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (r.portal_user_id, 'ride_booking_expired', 'No response — booking cancelled',
      'The driver didn''t confirm your seat within ' || v_minutes || ' minutes, so it was automatically cancelled. You weren''t charged through the app — search again to find another ride.',
      CASE WHEN r.route_id IS NOT NULL THEN '/portal/marketplace/travel' ELSE '/portal/marketplace' END);
  END LOOP;
END;
$function$;
