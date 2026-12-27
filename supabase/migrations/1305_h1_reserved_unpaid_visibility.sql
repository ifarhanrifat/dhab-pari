-- H1, overnight order Dec 28: reserved_unpaid (pay-at-boarding hold,
-- A1/1287-1291) was wired into booking and cancellation, but never
-- plugged into seat-availability counting or shown consistently across
-- the booking-list/ticket/chalan surfaces that still only recognized
-- ['announced', 'confirmed'].
--
-- Two real backend gaps found while fixing this:
--
-- 1. route_seats_available / return_seats_available (1229) summed only
--    announced/confirmed bookings. A reserved_unpaid hold occupies a
--    real seat (place_ride_booking already blocks a second hold on the
--    same seat via ride_booking_seat_numbers for seat-numbered
--    vehicles) but was invisible to the plain seat-count check used by
--    non-seat-numbered vehicles -- undercounting "seats left" and
--    letting a route oversell past physical capacity while a hold was
--    outstanding.
--
-- 2. run_unpaid_hold_release_sweep (1291) auto-cancels an unpaid hold
--    30 minutes before departure by flipping ride_bookings.status, but
--    never deleted the matching ride_booking_seat_numbers row. Since
--    assert_seat_segment_free checks that table directly with no join
--    back to booking status, a released hold's seat stayed permanently
--    locked out for the rest of that travel date -- the opposite of
--    the sweep's own purpose (freeing the seat for someone who'll
--    actually pay).
--
-- cancel_ride_booking (1247) already handles a rider-initiated cancel
-- of a reserved_unpaid booking correctly: v_had_payment is false for
-- an uncollected pay_at_boarding fare, so refund_pct/refund_amount_pkr
-- come back NULL (never 0) -- the frontend's job is to render that
-- NULL as "nothing was ever paid, nothing to refund," distinct from a
-- 0% refund on a late confirmed cancellation. No backend change needed
-- there.

create or replace function public.route_seats_available(p_route_id uuid, p_travel_date date)
 returns integer language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE v_seats int; v_booked int; v_manual int; v_monthly_riding int; v_is_monthly boolean;
BEGIN
  SELECT is_monthly_fixed INTO v_is_monthly FROM vehicle_routes WHERE id = p_route_id;
  v_seats := route_effective_seats_for_date(p_route_id, p_travel_date);

  SELECT COALESCE(SUM(rb.seats)::int, 0) INTO v_booked FROM ride_bookings rb
    WHERE rb.route_id = p_route_id AND rb.travel_date = p_travel_date AND rb.status IN ('announced', 'confirmed', 'reserved_unpaid') AND rb.direction = 'outbound';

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
        WHERE rb.route_id = p_route_id AND rb.travel_date = p_travel_date AND rb.status IN ('announced', 'confirmed', 'reserved_unpaid') AND rb.direction = 'return'
          AND NOT EXISTS (SELECT 1 FROM route_run_offboards o WHERE o.ride_booking_id = rb.id)
      ), 0)
    - COALESCE((
        SELECT SUM(mb.seats)::int FROM manual_ride_bookings mb
        WHERE mb.route_id = p_route_id AND mb.travel_date = p_travel_date AND mb.status = 'confirmed' AND mb.direction = 'return'
      ), 0);
$function$;

