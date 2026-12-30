-- Part A item 3 (car route-sharing fixes, Dec 30 order), last clause:
-- "rider gets notified when the owner cancels or closes the trip."
--
-- cancel_trip_booking (true-latest: 830) already does this exactly
-- right for the single-booking case -- when a driver cancels one
-- rider's booking it notifies that rider ("Your booking was cancelled
-- ... by the driver"), fee-free since it's never the rider's fault.
-- close_trip_offer (true-latest: 690), confirmed live, calls close
-- the frontend's own cancelTripOffer() runs when a driver cancels a
-- whole trip -- never touched vehicle_trip_bookings at all. Any rider
-- who'd already booked a seat on that trip got no notification, no
-- cancelled status, nothing -- their booking just silently sat there
-- confirmed on a trip the driver had already walked away from.
--
-- Reuses cancel_trip_booking rather than reimplementing its fee/
-- notification logic -- PERFORM, run BEFORE this function's own
-- status='closed' update. Ordering matters: cancel_trip_booking's own
-- "a cancellation freed a seat on an auto-closed trip, reopen it"
-- logic (its own lines ~180-184) would otherwise fire AFTER this
-- function set status='closed' and flip the trip straight back open
-- the moment the first booking was cancelled -- undoing the very
-- thing the driver asked for. Running the loop first means that
-- reopen logic only ever sees the trip still 'open' (harmless), and
-- this function's real, intentional 'closed' write lands last.
CREATE OR REPLACE FUNCTION public.close_trip_offer(p_trip_offer_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_portal_user_id uuid := current_portal_user_id(); r record;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM vehicle_trip_offers o JOIN vehicles v ON v.id = o.vehicle_id WHERE o.id = p_trip_offer_id AND v.portal_user_id = v_portal_user_id
  ) THEN RAISE EXCEPTION 'You do not manage this trip.' USING ERRCODE = 'P0001'; END IF;

  FOR r IN SELECT id FROM vehicle_trip_bookings WHERE trip_offer_id = p_trip_offer_id AND status IN ('confirmed', 'in_progress')
  LOOP
    PERFORM cancel_trip_booking(r.id, 'Trip was cancelled by the driver.');
  END LOOP;

  UPDATE vehicle_trip_offers SET status = 'closed' WHERE id = p_trip_offer_id;

  UPDATE commercial_ilans SET status = 'rejected', rejection_reason = 'Trip was cancelled by the driver before review.', reviewed_at = now()
    WHERE vehicle_trip_offer_id = p_trip_offer_id AND status = 'pending';

  UPDATE commercial_ilans SET is_paused = true, ends_at = now()
    WHERE vehicle_trip_offer_id = p_trip_offer_id AND status = 'approved' AND (ends_at IS NULL OR ends_at > now());
END;
$function$;
