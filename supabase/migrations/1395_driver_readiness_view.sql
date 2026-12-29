-- Round 7, item 8: "Readiness view per upcoming trip, X hours before
-- departure: both drivers named, each one's current city/terminal
-- (check-in or last trip end), rest hours left, ready / not ready."
-- Real net-new gap -- nothing in the app surfaced this at all. Built
-- on infrastructure that already exists and is already correct:
-- effective_route_driver/effective_route_co_driver (942) for who's
-- assigned, route_day_has_rest_violation (1356) for the authoritative
-- ready/not-ready call (already used by fleet_route_roster's own
-- badges), driver_attendance_log (929) and route_run_driver_shifts
-- (879) for where a driver actually is right now.

-- Per-driver snapshot: current city (checked in now > last trip's
-- destination > home terminal, in that order of confidence) and a
-- plain "hours rested since last duty ended" figure, separate from
-- the authoritative ready/not-ready call below (which reuses
-- route_day_has_rest_violation's own, already-correct conflict scan
-- rather than re-deriving it here).
CREATE OR REPLACE FUNCTION driver_readiness_snapshot(p_fleet_staff_id uuid, p_route_id uuid, p_date date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_portal_user_id uuid; v_on_leave boolean; v_rest_violation boolean;
  v_checked_in_city varchar; v_checked_in_city_ur varchar; v_checked_in_since timestamptz;
  v_last_shift_end timestamptz; v_last_route_destination varchar; v_last_route_destination_ur varchar;
  v_currently_driving boolean;
  v_home_city varchar; v_home_city_ur varchar;
  v_rest_min_hours numeric := COALESCE((SELECT value::numeric FROM site_settings WHERE key = 'driver_min_rest_hours' LIMIT 1), 10);
  v_hours_rested numeric; v_current_city varchar; v_current_city_ur varchar; v_current_city_source varchar;
BEGIN
  IF p_fleet_staff_id IS NULL THEN RETURN NULL; END IF;
  SELECT fs.portal_user_id, EXISTS (SELECT 1 FROM driver_leave dl WHERE dl.fleet_staff_id = fs.id AND dl.leave_date = p_date),
    c.city, c.city_ur
  INTO v_portal_user_id, v_on_leave, v_home_city, v_home_city_ur
  FROM fleet_staff fs LEFT JOIN fleet_counters c ON c.id = fs.home_terminal_id
  WHERE fs.id = p_fleet_staff_id;

  SELECT c.city, c.city_ur, al.check_in_at INTO v_checked_in_city, v_checked_in_city_ur, v_checked_in_since
  FROM driver_attendance_log al JOIN fleet_counters c ON c.id = al.counter_id
  WHERE al.fleet_staff_id = p_fleet_staff_id AND al.check_out_at IS NULL
  ORDER BY al.check_in_at DESC LIMIT 1;

  SELECT (rrds.ended_at IS NULL) INTO v_currently_driving
  FROM route_run_driver_shifts rrds WHERE rrds.driver_portal_user_id = v_portal_user_id AND rrds.ended_at IS NULL LIMIT 1;

  SELECT rrds.ended_at, vr.destination, vr.destination_ur INTO v_last_shift_end, v_last_route_destination, v_last_route_destination_ur
  FROM route_run_driver_shifts rrds
  JOIN route_runs rr ON rr.id = rrds.route_run_id
  JOIN vehicle_routes vr ON vr.id = rr.route_id
  WHERE rrds.driver_portal_user_id = v_portal_user_id AND rrds.ended_at IS NOT NULL
  ORDER BY rrds.ended_at DESC LIMIT 1;

  IF v_checked_in_city IS NOT NULL THEN
    v_current_city := v_checked_in_city; v_current_city_ur := v_checked_in_city_ur; v_current_city_source := 'checked_in';
  ELSIF v_last_route_destination IS NOT NULL THEN
    v_current_city := v_last_route_destination; v_current_city_ur := v_last_route_destination_ur; v_current_city_source := 'last_trip';
  ELSIF v_home_city IS NOT NULL THEN
    v_current_city := v_home_city; v_current_city_ur := v_home_city_ur; v_current_city_source := 'home_terminal';
  ELSE
    v_current_city_source := 'unknown';
  END IF;

  v_hours_rested := CASE WHEN v_currently_driving THEN 0 WHEN v_last_shift_end IS NOT NULL THEN EXTRACT(epoch FROM (now() - v_last_shift_end)) / 3600 ELSE v_rest_min_hours END;

  SELECT route_day_has_rest_violation(p_route_id, p_date, p_fleet_staff_id) INTO v_rest_violation;

  RETURN jsonb_build_object(
    'fleet_staff_id', p_fleet_staff_id,
    'current_city', v_current_city, 'current_city_ur', v_current_city_ur, 'current_city_source', v_current_city_source,
    'checked_in_since', v_checked_in_since, 'currently_driving', COALESCE(v_currently_driving, false),
    'rest_hours_left', GREATEST(0, round((v_rest_min_hours - v_hours_rested)::numeric, 1)),
    'on_leave', v_on_leave, 'rest_violation', COALESCE(v_rest_violation, false),
    'ready', NOT v_on_leave AND NOT COALESCE(v_rest_violation, false) AND NOT COALESCE(v_currently_driving, false)
  );
END;
$$;
REVOKE ALL ON FUNCTION driver_readiness_snapshot(uuid, uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION driver_readiness_snapshot(uuid, uuid, date) TO authenticated;

-- Fleet-wide: every upcoming departure (outbound or return leg) within
-- the next p_hours_ahead hours, each with both drivers' readiness.
CREATE OR REPLACE FUNCTION fleet_departure_readiness(p_fleet_id uuid, p_hours_ahead integer DEFAULT 24) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
BEGIN
  IF NOT (EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id())) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(row ORDER BY (row->>'departure_at')::timestamptz) FROM (
      SELECT jsonb_build_object(
        'route_id', vr.id, 'vehicle_number', v.vehicle_number, 'the_date', d::date, 'is_return_leg', false,
        'origin', vr.origin, 'destination', vr.destination, 'origin_ur', vr.origin_ur, 'destination_ur', vr.destination_ur,
        'departure_time', vr.departure_time, 'departure_at', ((d::date + vr.departure_time) AT TIME ZONE 'Asia/Karachi'),
        'requires_second_driver', route_requires_second_driver(vr.id),
        'driver', driver_readiness_snapshot((SELECT fleet_staff_id FROM effective_route_driver(vr.id, d::date)), vr.id, d::date),
        'driver_name', (SELECT driver_name FROM effective_route_driver(vr.id, d::date)),
        'co_driver', CASE WHEN route_requires_second_driver(vr.id)
          THEN driver_readiness_snapshot((SELECT fleet_staff_id FROM effective_route_co_driver(vr.id, d::date)), vr.id, d::date) ELSE NULL END,
        'co_driver_name', CASE WHEN route_requires_second_driver(vr.id) THEN (SELECT driver_name FROM effective_route_co_driver(vr.id, d::date)) ELSE NULL END
      ) AS row
      FROM vehicle_routes vr JOIN vehicles v ON v.id = vr.vehicle_id
      CROSS JOIN generate_series(v_today, v_today + 1, interval '1 day') d
      WHERE v.fleet_id = p_fleet_id AND vr.is_active AND v.is_active AND vr.departure_time IS NOT NULL
        AND extract(dow FROM d)::int = ANY(vr.days_of_week)
        AND ((d::date + vr.departure_time) AT TIME ZONE 'Asia/Karachi') BETWEEN now() AND now() + (p_hours_ahead || ' hours')::interval

      UNION ALL

      SELECT jsonb_build_object(
        'route_id', vr.id, 'vehicle_number', v.vehicle_number, 'the_date', d::date, 'is_return_leg', true,
        'origin', vr.destination, 'destination', vr.origin, 'origin_ur', vr.destination_ur, 'destination_ur', vr.origin_ur,
        'departure_time', vr.return_departure_time, 'departure_at', ((d::date + vr.return_departure_time) AT TIME ZONE 'Asia/Karachi'),
        'requires_second_driver', route_requires_second_driver(vr.id),
        'driver', driver_readiness_snapshot((SELECT fleet_staff_id FROM effective_route_driver(vr.id, d::date)), vr.id, d::date),
        'driver_name', (SELECT driver_name FROM effective_route_driver(vr.id, d::date)),
        'co_driver', CASE WHEN route_requires_second_driver(vr.id)
          THEN driver_readiness_snapshot((SELECT fleet_staff_id FROM effective_route_co_driver(vr.id, d::date)), vr.id, d::date) ELSE NULL END,
        'co_driver_name', CASE WHEN route_requires_second_driver(vr.id) THEN (SELECT driver_name FROM effective_route_co_driver(vr.id, d::date)) ELSE NULL END
      ) AS row
      FROM vehicle_routes vr JOIN vehicles v ON v.id = vr.vehicle_id
      CROSS JOIN generate_series(v_today, v_today + 1, interval '1 day') d
      WHERE v.fleet_id = p_fleet_id AND vr.is_active AND v.is_active AND vr.is_two_way AND vr.return_departure_time IS NOT NULL
        AND extract(dow FROM d)::int = ANY(vr.return_days_of_week)
        AND ((d::date + vr.return_departure_time) AT TIME ZONE 'Asia/Karachi') BETWEEN now() AND now() + (p_hours_ahead || ' hours')::interval
    ) rows
  ), '[]'::jsonb);
END;
$$;
REVOKE ALL ON FUNCTION fleet_departure_readiness(uuid, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION fleet_departure_readiness(uuid, integer) TO authenticated;
