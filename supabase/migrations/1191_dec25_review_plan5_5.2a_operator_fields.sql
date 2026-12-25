-- Plan 5, item 5.2: "Trip cards that show the operator" (R7), part A.
-- Review: "Cards show the driver's name and a van emoji... Show
-- operator name, plate, class, a photo, departure and arrival, seats
-- left." The travel/go-home results (TravelResultsPanel.tsx) show the
-- vehicle owner's own personal name with no fleet-name fallback, no
-- logo, no plate on routes, and no arrival time — buses/page.tsx
-- already resolves a fleet's registered name/logo over the owner's
-- personal name via its own client-side resolveService() helper, but
-- these two RPCs never expose the fields needed to do the same here.
-- Adding vehicle_number (plate) and route_duration_min (for an
-- arrival estimate) to routes_to_destination, and a server-side
-- operator name/logo resolution (fleet name/logo, falling back to the
-- vehicle's own name/logo) to both routes_to_destination and
-- browse_open_trip_offers.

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
      'service_name', COALESCE(f.name, v.owner_name), 'service_logo_url', COALESCE(f.logo_url, v.logo_url),
      'departure_time', r.departure_time, 'return_departure_time', r.return_departure_time, 'is_two_way', r.is_two_way,
      'classification', r.classification, 'is_monthly_fixed', r.is_monthly_fixed, 'is_sleeper', v.is_sleeper,
      'total_seats', coalesce(r.seat_override, v.total_seats),
      'seats_available', route_seats_available(r.id, v_date)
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

CREATE OR REPLACE FUNCTION public.browse_open_trip_offers(p_city_key text, p_travel_date date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', o.id, 'vehicle_id', o.vehicle_id, 'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type, 'vehicle_number', v.vehicle_number,
    'service_name', COALESCE(f.name, v.owner_name), 'service_logo_url', COALESCE(f.logo_url, v.logo_url),
    'avg_rating', (SELECT round(avg(r.stars)::numeric, 1) FROM ratings r WHERE r.target_party_type = 'vehicle' AND r.target_party_id = v.id),
    'origin', o.origin, 'origin_ur', o.origin_ur, 'destination', o.destination, 'destination_ur', o.destination_ur,
    'classification', o.classification, 'travel_date', o.travel_date, 'departure_time_estimate', o.departure_time_estimate,
    'seats_available', o.seats_available, 'listed_fare_per_seat_pkr', o.listed_fare_per_seat_pkr, 'trip_type', o.trip_type,
    'source', CASE WHEN aqe.id IS NOT NULL THEN 'adda' ELSE 'shared' END,
    'adda_name', a.name, 'adda_name_ur', a.name_ur, 'queue_position', aqe.position
  ) ORDER BY o.travel_date ASC, o.departure_time_estimate ASC NULLS LAST), '[]'::jsonb)
  FROM vehicle_trip_offers o
  JOIN vehicles v ON v.id = o.vehicle_id
  LEFT JOIN fleets f ON f.id = v.fleet_id
  LEFT JOIN adda_queue_entries aqe ON aqe.trip_offer_id = o.id AND aqe.status IN ('waiting', 'current')
  LEFT JOIN addas a ON a.id = aqe.adda_id
  WHERE o.status = 'open' AND o.seats_available > 0
    AND o.travel_date = COALESCE(p_travel_date, o.travel_date)
    AND o.travel_date >= (now() AT TIME ZONE 'Asia/Karachi')::date
    AND lower(trim(o.destination)) = lower(trim(p_city_key));
$function$
;
