-- Dec 29 retest item 4.1: "Counter form, stop pickers, staff bookings
-- list, roster rows, driver duty card, driver pill, job calendar still
-- showing raw English city/date strings instead of name_ur fields from
-- 1342." For the staff bookings list specifically: fleet_search_
-- bookings (true-latest: 1302) never selected vr.origin_ur/
-- destination_ur at all in either half of its UNION ALL -- no frontend
-- fix alone could have shown anything but English here, since the data
-- never left the database. Every other key copied verbatim from 1302.
CREATE OR REPLACE FUNCTION public.fleet_search_bookings(p_fleet_id uuid, p_query text DEFAULT NULL::text, p_travel_date date DEFAULT NULL::date, p_status text DEFAULT NULL::text, p_route_id uuid DEFAULT NULL::uuid, p_counter_id uuid DEFAULT NULL::uuid, p_this_month boolean DEFAULT false)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare
  v_result jsonb; v_q text := nullif(trim(coalesce(p_query, '')), '');
  v_month_start timestamptz := date_trunc('month', (now() at time zone 'Asia/Karachi')) at time zone 'Asia/Karachi';
  v_month_end timestamptz := (date_trunc('month', (now() at time zone 'Asia/Karachi')) + interval '1 month') at time zone 'Asia/Karachi';
  v_role varchar; v_my_counter_id uuid; v_effective_counter_id uuid;
