-- 1. accept_ride_booking_seat / decline_ride_booking_seat gated the
--    owner-or-accountant check on announced_proof_url IS NOT NULL, so
--    a bank/easypaisa/jazzcash booking with no screenshot yet could
--    still be approved or rejected by a driver/operator. Gate by
--    announced_method instead: 'bank', 'easypaisa', 'jazzcash' are the
--    three transfer values the booking screens and submit_booking_
--    payment_proof() write (confirmed against live ride_bookings data
--    and RouteDetailPanel/RideTicketSheet/RequestWaitingSheet's method
--    dropdowns) — any of those always needs fleet_viewer_is_owner_or_
--    accountant, with or without proof yet. pay_at_boarding/cash/
--    direct/null keep the existing driver-or-operator path.
-- 2. fleet_pending_payment_claims only listed transfer bookings that
--    already had a screenshot — now also lists transfer bookings with
--    no screenshot yet, so the owner/accountant can see and act on them.
-- 3. run_payment_hold_expiry_sweep's monthly-seat released notice used
--    the subscription id as the route id in its link. Selects
--    s.route_id and uses that instead.
--
-- Applied live and verified 2026-12-23.

CREATE OR REPLACE FUNCTION public.accept_ride_booking_seat(p_booking_id uuid)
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
      RAISE EXCEPTION 'Only the fleet owner or accountant can approve a payment transfer.' USING ERRCODE = 'P0001';
    END IF;
  ELSIF NOT (is_route_owner(b.route_id) OR is_route_operator(b.route_id) OR can_manage_vehicle(v_route.vehicle_id)) THEN
    RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001';
  END IF;

  IF b.status != 'announced' THEN RAISE EXCEPTION 'This booking is not awaiting confirmation.' USING ERRCODE = 'P0001'; END IF;
  IF b.is_mid_route_catch AND b.catch_request_expires_at IS NOT NULL AND now() > b.catch_request_expires_at THEN
    RAISE EXCEPTION 'This catch request has expired.' USING ERRCODE = 'P0001';
  END IF;
  IF b.seat_accepted_at IS NOT NULL THEN RETURN; END IF;

  UPDATE ride_bookings SET seat_accepted_at = now(), payment_hold_expires_at = NULL WHERE id = p_booking_id;

  INSERT INTO route_participants (route_id, portal_user_id, is_active)
  VALUES (b.route_id, b.portal_user_id, true)
  ON CONFLICT (route_id, portal_user_id) DO UPDATE SET is_active = true;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (b.portal_user_id, 'ride_booking_seat_accepted',
    CASE WHEN b.announced_proof_url IS NOT NULL THEN 'Your payment was approved — seat confirmed' ELSE 'Your seat is confirmed' END,
    (CASE WHEN b.announced_proof_url IS NOT NULL THEN 'Your transfer was approved and y' ELSE 'Y' END) || 'our seat for ' || v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' is confirmed. You''re now in the ride group — live map, chat and boarding are open.',
    '/portal/marketplace/trips');
END;
$function$;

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

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (b.portal_user_id, 'ride_booking_rejected', 'Your seat request could not be confirmed',
    'The driver could not confirm your seat for ' || v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || '.' || COALESCE(' ' || p_reason, '') || ' Your payment was not taken through the app — settle directly with the driver if anything was already paid.',
    '/portal/marketplace/trips');
END;
$function$;

