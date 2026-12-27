-- Dec 27 fix order, B2 (broken flow): route_seats_available and
-- return_seats_available summed ride_bookings/manual_ride_bookings
-- with no direction filter at all, so a return-leg sale ate into
-- outbound capacity and vice versa on any two-way route.
create or replace function public.route_seats_available(p_route_id uuid, p_travel_date date)
 returns integer language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE v_seats int; v_booked int; v_manual int; v_monthly_riding int; v_is_monthly boolean;
BEGIN
  SELECT is_monthly_fixed INTO v_is_monthly FROM vehicle_routes WHERE id = p_route_id;
  v_seats := route_effective_seats_for_date(p_route_id, p_travel_date);

  SELECT COALESCE(SUM(rb.seats)::int, 0) INTO v_booked FROM ride_bookings rb
    WHERE rb.route_id = p_route_id AND rb.travel_date = p_travel_date AND rb.status IN ('announced', 'confirmed') AND rb.direction = 'outbound';

  SELECT COALESCE(SUM(mb.seats)::int, 0) INTO v_manual FROM manual_ride_bookings mb
    WHERE mb.route_id = p_route_id AND mb.travel_date = p_travel_date AND mb.status = 'confirmed' AND mb.direction = 'outbound';

  IF v_is_monthly THEN
    SELECT count(*) INTO v_monthly_riding FROM route_subscriptions rs
      WHERE rs.route_id = p_route_id AND rs.status IN ('active', 'pending')
        AND NOT EXISTS (SELECT 1 FROM route_subscription_leave_days ld WHERE ld.subscription_id = rs.id AND ld.leave_date = p_travel_date);
  ELSE
    v_monthly_riding := 0;
  END IF;

  RETURN v_seats - v_booked - v_manual - v_monthly_riding;
END;
$function$;

create or replace function public.return_seats_available(p_route_id uuid, p_travel_date date)
 returns integer language sql stable security definer set search_path to 'public'
as $function$
  SELECT route_effective_seats_for_date(p_route_id, p_travel_date)
    - COALESCE((
        SELECT SUM(rb.seats)::int FROM ride_bookings rb
        WHERE rb.route_id = p_route_id AND rb.travel_date = p_travel_date AND rb.status IN ('announced', 'confirmed') AND rb.direction = 'return'
          AND NOT EXISTS (SELECT 1 FROM route_run_offboards o WHERE o.ride_booking_id = rb.id)
      ), 0)
    - COALESCE((
        SELECT SUM(mb.seats)::int FROM manual_ride_bookings mb
        WHERE mb.route_id = p_route_id AND mb.travel_date = p_travel_date AND mb.status = 'confirmed' AND mb.direction = 'return'
      ), 0);
$function$;