begin
  if not (exists (select 1 from fleets f where f.id = p_fleet_id and f.owning_portal_user_id = current_portal_user_id())
      or exists (select 1 from fleet_staff fs where fs.fleet_id = p_fleet_id and fs.portal_user_id = current_portal_user_id())) then
    raise exception 'You do not manage this fleet.' using errcode = 'P0001';
  end if;

  select fs.role, fs.counter_id into v_role, v_my_counter_id from fleet_staff fs where fs.fleet_id = p_fleet_id and fs.portal_user_id = current_portal_user_id();

  if v_role = 'terminal_staff' and v_my_counter_id is not null then
    v_effective_counter_id := v_my_counter_id;
  else
    v_effective_counter_id := p_counter_id;
  end if;

  select coalesce(jsonb_agg(row order by row->>'travel_date' desc), '[]'::jsonb) into v_result from (
    select jsonb_build_object(
      'id', mb.id, 'source', 'manual', 'passenger_name', mb.passenger_name, 'passenger_mobile', mb.passenger_mobile,
      'route_id', mb.route_id, 'origin', vr.origin, 'destination', vr.destination, 'origin_ur', vr.origin_ur, 'destination_ur', vr.destination_ur, 'owner_name', v.owner_name,
      'travel_date', mb.travel_date, 'seats', mb.seats, 'amount_pkr', mb.total_amount_pkr,
      'status', mb.status, 'payment_method', mb.payment_method, 'counter_id', mb.counter_id,
      'vehicle_id', v.id, 'is_van_kind', vc.vehicle_kind = 'van', 'total_seats', v.total_seats, 'is_sleeper', v.is_sleeper,
      'seat_numbers', (select array_agg(sn.seat_number order by sn.seat_number) from ride_booking_seat_numbers sn where sn.manual_ride_booking_id = mb.id),
      'ticket_no', mb.ticket_no, 'boarded_at', mb.boarded_at, 'vehicle_number', v.vehicle_number, 'service_code', vr.service_code,
      'emergency_contact_phone', mb.emergency_contact_phone, 'luggage_note', mb.luggage_note,
      'seat_accepted_at', null::timestamptz, 'dropped_off_at', mb.dropped_off_at,
      'board_stop_id', mb.board_stop_id, 'board_stop_label', bs.label, 'alight_stop_id', mb.alight_stop_id, 'alight_stop_label', als.label,
      'discount_pct', mb.discount_pct, 'discount_value', mb.discount_value,
      'cancellation_reason', mb.cancellation_reason, 'refund_pct', mb.refund_pct, 'refund_amount_pkr', mb.refund_amount_pkr, 'cancelled_at', mb.cancelled_at,
      'booked_by_name', rec.full_name, 'created_at', mb.created_at, 'return_leg_of', mb.return_leg_of
    ) as row
    from manual_ride_bookings mb join vehicle_routes vr on vr.id = mb.route_id join vehicles v on v.id = vr.vehicle_id
    left join vehicle_categories vc on vc.id = v.category_id
    left join route_stops bs on bs.id = mb.board_stop_id
    left join route_stops als on als.id = mb.alight_stop_id
    left join portal_users rec on rec.id = mb.recorded_by_portal_user_id
    where v.fleet_id = p_fleet_id
      and (v_effective_counter_id is null or mb.counter_id = v_effective_counter_id)
      and (v_role != 'terminal_staff' or mb.counter_id is not null)
      and (p_travel_date is null or mb.travel_date = p_travel_date)
      and (p_route_id is null or mb.route_id = p_route_id)
      and (not p_this_month or (mb.created_at >= v_month_start and mb.created_at < v_month_end))
      and (v_q is null or mb.passenger_name ilike '%' || v_q || '%' or mb.passenger_mobile ilike '%' || v_q || '%' or mb.ticket_no ilike '%' || v_q || '%')
      and (
        (p_status is null and mb.status = 'confirmed')
        or p_status = 'all'
        or (p_status = 'confirmed' and mb.status = 'confirmed')
        or (p_status = 'cancelled' and mb.status = 'cancelled')
        or (p_status = 'no_show' and mb.status = 'no_show')
      )

    union all

    select jsonb_build_object(
      'id', rb.id, 'source', 'app', 'passenger_name', pu.full_name, 'passenger_mobile', pu.mobile,
      'route_id', rb.route_id, 'origin', vr.origin, 'destination', vr.destination, 'origin_ur', vr.origin_ur, 'destination_ur', vr.destination_ur, 'owner_name', v.owner_name,
      'travel_date', rb.travel_date, 'seats', rb.seats, 'amount_pkr', rb.total_amount_pkr,
      'status', rb.status, 'payment_method', rb.announced_method, 'counter_id', null,
      'vehicle_id', v.id, 'is_van_kind', vc.vehicle_kind = 'van', 'total_seats', v.total_seats, 'is_sleeper', v.is_sleeper,
      'seat_numbers', (select array_agg(sn.seat_number order by sn.seat_number) from ride_booking_seat_numbers sn where sn.ride_booking_id = rb.id),
      'ticket_no', rb.ticket_no, 'boarded_at', rb.boarded_at, 'vehicle_number', v.vehicle_number, 'service_code', vr.service_code,
      'emergency_contact_phone', null, 'luggage_note', rb.luggage_note,
      'seat_accepted_at', rb.seat_accepted_at, 'dropped_off_at', rb.dropped_off_at,
      'board_stop_id', rb.board_stop_id, 'board_stop_label', bs.label, 'alight_stop_id', rb.alight_stop_id, 'alight_stop_label', als.label,
      'discount_pct', null::numeric, 'discount_value', null::numeric,
      'cancellation_reason', rb.cancellation_reason, 'refund_pct', rb.refund_pct, 'refund_amount_pkr', rb.refund_amount_pkr, 'cancelled_at', rb.cancelled_at,
      'booked_by_name', null::text, 'created_at', rb.created_at, 'return_leg_of', null::uuid
    ) as row
    from ride_bookings rb join vehicle_routes vr on vr.id = rb.route_id join vehicles v on v.id = vr.vehicle_id
    left join vehicle_categories vc on vc.id = v.category_id
    join portal_users pu on pu.id = rb.portal_user_id
    left join route_stops bs on bs.id = rb.board_stop_id
    left join route_stops als on als.id = rb.alight_stop_id
    where v.fleet_id = p_fleet_id
      and (
        v_effective_counter_id is null
        or exists (select 1 from route_stops rs where rs.id = rb.board_stop_id and rs.counter_id = v_effective_counter_id)
        or (rb.board_stop_id is null and exists (select 1 from fleet_counters fc where fc.id = v_effective_counter_id and lower(fc.city) = lower(vr.origin)))
      )
      and (p_travel_date is null or rb.travel_date = p_travel_date)
      and (p_route_id is null or rb.route_id = p_route_id)
      and (not p_this_month or (rb.created_at >= v_month_start and rb.created_at < v_month_end))
      and (v_q is null or pu.full_name ilike '%' || v_q || '%' or pu.mobile ilike '%' || v_q || '%' or rb.ticket_no ilike '%' || v_q || '%')
      and (
        (p_status is null and rb.status in ('announced', 'confirmed'))
        or p_status = 'all'
        or (p_status = 'confirmed' and rb.status = 'confirmed')
        or (p_status = 'pending' and rb.status = 'announced')
        or (p_status = 'cancelled' and rb.status in ('cancelled', 'rejected'))
        or (p_status = 'no_show' and rb.status = 'no_show')
      )
  ) rows;
  return v_result;