CREATE OR REPLACE FUNCTION public.fleet_pending_payment_claims(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT fleet_viewer_is_owner_or_accountant(p_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can view this.' USING ERRCODE = 'P0001';
  END IF;
  RETURN COALESCE((
    SELECT jsonb_agg(row_to_json(x) ORDER BY x.payment_hold_expires_at ASC NULLS LAST)
    FROM (
      SELECT 'ride_booking'::text AS kind, rb.id, pu.full_name AS passenger_name, pu.mobile AS passenger_mobile,
        rb.announced_method AS payment_method, rb.announced_amount_pkr AS amount_pkr, rb.announced_proof_url AS proof_url,
        rb.payment_hold_expires_at, vr.origin, vr.destination, rb.travel_date, rb.seats
      FROM ride_bookings rb
      JOIN vehicle_routes vr ON vr.id = rb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
      JOIN portal_users pu ON pu.id = rb.portal_user_id
      WHERE v.fleet_id = p_fleet_id AND rb.status = 'announced'
        AND (rb.announced_proof_url IS NOT NULL OR rb.announced_method IN ('bank', 'easypaisa', 'jazzcash'))
      UNION ALL
      SELECT 'monthly_subscription'::text AS kind, s.id, pu.full_name AS passenger_name, pu.mobile AS passenger_mobile,
        c.payment_method, c.amount_pkr, c.proof_url,
        s.payment_hold_expires_at, vr.origin, vr.destination, NULL::date AS travel_date, 1 AS seats
      FROM route_subscriptions s
      JOIN vehicle_routes vr ON vr.id = s.route_id JOIN vehicles v ON v.id = vr.vehicle_id
      JOIN portal_users pu ON pu.id = s.portal_user_id
      LEFT JOIN route_subscription_charges c ON c.subscription_id = s.id AND c.status = 'due'
      WHERE v.fleet_id = p_fleet_id AND s.status = 'pending' AND c.proof_url IS NOT NULL
    ) x
  ), '[]'::jsonb);
END;
$function$;

CREATE OR REPLACE FUNCTION public.run_payment_hold_expiry_sweep()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT b.id, b.portal_user_id, b.rejected_reason, vr.origin, vr.destination, b.travel_date
    FROM ride_bookings b JOIN vehicle_routes vr ON vr.id = b.route_id
    WHERE b.status = 'announced' AND b.payment_hold_expires_at IS NOT NULL AND now() > b.payment_hold_expires_at
  LOOP
    UPDATE ride_bookings SET status = 'rejected', rejected_reason = 'Payment hold expired — transfer not approved in time.', payment_hold_expires_at = NULL WHERE id = r.id;
    DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = r.id;
    DELETE FROM ride_booking_catch_locations WHERE ride_booking_id = r.id;
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (r.portal_user_id, 'ride_booking_hold_expired', 'Your seat was released',
      'Your transfer for ' || r.origin || ' → ' || r.destination || ' on ' || to_char(r.travel_date, 'DD Mon YYYY') || ' wasn''t approved in time, so the seat was released. You can book again, or contact the owner if you already paid.',
      '/portal/marketplace/trips');
  END LOOP;

  FOR r IN
    SELECT s.id, s.portal_user_id, s.route_id, vr.origin, vr.destination
    FROM route_subscriptions s JOIN vehicle_routes vr ON vr.id = s.route_id
    WHERE s.status = 'pending' AND s.payment_hold_expires_at IS NOT NULL AND now() > s.payment_hold_expires_at
  LOOP
    UPDATE route_subscriptions SET status = 'cancelled', cancellation_reason = 'Payment hold expired — transfer not approved in time.', payment_hold_expires_at = NULL WHERE id = r.id;
    DELETE FROM route_subscription_charges WHERE subscription_id = r.id AND status = 'due';
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (r.portal_user_id, 'route_monthly_hold_expired', 'Your monthly seat application was released',
      'Your transfer for the monthly seat on ' || r.origin || ' → ' || r.destination || ' wasn''t approved in time, so the application was released. You can apply again, or contact the owner if you already paid.',
      '/portal/marketplace/route/' || r.route_id);
  END LOOP;
END;
$function$;

REVOKE ALL ON FUNCTION public.accept_ride_booking_seat(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_ride_booking_seat(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.decline_ride_booking_seat(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.decline_ride_booking_seat(uuid, text) TO authenticated;

REVOKE ALL ON FUNCTION public.fleet_pending_payment_claims(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fleet_pending_payment_claims(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.run_payment_hold_expiry_sweep() FROM PUBLIC, anon, authenticated;
