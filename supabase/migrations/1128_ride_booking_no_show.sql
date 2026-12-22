-- Real gap found live, 2026-12-22: the driver's own Terminal Stop Desk
-- could mark a walk-up (manual) passenger as a no-show, but had no way
-- at all to do the same for an online ('app'-source) seat booking --
-- mark_manual_ticket_no_show only ever touched manual_ride_bookings.
-- Mirrors that function's shape for ride_bookings instead: same
-- is_route_operator check board_ride_bookings already uses for this
-- same desk, no voucher reversal (a no-show keeps the fare/commission
-- already posted, exactly like a late cancellation inside the 2-hour
-- cutoff already does in cancel_ride_booking -- the seat was held, the
-- rider just didn't show).
CREATE OR REPLACE FUNCTION public.mark_ride_booking_no_show(p_booking_id uuid, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE b ride_bookings%ROWTYPE;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id AND status IN ('announced', 'confirmed') AND boarded_at IS NULL FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found or not eligible for no-show.' USING ERRCODE = 'P0001'; END IF;
  IF b.route_id IS NULL OR NOT is_route_operator(b.route_id) THEN
    RAISE EXCEPTION 'You do not manage this booking''s vehicle.' USING ERRCODE = 'P0001';
  END IF;

  UPDATE ride_bookings SET status = 'no_show' WHERE id = p_booking_id;
  DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = p_booking_id;
  DELETE FROM ride_booking_catch_locations WHERE ride_booking_id = p_booking_id;

  IF b.portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
    VALUES (b.portal_user_id, 'ride_booking_no_show', 'Marked as a no-show',
      'The driver marked your seat booking for ' || to_char(b.travel_date, 'DD Mon YYYY') || ' as a no-show.' || COALESCE(' ' || nullif(trim(p_reason), ''), ''),
      '/accounts', b.tenant_id);
  END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.mark_ride_booking_no_show(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mark_ride_booking_no_show(uuid, text) TO authenticated;
