-- Real ask, 2026-12-05: "why seat confirmation needed the driver
-- confirmation instead of the fleet terminal staff?" — accept_ride_
-- booking_seat/decline_ride_booking_seat (831, widened to is_route_
-- operator by 935) only ever recognized driver-role accounts (the
-- vehicle's own bound driver, a co-driver, an active substitute/shift
-- driver). can_manage_vehicle (844/854) already exists specifically to
-- extend "can act for this vehicle" to the fleet owner and fleet_staff
-- (booking officers, terminal managers, accountants) — 854's own
-- comment claims it was threaded through "every existing fleet-aware
-- RPC (route booking accept/decline/...)" but this pair never actually
-- called it. True-replace, same signatures, same bodies, gate widened
-- by one more OR clause each.
CREATE OR REPLACE FUNCTION accept_ride_booking_seat(p_booking_id uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE b ride_bookings%ROWTYPE; v_route vehicle_routes%ROWTYPE;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND OR b.route_id IS NULL THEN RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = b.route_id;
  IF NOT (is_route_owner(b.route_id) OR is_route_operator(b.route_id) OR can_manage_vehicle(v_route.vehicle_id)) THEN
    RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001';
  END IF;
  IF b.status != 'announced' THEN RAISE EXCEPTION 'This booking is not awaiting confirmation.' USING ERRCODE = 'P0001'; END IF;
  IF b.is_mid_route_catch AND b.catch_request_expires_at IS NOT NULL AND now() > b.catch_request_expires_at THEN
    RAISE EXCEPTION 'This catch request has expired.' USING ERRCODE = 'P0001';
  END IF;
  IF b.seat_accepted_at IS NOT NULL THEN RETURN; END IF;

  UPDATE ride_bookings SET seat_accepted_at = now() WHERE id = p_booking_id;

  INSERT INTO route_participants (route_id, portal_user_id, is_active)
  VALUES (b.route_id, b.portal_user_id, true)
  ON CONFLICT (route_id, portal_user_id) DO UPDATE SET is_active = true;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (b.portal_user_id, 'ride_booking_seat_accepted', 'Your seat is confirmed',
    'The driver confirmed your seat for ' || v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || '. You''re now in the ride group — live map, chat and boarding are open.',
    '/portal/marketplace/trips');
END;
$$;
GRANT EXECUTE ON FUNCTION accept_ride_booking_seat(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION decline_ride_booking_seat(p_booking_id uuid, p_reason text DEFAULT NULL) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE b ride_bookings%ROWTYPE; v_route vehicle_routes%ROWTYPE;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND OR b.route_id IS NULL THEN RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = b.route_id;
  IF NOT (is_route_owner(b.route_id) OR is_route_operator(b.route_id) OR can_manage_vehicle(v_route.vehicle_id)) THEN
    RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001';
  END IF;
  IF b.status != 'announced' THEN RAISE EXCEPTION 'This booking is not awaiting confirmation.' USING ERRCODE = 'P0001'; END IF;

  UPDATE ride_bookings SET status = 'rejected', rejected_reason = p_reason WHERE id = p_booking_id;
  DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = p_booking_id;
  DELETE FROM ride_booking_catch_locations WHERE ride_booking_id = p_booking_id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (b.portal_user_id, 'ride_booking_rejected', 'Your seat request could not be confirmed',
    'The driver could not confirm your seat for ' || v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || '.' || COALESCE(' ' || p_reason, '') || ' Your payment was not taken through the app — settle directly with the driver if anything was already paid.',
    '/portal/marketplace/trips');
END;
$$;
GRANT EXECUTE ON FUNCTION decline_ride_booking_seat(uuid, text) TO authenticated;

-- Real gap found live, 2026-12-05: a rider's own seat, still waiting on
-- driver/fleet confirmation (seat_accepted_at IS NULL, status =
-- 'announced'), had no cancel path anywhere on the lighter RideTicket
-- Sheet (built 2026-11-22) — only RouteDetailPanel's older "My
-- Bookings" card has cancel_ride_booking wired, and that popup is no
-- longer what the floating button / Trips page opens once a ticket_no
-- exists (essentially every current booking). cancel_ride_booking
-- itself (436, untouched here) already allows the rider to cancel their
-- own 'announced' booking with no special gate — this just confirms
-- that's still true and gives the ticket sheet a real RPC to call.
-- (No DB change below this line; this migration also ships the two
-- frontend fixes described in its own commit.)
