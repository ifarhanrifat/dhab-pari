-- Found while testing Part A (car route-sharing fixes, Dec 30 order):
-- place_trip_offer (and create_vehicle_route_self, both of which call
-- assert_no_trip_conflict) failed on EVERY call with "column window_end
-- does not exist" -- confirmed live. Root cause: migration 1163
-- renamed route_busy_window's own return columns from
-- (window_start, window_end) to (window_start_min, window_end_min),
-- AND changed their type from time to numeric (minutes-from-midnight,
-- no 24h wraparound, so it can run past 1440 for an overnight route) --
-- but assert_no_trip_conflict (828, never touched since) still selects
-- the old column name into `time`-typed locals. Same stale-base
-- regression class already found several times this session
-- (route_departure_chalan, my_fleet_staff, my_fleet_staff_context's
-- own schedule_unlocked gap) -- this one just wasn't caught until an
-- actual place_trip_offer call was attempted, since nothing else in
-- the whole app calls assert_no_trip_conflict and SQL doesn't catch a
-- wrong column/type reference inside a plpgsql function body until it
-- actually runs.
--
-- Rewritten to work entirely in minutes-from-midnight (matching
-- route_busy_window's own real shape) for the overlap comparison,
-- converting back to a time string only for the exception message —
-- same conversion shown, via plain interval arithmetic rather than a
-- cast that would re-wrap a cross-midnight value incorrectly.
CREATE OR REPLACE FUNCTION assert_no_trip_conflict(p_vehicle_id uuid, p_travel_date date, p_departure_time time)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  r record; v_dow int := extract(dow FROM p_travel_date)::int;
  v_new_start numeric; v_new_end numeric; v_existing_start numeric; v_existing_end numeric;
BEGIN
  IF p_departure_time IS NULL THEN RETURN; END IF;
  v_new_start := extract(hour FROM p_departure_time) * 60 + extract(minute FROM p_departure_time);
  SELECT window_end_min INTO v_new_end FROM route_busy_window(p_departure_time, NULL, NULL);

  FOR r IN
    SELECT origin, destination, departure_time, return_departure_time, route_duration_min FROM vehicle_routes
    WHERE vehicle_id = p_vehicle_id AND is_active = true AND departure_time IS NOT NULL AND v_dow = ANY(days_of_week)
  LOOP
    v_existing_start := extract(hour FROM r.departure_time) * 60 + extract(minute FROM r.departure_time);
    SELECT window_end_min INTO v_existing_end FROM route_busy_window(r.departure_time, r.return_departure_time, r.route_duration_min);
    IF v_new_start < v_existing_end AND v_existing_start < v_new_end THEN
      RAISE EXCEPTION 'This vehicle already has a fixed route (% → %) running %–% that day — pick a time entirely outside that window.',
        r.origin, r.destination, to_char(r.departure_time, 'HH24:MI'),
        to_char(time '00:00' + ((v_existing_end::int % 1440) || ' minutes')::interval, 'HH24:MI')
        USING ERRCODE = 'P0001';
    END IF;
  END LOOP;
END;
$$;
