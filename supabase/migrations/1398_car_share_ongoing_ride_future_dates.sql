-- Part A, item 1 (car route-sharing fixes, Dec 30 order): "show a
-- rider's car booking in the floating button from the moment it's
-- booked (not only on the travel date)."
--
-- my_ongoing_ride() (true-latest: 764) already does the right thing
-- for the DRIVER side (a separate, broader query in FloatingBookingsHub
-- itself covers every other in_progress trip-share booking regardless
-- of date -- see that file's own "Dedupe against my_ongoing_ride()'s
-- own single driver-side trip-share item (today only)" comment) and
-- the FRONTEND already opens RideLifecycleSheet directly via
-- rideSheetBookingId whenever booking_id is present (fixed 2026-11-08,
-- "a rider's own pending trip booking no longer has to fall back to a
-- plain page link") -- so the dead /portal/marketplace/trip/<id> link
-- this order also names is already unreachable in current code; it
-- only showed when booking_id was NULL, which the rider branch below
-- never returns.
--
-- The one real remaining gap: the RIDER branch's own query required
-- o.travel_date = v_today, so a rider who'd just booked a seat for
-- tomorrow (or any future date) saw nothing in the floating button
-- at all until the day of travel actually arrived. Widened to
-- o.travel_date >= v_today, ordered by the soonest upcoming trip
-- first (a rider only ever has one open car-share booking at a time
-- in practice, but this keeps the nearest one on top if that ever
-- changes). Driver branch intentionally left at travel_date = v_today
-- -- its own comment above already explains broader coverage lives
-- in a separate query.
CREATE OR REPLACE FUNCTION my_ongoing_ride() RETURNS jsonb AS $$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_driver_trip record; v_rider_booking record; v_sole_booking_id uuid; v_is_dispatch boolean;
BEGIN
  IF v_portal_user_id IS NULL THEN RETURN NULL; END IF;

  SELECT o.id AS trip_offer_id, o.origin, o.destination INTO v_driver_trip
  FROM vehicle_trip_offers o JOIN vehicles v ON v.id = o.vehicle_id
  WHERE v.portal_user_id = v_portal_user_id AND o.travel_date = v_today
    AND (
      o.status = 'open'
      OR (o.status = 'closed' AND EXISTS (
        SELECT 1 FROM vehicle_trip_bookings bk WHERE bk.trip_offer_id = o.id AND bk.status IN ('confirmed', 'in_progress')
      ))
    )
  ORDER BY o.created_at DESC LIMIT 1;

  IF FOUND THEN
    v_is_dispatch := EXISTS (SELECT 1 FROM ride_dispatch_requests WHERE trip_offer_id = v_driver_trip.trip_offer_id);
    IF v_is_dispatch THEN
      SELECT id INTO v_sole_booking_id FROM vehicle_trip_bookings WHERE trip_offer_id = v_driver_trip.trip_offer_id AND status IN ('confirmed', 'in_progress') LIMIT 1;
    END IF;
    RETURN jsonb_build_object('role', 'driver', 'trip_offer_id', v_driver_trip.trip_offer_id, 'booking_id', v_sole_booking_id, 'is_ride_dispatch', v_is_dispatch,
      'label', v_driver_trip.origin || ' → ' || v_driver_trip.destination,
      'link', '/portal/my-vehicle/trips');
  END IF;

  SELECT b.id AS booking_id, o.origin, o.destination INTO v_rider_booking
  FROM vehicle_trip_bookings b JOIN vehicle_trip_offers o ON o.id = b.trip_offer_id
  WHERE b.portal_user_id = v_portal_user_id AND b.status IN ('confirmed', 'in_progress') AND o.travel_date >= v_today
  ORDER BY o.travel_date ASC, b.created_at DESC LIMIT 1;

  IF FOUND THEN
    v_is_dispatch := EXISTS (SELECT 1 FROM ride_dispatch_requests WHERE trip_offer_id = (SELECT trip_offer_id FROM vehicle_trip_bookings WHERE id = v_rider_booking.booking_id));
    RETURN jsonb_build_object('role', 'rider', 'booking_id', v_rider_booking.booking_id, 'is_ride_dispatch', v_is_dispatch,
      'label', v_rider_booking.origin || ' → ' || v_rider_booking.destination,
      'link', '/portal/marketplace/trip/' || v_rider_booking.booking_id);
  END IF;

  RETURN NULL;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;
