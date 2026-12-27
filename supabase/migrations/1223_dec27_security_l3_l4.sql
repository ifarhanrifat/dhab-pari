-- Dec 27 signed-in test run, L3/L4 (HIGH/MEDIUM): a pay-at-boarding app
-- booking is created already status='confirmed' (place_ride_booking --
-- by design, so the rider's seat, chat and live map open immediately,
-- since nothing blocks on payment the way a transfer-proof booking
-- does), but nothing has actually been paid until the driver calls
-- mark_fare_collected_at_boarding and sets fare_collected_at.
--
-- L3: fleet_collection_channels summed every ride_bookings row with
-- status IN ('announced', 'confirmed') into "online payments" --
-- 'announced' can mean "awaiting the owner/accountant's review of a
-- transfer screenshot", not money in hand yet either, and 'confirmed'
-- pay-at-boarding rows with fare_collected_at still null are seats the
-- rider has reserved but not yet paid for at all. Only 'confirmed' rows
-- that are either a reviewed/approved transfer or an actually-collected
-- boarding fare represent money received.
create or replace function public.fleet_collection_channels(p_fleet_id uuid, p_date date DEFAULT NULL::date)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE
  v_date date := COALESCE(p_date, (now() AT TIME ZONE 'Asia/Karachi')::date);
  v_online numeric; v_terminal numeric; v_driver numeric;
BEGIN
  IF NOT (EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id())) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT
    COALESCE((SELECT SUM(rb.total_amount_pkr) FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
       WHERE v.fleet_id = p_fleet_id AND rb.travel_date = v_date AND rb.status = 'confirmed'
         AND (rb.announced_method IS DISTINCT FROM 'pay_at_boarding' OR rb.fare_collected_at IS NOT NULL)), 0),
    COALESCE((SELECT SUM(mb.total_amount_pkr) FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
       WHERE v.fleet_id = p_fleet_id AND mb.travel_date = v_date AND mb.status = 'confirmed' AND mb.counter_id IS NOT NULL), 0),
    COALESCE((SELECT SUM(mb.total_amount_pkr) FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
       WHERE v.fleet_id = p_fleet_id AND mb.travel_date = v_date AND mb.status = 'confirmed' AND mb.counter_id IS NULL), 0)
  INTO v_online, v_terminal, v_driver;

  RETURN jsonb_build_object('online_pkr', v_online, 'terminal_pkr', v_terminal, 'driver_pkr', v_driver, 'total_pkr', v_online + v_terminal + v_driver);
END;
$function$;

-- Same "any fleet_staff role" over-broad bug as the rest of this
-- review -- is_route_owner/is_route_operator already cover every
-- legitimate caller (owner, fleet_manager, the route's own driver),
-- so the extra can_manage_vehicle OR let an unrelated accountant or
-- terminal_staff member mark ANY route's boarding fare collected.
create or replace function public.mark_fare_collected_at_boarding(p_booking_id uuid)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE b ride_bookings%ROWTYPE; v_route vehicle_routes%ROWTYPE;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = b.route_id;
  IF NOT (is_route_administrator(b.route_id) OR is_route_operator(b.route_id)) THEN
    RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001';
  END IF;
  IF b.announced_method != 'pay_at_boarding' THEN RAISE EXCEPTION 'This booking is not a pay-at-boarding fare.' USING ERRCODE = 'P0001'; END IF;
  IF b.fare_collected_at IS NOT NULL THEN RETURN; END IF;

  UPDATE ride_bookings SET fare_collected_at = now(), fare_collected_by = current_portal_user_id() WHERE id = p_booking_id;
END;
$function$;
