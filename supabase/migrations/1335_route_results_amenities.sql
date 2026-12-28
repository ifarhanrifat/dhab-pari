-- D3.2, Dec 28 design order: trip cards (R-2) are missing amenities
-- entirely -- routes_to_destination's own JSON object never included
-- any. Part I of this same overnight order (see RouteDetailPanel.tsx's
-- own comment near its amenities block) already moved amenities off
-- vehicle_routes.amenities and onto the vehicle's own has_ac/has_wifi/
-- has_charging/has_toilet fields ("a fact about the physical bus, not
-- any one route it runs") -- this follows that same, already-settled
-- convention rather than reviving the deprecated route-level array.
-- True-latest body copied verbatim from 1250 (L11), with only the four
-- new fields added.
CREATE OR REPLACE FUNCTION public.routes_to_destination(p_city_name text, p_travel_date date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_date date := COALESCE(p_travel_date, (now() AT TIME ZONE 'Asia/Karachi')::date); v_dow int;
BEGIN
  v_dow := extract(dow FROM v_date)::int;
  RETURN (
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'id', r.id, 'origin', r.origin, 'origin_ur', r.origin_ur, 'destination', r.destination, 'destination_ur', r.destination_ur,
      'fare_per_seat_pkr', COALESCE(route_headline_fare_per_seat(r), r.fare_per_seat_pkr), 'vehicle_id', r.vehicle_id, 'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type,
      'vehicle_number', v.vehicle_number, 'route_duration_min', r.route_duration_min,
      'service_name', COALESCE(f.name, v.vehicle_number, v.owner_name), 'service_name_ur', f.name_ur, 'service_logo_url', COALESCE(f.logo_url, v.logo_url),
      'departure_time', r.departure_time, 'return_departure_time', r.return_departure_time, 'is_two_way', r.is_two_way,
      'classification', r.classification, 'is_monthly_fixed', r.is_monthly_fixed, 'is_sleeper', v.is_sleeper,
      'total_seats', coalesce(r.seat_override, v.total_seats),
      'seats_available', route_seats_available(r.id, v_date),
      'has_ac', v.has_ac, 'has_wifi', v.has_wifi, 'has_charging', v.has_charging, 'has_toilet', v.has_toilet
    ) ORDER BY r.departure_time ASC NULLS LAST), '[]'::jsonb)
    FROM vehicle_routes r
    JOIN vehicles v ON v.id = r.vehicle_id
    LEFT JOIN fleets f ON f.id = v.fleet_id
    WHERE r.is_active = true AND r.destination ILIKE '%' || p_city_name || '%'
      AND v_dow = ANY(r.days_of_week)
  );
END;
$function$
;