end;
$function$;
REVOKE ALL ON FUNCTION public.fleet_search_bookings(uuid, text, date, text, uuid, uuid, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.fleet_search_bookings(uuid, text, date, text, uuid, uuid, boolean) TO authenticated;

-- Read-only check once applied: a QA route whose vehicle_routes has
-- origin_ur/destination_ur set should now carry them through.
-- select jsonb_pretty(fleet_search_bookings('0ad2186e-6cd6-4369-81f2-74bda2d30558'::uuid)) limit 1;

-- Same gap, driver's own departure chalan (route_departure_chalan,
-- true-latest: 1235): v_route is already a full vehicle_routes%ROWTYPE
-- fetch, origin_ur/destination_ur were sitting right there unused.
-- Everything else copied verbatim from 1235.
CREATE OR REPLACE FUNCTION public.route_departure_chalan(p_route_id uuid, p_travel_date date DEFAULT NULL::date, p_direction character varying DEFAULT NULL::character varying)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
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
      (SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.manual_ride_booking_id = mb.id) AS seat_numbers
    FROM manual_ride_bookings mb
    WHERE mb.route_id = p_route_id AND mb.travel_date = v_date AND mb.status IN ('confirmed', 'no_show')
      AND mb.direction = v_direction
    UNION ALL
    SELECT
      rb.id, 'app'::varchar AS source, COALESCE(rb.passenger_name, pu.full_name) AS passenger_name, COALESCE(rb.passenger_mobile, pu.mobile) AS passenger_mobile, rb.seats, rb.total_amount_pkr AS amount,
      rb.announced_method, rb.status = 'confirmed' AS is_confirmed, rb.board_stop_id, NULL::uuid AS counter_id,
      rb.boarded_at, rb.dropped_off_at, rb.status,
      (SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.ride_booking_id = rb.id) AS seat_numbers
    FROM ride_bookings rb JOIN portal_users pu ON pu.id = rb.portal_user_id
    WHERE rb.route_id = p_route_id AND rb.travel_date = v_date AND rb.status IN ('announced', 'confirmed') AND NOT rb.is_mid_route_catch
      AND rb.direction = v_direction
  ),
  onboard AS (
    SELECT jsonb_build_object('id', id, 'source', source, 'passenger_name', passenger_name, 'passenger_mobile', passenger_mobile,
      'seats', seats, 'seat_numbers', seat_numbers, 'amount', amount, 'payment_method', payment_method, 'is_confirmed', is_confirmed,
      'boarded_at', boarded_at, 'dropped_off_at', dropped_off_at, 'status', status, 'counter_id', counter_id) AS row
    FROM rows WHERE board_stop_id IS NULL
  ),
  next_stop AS (
    SELECT rs.label, rs.stop_order, jsonb_build_object('id', rows.id, 'source', rows.source, 'passenger_name', rows.passenger_name, 'passenger_mobile', rows.passenger_mobile,
      'seats', rows.seats, 'seat_numbers', rows.seat_numbers, 'amount', rows.amount, 'payment_method', rows.payment_method, 'is_confirmed', rows.is_confirmed,
      'boarded_at', rows.boarded_at, 'dropped_off_at', rows.dropped_off_at, 'status', rows.status, 'counter_id', rows.counter_id) AS row
    FROM rows JOIN route_stops rs ON rs.id = rows.board_stop_id
  )
  SELECT jsonb_build_object(
    'route_id', p_route_id, 'origin', v_route.origin, 'destination', v_route.destination, 'origin_ur', v_route.origin_ur, 'destination_ur', v_route.destination_ur, 'travel_date', v_date,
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
    )
  ) INTO v_result;

  RETURN v_result;
END;
$function$;
REVOKE ALL ON FUNCTION public.route_departure_chalan(uuid, date, character varying) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.route_departure_chalan(uuid, date, character varying) TO authenticated;

