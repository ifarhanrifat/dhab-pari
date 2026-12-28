-- Dec 29 fix order, A9: "Chalan stop names still English in several
-- places" -- despite 1324 (section 4, 4.1) already fixing route_stops'
-- own label/label_ur for next_stops and stop_challans. Reading both
-- RPCs closely (true-latest for each: 1324) against the actual
-- reported "Seen" cases (route headline "Peshawar -> Karachi", stop
-- list "Multan General Bus Stand · Multan", "Sohrab Goth Terminal ·
-- Karachi") shows 1324 only ever touched route_stops.label_ur -- a
-- SEPARATE field, fleet_counters.name_ur/city_ur (added 1146, real
-- data backfilled 1244: Multan -> ملتان, Karachi -> کراچی, etc, still
-- live and correct today), was never selected by either function at
-- all. Every reported "Seen" string is a TERMINAL name/city (a real
-- counter row), not a plain route-stop label -- exactly the field
-- 1324 didn't touch.
--
-- Also found, same screen, same root cause: route_departure_chalan's
-- own returned 'origin'/'destination' (the route headline rendered at
-- the top of the chalan and in the stop-sequence "origin" row) never
-- included vehicle_routes.origin_ur/destination_ur either.
--
-- Frontend half of this fix (src/app/portal/(dashboard)/fleet/chalan/
-- page.tsx): the route_stops/fleet_counters direct-table selects for
-- the stop-reassign dropdown and the counter picker also never asked
-- for name_ur/city_ur -- fixed there directly, no RPC involved for
-- those two.
--
-- Both bodies below are the true-latest (1324) reproduced verbatim,
-- with only the named columns added to each SELECT/jsonb_build_object.
-- No parameter list change on either function, so no DROP needed.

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
    SELECT rs.label, rs.label_ur, rs.stop_order, jsonb_build_object('id', rows.id, 'source', rows.source, 'passenger_name', rows.passenger_name, 'passenger_mobile', rows.passenger_mobile,
      'seats', rows.seats, 'seat_numbers', rows.seat_numbers, 'seat_genders', rows.seat_genders, 'amount', rows.amount, 'payment_method', rows.payment_method, 'is_confirmed', rows.is_confirmed,
      'boarded_at', rows.boarded_at, 'dropped_off_at', rows.dropped_off_at, 'status', rows.status, 'counter_id', rows.counter_id) AS row
    FROM rows JOIN route_stops rs ON rs.id = rows.board_stop_id
  )
  SELECT jsonb_build_object(
    'route_id', p_route_id, 'origin', v_route.origin, 'origin_ur', v_route.origin_ur, 'destination', v_route.destination, 'destination_ur', v_route.destination_ur, 'travel_date', v_date,
    'owner_name', v_vehicle.owner_name, 'vehicle_type', v_vehicle.vehicle_type, 'vehicle_number', v_vehicle.vehicle_number,
    'run_started_at', v_run.started_at, 'run_ended_at', v_run.ended_at,
    'onboard_now', (SELECT COALESCE(jsonb_agg(row), '[]'::jsonb) FROM onboard),
    'next_stops', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('label', label, 'label_ur', label_ur, 'passengers', passengers) ORDER BY stop_order), '[]'::jsonb)
      FROM (SELECT label, label_ur, stop_order, jsonb_agg(row) AS passengers FROM next_stop GROUP BY label, label_ur, stop_order) g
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
        'counter_id', counter_id, 'counter_name', counter_name, 'counter_name_ur', counter_name_ur, 'city', city, 'city_ur', city_ur, 'seats', total_seats
      ) ORDER BY total_seats DESC), '[]'::jsonb)
      FROM (
        SELECT r.counter_id, c.name AS counter_name, c.name_ur AS counter_name_ur, c.city, c.city_ur, SUM(r.seats) AS total_seats
        FROM rows r LEFT JOIN fleet_counters c ON c.id = r.counter_id
        WHERE r.is_confirmed AND r.source = 'manual'
        GROUP BY r.counter_id, c.name, c.name_ur, c.city, c.city_ur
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

CREATE OR REPLACE FUNCTION route_master_trip_challan(p_route_id uuid, p_travel_date date, p_direction varchar DEFAULT 'outbound') RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_route vehicle_routes%ROWTYPE; v_run route_runs%ROWTYPE;
  v_revenue decimal; v_expenses decimal; v_advances decimal; v_handovers decimal;
  v_result jsonb;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_manage_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v_run FROM route_runs WHERE route_id = p_route_id AND direction = p_direction
    AND (started_at AT TIME ZONE 'Asia/Karachi')::date = p_travel_date ORDER BY started_at DESC LIMIT 1;

  SELECT
    COALESCE((SELECT SUM(total_amount_pkr) FROM manual_ride_bookings
      WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction AND status IN ('confirmed', 'no_show')), 0)
    + COALESCE((SELECT SUM(total_amount_pkr) FROM ride_bookings
      WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction AND status IN ('announced', 'confirmed') AND NOT is_mid_route_catch), 0)
  INTO v_revenue;

  SELECT COALESCE(SUM(amount_pkr), 0) INTO v_expenses FROM vehicle_expenses WHERE route_run_id = v_run.id;
  SELECT COALESCE(SUM(driver_advance_pkr), 0) INTO v_advances FROM route_stop_challans WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction;
  SELECT COALESCE(SUM(amount_pkr), 0) INTO v_handovers FROM route_driver_cash_handovers WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction AND status = 'confirmed';

  SELECT jsonb_build_object(
    'route_id', p_route_id, 'travel_date', p_travel_date, 'direction', p_direction,
    'origin', v_route.origin, 'destination', v_route.destination,
    'run_started_at', v_run.started_at, 'run_ended_at', v_run.ended_at,
    'stop_challans', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'id', sc.id, 'stop_id', sc.stop_id, 'stop_label', rs.label, 'stop_label_ur', rs.label_ur,
        'terminal_city', fc.city, 'terminal_city_ur', fc.city_ur, 'terminal_name', fc.name, 'terminal_name_ur', fc.name_ur,
        'expected_count', sc.expected_count, 'boarded_count', sc.boarded_count, 'no_show_count', sc.no_show_count,
        'cash_collected_pkr', sc.cash_collected_pkr, 'digital_collected_pkr', sc.digital_collected_pkr,
        'driver_advance_pkr', sc.driver_advance_pkr, 'other_cash_pkr', sc.other_cash_pkr, 'note', sc.note, 'closed_at', sc.closed_at
      ) ORDER BY COALESCE(rs.stop_order, -1)), '[]'::jsonb)
      FROM route_stop_challans sc
      LEFT JOIN route_stops rs ON rs.id = sc.stop_id
      LEFT JOIN fleet_counters fc ON fc.id = rs.counter_id
      WHERE sc.route_id = p_route_id AND sc.travel_date = p_travel_date AND sc.direction = p_direction
    ),
    'total_stops', (SELECT COUNT(*) FROM route_stops WHERE route_id = p_route_id),
    'closed_stops', (SELECT COUNT(*) FROM route_stop_challans WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction),
    'revenue_pkr', v_revenue,
    'expenses_pkr', v_expenses,
    'driver_advances_pkr', v_advances,
    'driver_handovers_pkr', v_handovers,
    'driver_cash_float_pkr', v_advances - v_handovers,
    'net_result_pkr', v_revenue - v_expenses,
    'handovers', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('id', h.id, 'amount_pkr', h.amount_pkr, 'received_by_counter_id', h.received_by_counter_id,
        'counter_city', fc.city, 'counter_city_ur', fc.city_ur, 'note', h.note, 'status', h.status, 'created_at', h.created_at) ORDER BY h.created_at), '[]'::jsonb)
      FROM route_driver_cash_handovers h LEFT JOIN fleet_counters fc ON fc.id = h.received_by_counter_id
      WHERE h.route_id = p_route_id AND h.travel_date = p_travel_date AND h.direction = p_direction
    )
  ) INTO v_result;

  RETURN v_result;
END;
$$;

-- Read-only check after applying, QA-BUS-01's route
-- ('e3a42546-0b37-4944-b200-ea798cf0267c'), confirming the new fields
-- are non-null where the underlying data already has them:
-- select route_departure_chalan('e3a42546-0b37-4944-b200-ea798cf0267c', current_date, 'outbound') -> 'origin_ur';
-- select route_departure_chalan('e3a42546-0b37-4944-b200-ea798cf0267c', current_date, 'outbound') -> 'by_counter';
-- select route_master_trip_challan('e3a42546-0b37-4944-b200-ea798cf0267c', current_date, 'outbound') -> 'stop_challans';
