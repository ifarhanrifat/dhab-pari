-- Real ask, 2026-12-05: the driver's "Ride Now" mid-route catch-request
-- card (restyled to match a reference driver-app mockup) shows a Phone
-- Number field so a driver can call ahead before accepting -- real gap
-- found doing that restyle: route_today_ad_hoc_bookings (final body
-- 935) never selected the rider's own mobile number at all, only
-- full_name. Simple true-replace, same signature, one more field off
-- the same portal_users join it already has.
CREATE OR REPLACE FUNCTION route_today_ad_hoc_bookings(p_route_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT (is_route_owner(p_route_id) OR is_route_operator(p_route_id)) THEN RETURN '[]'::jsonb; END IF;
  RETURN (
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'id', rb.id, 'name', pu.full_name, 'mobile', pu.mobile, 'seats', rb.seats, 'boarded_at', rb.boarded_at, 'dropped_off_at', rb.dropped_off_at,
      'board_stop_id', rb.board_stop_id, 'seat_accepted_at', rb.seat_accepted_at,
      'is_mid_route_catch', rb.is_mid_route_catch,
      'catch_lat', cl.lat, 'catch_lng', cl.lng, 'catch_updated_at', cl.updated_at,
      'alight_stop_id', rb.alight_stop_id, 'total_amount_pkr', rb.total_amount_pkr,
      'announced_method', rb.announced_method, 'catch_request_expires_at', rb.catch_request_expires_at
    ) ORDER BY rb.created_at), '[]'::jsonb)
    FROM ride_bookings rb JOIN portal_users pu ON pu.id = rb.portal_user_id
    LEFT JOIN ride_booking_catch_locations cl ON cl.ride_booking_id = rb.id
    WHERE rb.route_id = p_route_id AND rb.travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date
      AND rb.status IN ('announced', 'confirmed') AND rb.direction = 'outbound'
  );
END;
$$;
GRANT EXECUTE ON FUNCTION route_today_ad_hoc_bookings(uuid) TO authenticated;
