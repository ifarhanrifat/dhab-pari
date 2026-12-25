-- Real bug found via a live terminal-staff QA pass: Terminal Schedule
-- showed "Multan -> Lahore" for QA-922-TEST, a vehicle that was
-- deactivated (is_active = false). fleet_terminal_schedule only ever
-- checked the ROUTE's own is_active flag, never the vehicle's — a
-- retired vehicle's still-active route kept appearing on every
-- terminal it passed through.

create or replace function public.fleet_terminal_schedule(p_fleet_id uuid)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
BEGIN
  IF NOT (EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id())) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(row ORDER BY terminal_city, terminal_name, sort_time) FROM (
      SELECT jsonb_build_object(
        'stop_id', rs.id, 'counter_id', rs.counter_id, 'terminal_city', fc.city, 'terminal_name', fc.name,
        'arrival_time', rs.arrival_time, 'departure_time', rs.departure_time, 'stop_order', rs.stop_order,
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'is_two_way', vr.is_two_way,
        'days_of_week', vr.days_of_week, 'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type
      ) AS row, fc.city AS terminal_city, fc.name AS terminal_name, COALESCE(rs.arrival_time, rs.departure_time, '00:00'::time) AS sort_time
      FROM route_stops rs
      JOIN fleet_counters fc ON fc.id = rs.counter_id
      JOIN vehicle_routes vr ON vr.id = rs.route_id
      JOIN vehicles v ON v.id = vr.vehicle_id
      WHERE v.fleet_id = p_fleet_id AND vr.is_active AND v.is_active

      UNION ALL

      SELECT jsonb_build_object(
        'stop_id', 'origin-' || vr.id, 'counter_id', fc.id, 'terminal_city', fc.city, 'terminal_name', fc.name,
        'arrival_time', NULL, 'departure_time', vr.departure_time, 'stop_order', -1,
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'is_two_way', vr.is_two_way,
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
        'arrival_time', CASE WHEN NOT vr.is_two_way THEN vr.departure_time ELSE NULL END,
        'departure_time', CASE WHEN vr.is_two_way THEN vr.return_departure_time ELSE NULL END, 'stop_order', 1000001,
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'is_two_way', vr.is_two_way,
        'days_of_week', vr.days_of_week, 'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type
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