-- route_departure_chalan (latest: 1285) never listed a reserved_unpaid
-- rider on the manifest at all -- they'd be standing at the terminal
-- with a real ticket and staff would have no record of them. Only the
-- app-booking passenger-list arm (rb.status) changes; the cash-
-- collected sum below it is untouched -- it already correctly counts
-- a pay-at-boarding fare only once fare_collected_at is actually set,
-- so an unpaid hold already contributes zero there, as it should.
create or replace function route_departure_chalan(p_route_id uuid, p_travel_date date default null::date, p_direction character varying default null::character varying)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
DECLARE
  v_date date := COALESCE(p_travel_date, (now() AT TIME ZONE 'Asia/Karachi')::date);
  v_direction varchar := COALESCE(p_direction, 'outbound');
  v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
  v_run route_runs%ROWTYPE;
  v_result jsonb;
  v_cash_collected numeric;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;
  IF NOT (is_route_administrator(p_route_id) OR is_route_operator(p_route_id) OR is_terminal_incharge_or_admin(route_origin_counter_id(p_route_id))) THEN
    RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_run FROM route_runs WHERE route_id = p_route_id AND direction = v_direction AND (started_at AT TIME ZONE 'Asia/Karachi')::date = v_date ORDER BY started_at DESC LIMIT 1;

  SELECT COALESCE(SUM(amt), 0) INTO v_cash_collected FROM (
    SELECT CASE WHEN mb.payment_method = 'cash' THEN mb.total_amount_pkr ELSE 0 END AS amt
    FROM manual_ride_bookings mb
    WHERE mb.route_id = p_route_id AND mb.travel_date = v_date AND mb.direction = v_direction AND mb.status IN ('confirmed', 'no_show')
    UNION ALL
    SELECT CASE
      WHEN rb.announced_method = 'cash' THEN rb.total_amount_pkr
      WHEN rb.announced_method = 'pay_at_boarding' AND rb.fare_collected_at IS NOT NULL THEN rb.total_amount_pkr
      ELSE 0
    END AS amt
    FROM ride_bookings rb
    WHERE rb.route_id = p_route_id AND rb.travel_date = v_date AND rb.direction = v_direction AND NOT rb.is_mid_route_catch
      AND rb.status IN ('confirmed', 'no_show')
  ) cash;

  WITH rows AS (
    SELECT
      mb.id, 'manual'::varchar AS source, mb.passenger_name, mb.passenger_mobile, mb.seats, mb.total_amount_pkr AS amount,
      mb.payment_method, mb.status = 'confirmed' AS is_confirmed, mb.board_stop_id, mb.counter_id,
      mb.boarded_at, mb.dropped_off_at, mb.status,
      (SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.manual_ride_booking_id = mb.id) AS seat_numbers,
      (SELECT array_agg(coalesce(sn.gender, mbp.gender) ORDER BY sn.seat_number)
         FROM ride_booking_seat_numbers sn LEFT JOIN manual_ride_booking_passengers mbp ON mbp.manual_ride_booking_id = sn.manual_ride_booking_id AND mbp.seat_number = sn.seat_number
         WHERE sn.manual_ride_booking_id = mb.id) AS seat_genders
    FROM manual_ride_bookings mb
    WHERE mb.route_id = p_route_id AND mb.travel_date = v_date AND mb.status IN ('confirmed', 'no_show')
      AND mb.direction = v_direction
    UNION ALL
    SELECT
      rb.id, 'app'::varchar AS source, COALESCE(rb.passenger_name, pu.full_name) AS passenger_name, COALESCE(rb.passenger_mobile, pu.mobile) AS passenger_mobile, rb.seats, rb.total_amount_pkr AS amount,
      rb.announced_method, rb.status = 'confirmed' AS is_confirmed, rb.board_stop_id, NULL::uuid AS counter_id,
      rb.boarded_at, rb.dropped_off_at, rb.status,
      (SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.ride_booking_id = rb.id) AS seat_numbers,
      (SELECT array_agg(sn.gender ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.ride_booking_id = rb.id) AS seat_genders
    FROM ride_bookings rb JOIN portal_users pu ON pu.id = rb.portal_user_id
    WHERE rb.route_id = p_route_id AND rb.travel_date = v_date AND rb.status IN ('announced', 'confirmed', 'reserved_unpaid') AND NOT rb.is_mid_route_catch
      AND rb.direction = v_direction
  ),
  onboard AS (
    SELECT jsonb_build_object('id', id, 'source', source, 'passenger_name', passenger_name, 'passenger_mobile', passenger_mobile,
      'seats', seats, 'seat_numbers', seat_numbers, 'seat_genders', seat_genders, 'amount', amount, 'payment_method', payment_method, 'is_confirmed', is_confirmed,
      'boarded_at', boarded_at, 'dropped_off_at', dropped_off_at, 'status', status, 'counter_id', counter_id) AS row
    FROM rows WHERE board_stop_id IS NULL
  ),
  next_stop AS (
    SELECT rs.label, rs.stop_order, jsonb_build_object('id', rows.id, 'source', rows.source, 'passenger_name', rows.passenger_name, 'passenger_mobile', rows.passenger_mobile,
      'seats', rows.seats, 'seat_numbers', rows.seat_numbers, 'seat_genders', rows.seat_genders, 'amount', rows.amount, 'payment_method', rows.payment_method, 'is_confirmed', rows.is_confirmed,
      'boarded_at', rows.boarded_at, 'dropped_off_at', rows.dropped_off_at, 'status', rows.status, 'counter_id', rows.counter_id) AS row
    FROM rows JOIN route_stops rs ON rs.id = rows.board_stop_id
  )
  SELECT jsonb_build_object(
    'route_id', p_route_id, 'origin', v_route.origin, 'destination', v_route.destination, 'travel_date', v_date,
    'owner_name', v_vehicle.owner_name, 'vehicle_type', v_vehicle.vehicle_type, 'vehicle_number', v_vehicle.vehicle_number,
    'run_started_at', v_run.started_at, 'run_ended_at', v_run.ended_at,
    'onboard_now', (SELECT COALESCE(jsonb_agg(row), '[]'::jsonb) FROM onboard),
    'next_stops', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('label', label, 'passengers', passengers) ORDER BY stop_order), '[]'::jsonb)
      FROM (SELECT label, stop_order, jsonb_agg(row) AS passengers FROM next_stop GROUP BY label, stop_order) g
    ),
    'total_confirmed_count', (SELECT COALESCE(SUM(seats), 0) FROM rows WHERE is_confirmed),
    'total_unconfirmed_count', (SELECT COALESCE(SUM(seats), 0) FROM rows WHERE NOT is_confirmed),
    'cash_collected_pkr', v_cash_collected,
    'by_source', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('source', source, 'seats', total_seats) ORDER BY source), '[]'::jsonb)
      FROM (SELECT source, SUM(seats) AS total_seats FROM rows WHERE is_confirmed GROUP BY source) g
    ),
    'by_counter', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'counter_id', counter_id, 'counter_name', counter_name, 'city', city, 'seats', total_seats
      ) ORDER BY total_seats DESC), '[]'::jsonb)
      FROM (
        SELECT r.counter_id, c.name AS counter_name, c.city, SUM(r.seats) AS total_seats
        FROM rows r LEFT JOIN fleet_counters c ON c.id = r.counter_id
        WHERE r.is_confirmed AND r.source = 'manual'
        GROUP BY r.counter_id, c.name, c.city
      ) g
    ),
    'adjacency_warnings', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('seat_a', LEAST(seat_number, other_seat_number), 'seat_b', GREATEST(seat_number, other_seat_number))), '[]'::jsonb)
      FROM route_seat_adjacency_conflicts(p_route_id, v_date, v_direction)
    )
  ) INTO v_result;

  RETURN v_result;
