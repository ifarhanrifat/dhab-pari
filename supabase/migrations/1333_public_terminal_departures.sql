-- D3.11, Dec 28 design order: the terminal page (R-11) needs an
-- "today's departures" list (time, destination, seats left, book) --
-- currently this page (public_terminal_detail, 1279) only shows the
-- terminal's own static address/phone/hours, no departures at all.
-- route_origin_counter_id (928) establishes the real association this
-- reuses: a route's "origin" counter is its first stop (stop_order
-- ASC); for a two-way route, its LAST stop is the return leg's own
-- departure counter, with the direction swapped (destination becomes
-- the outbound's origin). seats_available comes from
-- route_seats_available(), the same authoritative count
-- routes_to_destination() (1250) already uses for public search --
-- not reimplemented here, to avoid a second, divergent seat-count path.
CREATE OR REPLACE FUNCTION public_terminal_departures(p_counter_id uuid, p_travel_date date DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_date date := COALESCE(p_travel_date, (now() AT TIME ZONE 'Asia/Karachi')::date); v_dow int;
BEGIN
  v_dow := extract(dow FROM v_date)::int;
  RETURN (
    WITH origin_stop AS (
      SELECT DISTINCT ON (route_id) route_id, counter_id, stop_order
      FROM route_stops ORDER BY route_id, stop_order ASC
    ),
    last_stop AS (
      SELECT DISTINCT ON (route_id) route_id, counter_id, stop_order
      FROM route_stops ORDER BY route_id, stop_order DESC
    ),
    candidates AS (
      SELECT r.id AS route_id, 'outbound'::varchar AS direction, r.departure_time AS time,
        r.destination AS dest, r.destination_ur AS dest_ur
      FROM vehicle_routes r JOIN origin_stop os ON os.route_id = r.id
      WHERE os.counter_id = p_counter_id
      UNION ALL
      SELECT r.id AS route_id, 'return'::varchar AS direction, r.return_departure_time AS time,
        r.origin AS dest, r.origin_ur AS dest_ur
      FROM vehicle_routes r JOIN last_stop ls ON ls.route_id = r.id
      WHERE ls.counter_id = p_counter_id AND r.is_two_way
    )
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'route_id', c.route_id, 'direction', c.direction, 'time', c.time,
      'destination', c.dest, 'destination_ur', c.dest_ur,
      'seats_available', route_seats_available(c.route_id, v_date)
    ) ORDER BY c.time ASC NULLS LAST), '[]'::jsonb)
    FROM candidates c
    JOIN vehicle_routes r ON r.id = c.route_id
    WHERE r.is_active = true AND v_dow = ANY(r.days_of_week) AND c.time IS NOT NULL
  );
END;
$$;
GRANT EXECUTE ON FUNCTION public_terminal_departures(uuid, date) TO anon, authenticated;
