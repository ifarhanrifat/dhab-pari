-- Dec 24 review, Plan 2 (broken flows), item 2.2: ticket, trip cards,
-- the offers page and the admin route card all showed a route's raw
-- fare_per_seat_pkr column (4,200 on a real Peshawar->Karachi route) --
-- for fare_mode IN ('terminal_zone','stop_pair') that column is a stale
-- leftover never read by an actual booking (place_ride_booking/
-- record_manual_booking both go through route_fare_quote or an inline
-- equivalent instead) and, on the admin route-edit form, gets silently
-- overwritten with total_fare_pkr/seats on every save regardless of
-- fare_mode. The real, authoritative end-to-end fare for this route is
-- 3,800 -- already what booking/driver-alert/staff-list show, since
-- those are real locked-in amounts, not a raw-column display.
--
-- Item 6 of the Dec 24 fix list (commit 9ddd3717) already fixed this
-- exact gap for the staff counter-booking form's own suggested-fare
-- calculation (bookings/page.tsx's zoneQuoteFare) -- not touched again
-- here. This migration covers the other 4 screens the review named,
-- via one new computed-field function any PostgREST select can pull in
-- by name, instead of four separate ad hoc fare computations.
CREATE OR REPLACE FUNCTION public.route_headline_fare_per_seat(r vehicle_routes)
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE v_first uuid; v_last uuid; v_quote jsonb;
BEGIN
  -- flex has no single settled per-seat number before seats actually
  -- fill -- its raw fare_per_seat_pkr column IS the right thing to
  -- show here (the admin form keeps it as a genuine total_fare_pkr/
  -- seats "if full" estimate for this mode specifically, unlike
  -- terminal_zone/stop_pair where that same save-time formula is
  -- simply wrong).
  IF r.fare_mode = 'flex' THEN RETURN r.fare_per_seat_pkr; END IF;

  SELECT id INTO v_first FROM route_stops WHERE route_id = r.id ORDER BY stop_order ASC LIMIT 1;
  SELECT id INTO v_last FROM route_stops WHERE route_id = r.id ORDER BY stop_order DESC LIMIT 1;
  IF v_first IS NULL OR v_last IS NULL OR v_first = v_last THEN RETURN r.fare_per_seat_pkr; END IF;

  BEGIN
    v_quote := route_fare_quote(r.id, v_first, v_last, 1, false);
    RETURN (v_quote->>'fare_per_seat_pkr')::numeric;
  EXCEPTION WHEN OTHERS THEN
    RETURN r.fare_per_seat_pkr;
  END;
END;
$function$;

-- nearby_tehsil_rides' own "route" branch (cross-tenant nearby listing,
-- consumed by buses/page.tsx) has the identical bug -- its "trip"
-- branch (vehicle_trip_offers.listed_fare_per_seat_pkr) is a genuinely
-- separate, already-correct one-off-listing fare and is untouched.
CREATE OR REPLACE FUNCTION public.nearby_tehsil_rides()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_my_tenant_id uuid := my_tenant_id();
  v_tehsil_id uuid;
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
BEGIN
  IF v_my_tenant_id IS NULL THEN RETURN '[]'::jsonb; END IF;
  SELECT tehsil_id INTO v_tehsil_id FROM tenants WHERE id = v_my_tenant_id;
  IF v_tehsil_id IS NULL THEN RETURN '[]'::jsonb; END IF;

  RETURN (
    SELECT COALESCE(jsonb_agg(merged.row), '[]'::jsonb) FROM (
      SELECT jsonb_build_object(
        'kind', 'route', 'id', r.id, 'origin', r.origin, 'origin_ur', r.origin_ur,
        'destination', r.destination, 'destination_ur', r.destination_ur,
        'fare_per_seat_pkr', COALESCE(route_headline_fare_per_seat(r), r.fare_per_seat_pkr), 'departure_time', r.departure_time,
        'return_departure_time', r.return_departure_time, 'days_of_week', r.days_of_week,
        'is_two_way', r.is_two_way, 'distance_km', r.distance_km, 'route_duration_min', r.route_duration_min,
        'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type, 'model', v.model, 'color', v.color,
        'total_seats', v.total_seats, 'has_ac', v.has_ac, 'vehicle_number', v.vehicle_number,
        'fleet_name', f.name, 'logo_url', COALESCE(f.logo_url, v.logo_url),
        'source_tenant_id', v.tenant_id, 'source_tenant_name', t.name
      ) AS row
      FROM vehicle_routes r
      JOIN vehicles v ON v.id = r.vehicle_id
      JOIN tenants t ON t.id = v.tenant_id
      LEFT JOIN fleets f ON f.id = v.fleet_id
      WHERE r.is_active AND NOT r.is_monthly_fixed AND v.tenant_id != v_my_tenant_id
        AND t.tehsil_id = v_tehsil_id
        AND has_share_agreement(v.tenant_id, v_my_tenant_id, 'route')

      UNION ALL

      SELECT jsonb_build_object(
        'kind', 'trip', 'id', o.id, 'origin', o.origin, 'origin_ur', o.origin_ur,
        'destination', o.destination, 'destination_ur', o.destination_ur,
        'fare_per_seat_pkr', o.listed_fare_per_seat_pkr, 'travel_date', o.travel_date,
        'departure_time_estimate', o.departure_time_estimate, 'seats_available', o.seats_available,
        'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type, 'model', v.model, 'color', v.color,
        'total_seats', v.total_seats, 'has_ac', v.has_ac, 'vehicle_number', v.vehicle_number,
        'fleet_name', f.name, 'logo_url', COALESCE(f.logo_url, v.logo_url),
        'source_tenant_id', v.tenant_id, 'source_tenant_name', t.name
      ) AS row
      FROM vehicle_trip_offers o
      JOIN vehicles v ON v.id = o.vehicle_id
      JOIN tenants t ON t.id = v.tenant_id
      LEFT JOIN fleets f ON f.id = v.fleet_id
      WHERE o.status = 'open' AND o.travel_date >= v_today AND v.tenant_id != v_my_tenant_id
        AND t.tehsil_id = v_tehsil_id
        AND has_share_agreement(v.tenant_id, v_my_tenant_id, 'trip_share')
    ) merged
  );
END;
$function$;

-- routes_to_destination backs TravelResultsPanel's own trip cards
-- directly -- fixing it here is the whole fix for that screen.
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
      'departure_time', r.departure_time, 'return_departure_time', r.return_departure_time, 'is_two_way', r.is_two_way,
      'classification', r.classification, 'is_monthly_fixed', r.is_monthly_fixed, 'is_sleeper', v.is_sleeper,
      'total_seats', coalesce(r.seat_override, v.total_seats),
      'seats_available', route_seats_available(r.id, v_date)
    ) ORDER BY r.departure_time ASC NULLS LAST), '[]'::jsonb)
    FROM vehicle_routes r
    JOIN vehicles v ON v.id = r.vehicle_id
    WHERE r.is_active = true AND r.destination ILIKE '%' || p_city_name || '%'
      AND v_dow = ANY(r.days_of_week)
  );
END;
$function$;