END;
$function$;

-- my_vehicle_route_bookings (922) never returned direction/departure
-- time at all -- the owner/staff "Bookings" list had no way to compute
-- a reserved_unpaid hold's "expires <time>" without it.
CREATE OR REPLACE FUNCTION my_vehicle_route_bookings(p_vehicle_id uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', rb.id, 'status', rb.status, 'total_amount_pkr', rb.total_amount_pkr, 'seats', rb.seats,
    'travel_date', rb.travel_date, 'rejected_reason', rb.rejected_reason, 'seat_accepted_at', rb.seat_accepted_at,
    'passenger_name', COALESCE(pu.display_name, pu.full_name),
    'passenger_mobile', pu.mobile,
    'origin', vr.origin, 'origin_ur', vr.origin_ur, 'destination', vr.destination, 'destination_ur', vr.destination_ur,
    'direction', rb.direction, 'departure_time', vr.departure_time, 'return_departure_time', vr.return_departure_time
  ) ORDER BY rb.created_at DESC), '[]'::jsonb)
  FROM ride_bookings rb
  JOIN vehicle_routes vr ON vr.id = rb.route_id
  LEFT JOIN portal_users pu ON pu.id = rb.portal_user_id
  WHERE vr.vehicle_id = p_vehicle_id AND can_manage_vehicle(p_vehicle_id)
  LIMIT 20;
