-- Round 6 live check, item 6 (data bugs): "QA-COA-03 shows Sun/Tue/
-- Thu/Sat only, no times, no return days" on the terminal schedule
-- page. Confirmed live: QA-COA-03's route IS two-way (return
-- departure 15:00, return_days_of_week Mon/Wed/Fri) and its Peshawar/
-- Karachi terminals ARE linked via real route_stops rows (918) -- but
-- those rows' own arrival_time/departure_time columns are both NULL
-- (nothing records a per-stop return time at all), so branch 1 below
-- showed nothing for them. The two synthetic-fallback branches (2/3)
-- already carry vr.departure_time/return_departure_time, but only
-- ever fire when NO route_stops row exists for that counter -- the
-- exact opposite of this route's real, linked state, so they never
-- applied either. Also a second, narrower bug in branch 3 itself:
-- it already surfaced return_departure_time for the destination
-- terminal, but paired it with the OUTBOUND days_of_week every time,
-- which would have shown the return's own time against the wrong
-- days even once reached.
--
-- Fixed: branch 1 now falls back to vr.departure_time for the route's
-- own origin stop (stop_order = 0, 848's sentinel) and to
-- vr.return_departure_time for the destination stop (stop_order =
-- 1000000, 848's sentinel) on a two-way route when the route_stops
-- row itself has no recorded time -- and both branches 1 and 3 now
-- pick return_days_of_week instead of days_of_week for that same
-- destination/return row. A genuine intermediate waypoint's own
-- recorded time (if any) is left untouched either way.
--
-- NOT fixed (deliberately out of scope, same reasoning as item 3's
-- departures-board split): true per-leg arrival times at intermediate
-- stops. route_stops has no return_arrival_time/return_departure_time
-- columns at all -- there is no per-stop return schedule model to
-- read from, only the route's own two overall return fields. Adding
-- that schema is a larger change than this round's fix list calls for.
CREATE OR REPLACE FUNCTION public.fleet_terminal_schedule(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT (EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id())) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(row ORDER BY terminal_city, terminal_name, sort_time) FROM (
      SELECT jsonb_build_object(
        'stop_id', rs.id, 'counter_id', rs.counter_id, 'terminal_city', fc.city, 'terminal_name', fc.name,
        'terminal_city_ur', fc.city_ur, 'terminal_name_ur', fc.name_ur,
        'arrival_time', rs.arrival_time,
        'departure_time', COALESCE(rs.departure_time,
          CASE WHEN rs.stop_order = 0 THEN vr.departure_time
               WHEN rs.stop_order = 1000000 AND vr.is_two_way THEN vr.return_departure_time
          END),
        'stop_order', rs.stop_order,
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'origin_ur', vr.origin_ur, 'destination_ur', vr.destination_ur,
        'is_two_way', vr.is_two_way,
        'days_of_week', CASE WHEN rs.stop_order = 1000000 AND vr.is_two_way THEN vr.return_days_of_week ELSE vr.days_of_week END,
        'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type
      ) AS row, fc.city AS terminal_city, fc.name AS terminal_name, COALESCE(rs.arrival_time, rs.departure_time, '00:00'::time) AS sort_time
      FROM route_stops rs
      JOIN fleet_counters fc ON fc.id = rs.counter_id
      JOIN vehicle_routes vr ON vr.id = rs.route_id
      JOIN vehicles v ON v.id = vr.vehicle_id
      WHERE v.fleet_id = p_fleet_id AND vr.is_active AND v.is_active

      UNION ALL

      SELECT jsonb_build_object(
        'stop_id', 'origin-' || vr.id, 'counter_id', fc.id, 'terminal_city', fc.city, 'terminal_name', fc.name,
        'terminal_city_ur', fc.city_ur, 'terminal_name_ur', fc.name_ur,
        'arrival_time', NULL, 'departure_time', vr.departure_time, 'stop_order', -1,
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'origin_ur', vr.origin_ur, 'destination_ur', vr.destination_ur,
        'is_two_way', vr.is_two_way,
        'days_of_week', vr.days_of_week, 'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type
      ) AS row, fc.city AS terminal_city, fc.name AS terminal_name, COALESCE(vr.departure_time, '00:00'::time) AS sort_time
      FROM vehicle_routes vr
      JOIN vehicles v ON v.id = vr.vehicle_id
      JOIN fleet_counters fc ON fc.fleet_id = v.fleet_id AND lower(fc.city) = lower(vr.origin)
      WHERE v.fleet_id = p_fleet_id AND vr.is_active AND v.is_active
        AND NOT EXISTS (SELECT 1 FROM route_stops rs2 WHERE rs2.route_id = vr.id AND rs2.counter_id = fc.id)
        AND (SELECT count(*) FROM fleet_counters fc3 WHERE fc3.fleet_id = v.fleet_id AND lower(fc3.city) = lower(vr.origin)) = 1

      UNION ALL

      SELECT jsonb_build_object(
        'stop_id', 'dest-' || vr.id, 'counter_id', fc.id, 'terminal_city', fc.city, 'terminal_name', fc.name,
        'terminal_city_ur', fc.city_ur, 'terminal_name_ur', fc.name_ur,
        'arrival_time', CASE WHEN NOT vr.is_two_way THEN vr.departure_time ELSE NULL END,
        'departure_time', CASE WHEN vr.is_two_way THEN vr.return_departure_time ELSE NULL END, 'stop_order', 1000001,
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'origin_ur', vr.origin_ur, 'destination_ur', vr.destination_ur,
        'is_two_way', vr.is_two_way,
        'days_of_week', CASE WHEN vr.is_two_way THEN vr.return_days_of_week ELSE vr.days_of_week END,
        'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type
      ) AS row, fc.city AS terminal_city, fc.name AS terminal_name, COALESCE(vr.return_departure_time, vr.departure_time, '00:00'::time) AS sort_time
      FROM vehicle_routes vr
      JOIN vehicles v ON v.id = vr.vehicle_id
      JOIN fleet_counters fc ON fc.fleet_id = v.fleet_id AND lower(fc.city) = lower(vr.destination)
      WHERE v.fleet_id = p_fleet_id AND vr.is_active AND v.is_active
        AND NOT EXISTS (SELECT 1 FROM route_stops rs2 WHERE rs2.route_id = vr.id AND rs2.counter_id = fc.id)
        AND (SELECT count(*) FROM fleet_counters fc3 WHERE fc3.fleet_id = v.fleet_id AND lower(fc3.city) = lower(vr.destination)) = 1
    ) sub
  ), '[]'::jsonb);
END;
$function$;