-- Driver's own job calendar (my_driver_job_calendar, true-latest:
-- 1163) has the identical gap on both legs. Everything else copied
-- verbatim from 1163.
CREATE OR REPLACE FUNCTION public.my_driver_job_calendar(p_date_from date, p_date_to date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_portal_user_id uuid := current_portal_user_id();
BEGIN
  IF p_date_to - p_date_from > 60 THEN RAISE EXCEPTION 'Pick a range of at most 60 days.' USING ERRCODE = 'P0001'; END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(row ORDER BY (row->>'the_date')::date, row->>'departure_time') FROM (
      SELECT jsonb_build_object(
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'origin_ur', vr.origin_ur, 'destination_ur', vr.destination_ur, 'departure_time', vr.departure_time,
        'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type, 'the_date', d::date, 'via', eff.via, 'is_return_leg', false
      ) AS row
      FROM vehicle_routes vr
      JOIN vehicles v ON v.id = vr.vehicle_id
      CROSS JOIN generate_series(p_date_from, p_date_to, interval '1 day') d
      CROSS JOIN LATERAL effective_route_driver(vr.id, d::date) eff
      WHERE vr.is_active AND v.is_active AND extract(dow FROM d)::int = ANY(vr.days_of_week)
        AND eff.portal_user_id = v_portal_user_id

      UNION ALL

      SELECT jsonb_build_object(
        'route_id', vr.id, 'origin', vr.destination, 'destination', vr.origin, 'origin_ur', vr.destination_ur, 'destination_ur', vr.origin_ur, 'departure_time', vr.return_departure_time,
        'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type, 'the_date', d::date, 'via', eff.via, 'is_return_leg', true
      ) AS row
      FROM vehicle_routes vr
      JOIN vehicles v ON v.id = vr.vehicle_id
      CROSS JOIN generate_series(p_date_from, p_date_to, interval '1 day') d
      CROSS JOIN LATERAL effective_route_driver(vr.id, d::date) eff
      WHERE vr.is_active AND v.is_active AND vr.is_two_way AND vr.return_departure_time IS NOT NULL
        AND extract(dow FROM d)::int = ANY(vr.return_days_of_week)
        AND eff.portal_user_id = v_portal_user_id
    ) rows
  ), '[]'::jsonb) || jsonb_build_object('leave_dates', (
    SELECT COALESCE(jsonb_agg(jsonb_build_object('the_date', dl.leave_date, 'reason', dl.reason) ORDER BY dl.leave_date), '[]'::jsonb)
    FROM driver_leave dl JOIN fleet_staff fs ON fs.id = dl.fleet_staff_id
    WHERE fs.portal_user_id = v_portal_user_id AND dl.leave_date BETWEEN p_date_from AND p_date_to
  ));
END;
$function$;
REVOKE ALL ON FUNCTION public.my_driver_job_calendar(date, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.my_driver_job_calendar(date, date) TO authenticated;

-- "Driver pill" (fleet/drivers, the on-trip/free-at column):
-- fleet_driver_roster (true-latest: 1305) built active_route from
-- only origin/destination. Everything else copied verbatim from 1305.
CREATE OR REPLACE FUNCTION public.fleet_driver_roster(p_fleet_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $function$
DECLARE v_result jsonb;
BEGIN
  IF NOT fleet_viewer_is_owner_or_fleet_manager(p_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or manager can view the driver roster.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(row ORDER BY row->>'vehicle_number'), '[]'::jsonb) INTO v_result FROM (
    SELECT jsonb_build_object(
      'vehicle_id', v.id, 'vehicle_number', v.vehicle_number, 'owner_name', v.owner_name, 'owner_mobile', v.owner_mobile, 'vehicle_type', v.vehicle_type,
      'fleet_staff_id', fs.id,
      'status', CASE WHEN active.id IS NOT NULL THEN 'on_trip' ELSE 'free' END,
      'active_route', CASE WHEN active.id IS NOT NULL THEN jsonb_build_object('origin', avr.origin, 'destination', avr.destination, 'origin_ur', avr.origin_ur, 'destination_ur', avr.destination_ur, 'started_at', active.started_at) ELSE NULL END,
      'free_at_station', CASE WHEN active.id IS NULL THEN COALESCE(last_run.city, home.origin) ELSE NULL END
    ) AS row
    FROM vehicles v
    LEFT JOIN fleet_staff fs ON fs.portal_user_id = v.portal_user_id AND fs.fleet_id = p_fleet_id
    LEFT JOIN LATERAL (
      SELECT rr.id, rr.started_at, rr.route_id FROM route_runs rr JOIN vehicle_routes vr2 ON vr2.id = rr.route_id
      WHERE vr2.vehicle_id = v.id AND rr.ended_at IS NULL ORDER BY rr.started_at DESC LIMIT 1
    ) active ON true
    LEFT JOIN vehicle_routes avr ON avr.id = active.route_id
    LEFT JOIN LATERAL (
      SELECT CASE WHEN rr.direction = 'outbound' THEN vr3.destination ELSE vr3.origin END AS city
      FROM route_runs rr JOIN vehicle_routes vr3 ON vr3.id = rr.route_id
      WHERE vr3.vehicle_id = v.id AND rr.ended_at IS NOT NULL ORDER BY rr.ended_at DESC LIMIT 1
    ) last_run ON true
    LEFT JOIN LATERAL (
      SELECT origin FROM vehicle_routes WHERE vehicle_id = v.id AND is_active ORDER BY created_at LIMIT 1
    ) home ON true
    WHERE v.fleet_id = p_fleet_id
  ) rows;
  RETURN v_result;
END;
$function$;
REVOKE ALL ON FUNCTION public.fleet_driver_roster(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.fleet_driver_roster(uuid) TO authenticated;