$$;
REVOKE ALL ON FUNCTION my_vehicle_route_bookings(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION my_vehicle_route_bookings(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.run_unpaid_hold_release_sweep()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE r record;
BEGIN
  -- 60-minute warning, once per booking.
  FOR r IN
    SELECT b.id, b.ticket_no, b.portal_user_id,
      (CASE WHEN b.direction = 'return' THEN (b.travel_date + vr.return_departure_time) ELSE (b.travel_date + vr.departure_time) END) AT TIME ZONE 'Asia/Karachi' AS departure_ts
    FROM ride_bookings b JOIN vehicle_routes vr ON vr.id = b.route_id
    WHERE b.status = 'reserved_unpaid' AND b.unpaid_hold_reminder_sent_at IS NULL
  LOOP
    IF r.departure_ts IS NOT NULL AND now() >= r.departure_ts - interval '60 minutes' AND now() < r.departure_ts - interval '30 minutes' THEN
      UPDATE ride_bookings SET unpaid_hold_reminder_sent_at = now() WHERE id = r.id;
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
      VALUES (r.portal_user_id, 'ride_booking_unpaid_hold_expiring',
        'Pay now — your seat hold expires soon', 'ابھی ادائیگی کریں — آپ کی نشست کی مہلت جلد ختم ہو رہی ہے',
        'Ticket ' || r.ticket_no || ': this seat releases in 30 minutes unless you pay at boarding or the driver marks it collected.',
        'ٹکٹ ' || r.ticket_no || ': اگر سوار ہوتے وقت ادائیگی نہ ہوئی یا ڈرائیور نے وصولی کا نشان نہ لگایا تو یہ نشست 30 منٹ میں خالی ہو جائے گی۔',
        '/portal/marketplace/trips');
    END IF;
  END LOOP;

  -- Release at 30 minutes before departure.
  FOR r IN
    SELECT b.id, b.ticket_no, b.portal_user_id, b.route_id, b.seats, vr.tenant_id, vr.origin, vr.destination,
      (CASE WHEN b.direction = 'return' THEN (b.travel_date + vr.return_departure_time) ELSE (b.travel_date + vr.departure_time) END) AT TIME ZONE 'Asia/Karachi' AS departure_ts
    FROM ride_bookings b JOIN vehicle_routes vr ON vr.id = b.route_id
    WHERE b.status = 'reserved_unpaid'
  LOOP
    IF r.departure_ts IS NOT NULL AND now() >= r.departure_ts - interval '30 minutes' THEN
      UPDATE ride_bookings SET status = 'cancelled', cancelled_at = now(), cancellation_reason = 'Unpaid pay-at-boarding hold auto-released 30 minutes before departure'
      WHERE id = r.id;
      -- H1 fix: free the seat lock -- assert_seat_segment_free checks
      -- this table directly, with no join back to booking status, so
      -- leaving the row behind kept the seat unavailable forever.
      DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = r.id;
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
      VALUES (r.portal_user_id, 'ride_booking_unpaid_hold_released',
        'Unpaid seat hold released', 'غیر ادا شدہ نشست خالی کر دی گئی',
        'Ticket ' || r.ticket_no || ' on ' || r.origin || ' → ' || r.destination || ' was released because it was never paid.',
        'ٹکٹ ' || r.ticket_no || ' (' || r.origin || ' → ' || r.destination || ') خالی کر دیا گیا کیونکہ ادائیگی نہیں ہوئی۔',
        '/portal/marketplace/trips');
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
      SELECT rec.portal_user_id, 'route_unpaid_hold_released', 'Unpaid hold released', 'غیر ادا شدہ نشست خالی',
        r.seats || ' seat(s), ticket ' || r.ticket_no || ', released unpaid 30 minutes before departure.',
        r.seats || ' نشست(یں)، ٹکٹ ' || r.ticket_no || '، ادائیگی نہ ہونے پر روانگی سے 30 منٹ پہلے خالی کر دی گئیں۔',
        '/portal/fleet/bookings?route=' || r.route_id, r.tenant_id
      FROM fleet_ops_recipients(r.route_id) rec;
    END IF;
  END LOOP;
END;
$function$;
REVOKE ALL ON FUNCTION public.run_unpaid_hold_release_sweep() FROM PUBLIC, anon, authenticated;
