-- Dec 29 second live retest, item 1: a real-looking booking landed on
-- QA-BUS-01 because the QA fleet (owning_portal_user_id =
-- qafleetowner2026) shows up in every public/rider-facing route
-- surface exactly like a real fleet. There was no concept of a
-- "test"/hidden fleet at all.
--
-- Fix: fleets.is_test, defaulting false (every real fleet unaffected).
-- A new SECURITY DEFINER helper, fleet_hidden_from_public(fleet_id),
-- returns true only when the fleet is_test AND the caller is not a
-- platform admin and not a member of that fleet (owner, fleet_staff,
-- or one of its vehicles' driver) -- so QA accounts and admins keep
-- seeing QA routes exactly as before, everyone else does not.
--
-- Applied to:
--  * vehicle_routes' two public/authenticated SELECT RLS policies
--    (covers /transport and /marketplace/buses, which both query
--    vehicle_routes directly via PostgREST and rely on RLS)
--  * routes_to_destination and browse_open_trip_offers, both
--    SECURITY DEFINER and therefore not subject to the RLS change
--    above (same class of gap fixed for route_sale_blocked_by_company_
--    profile in 1360, just the other direction: this function bypasses
--    RLS rather than being blocked by it)
--
-- Left untouched: nearby_tehsil_rides (cross-tenant sharing only,
-- already excludes same-tenant fleets by its own v.tenant_id !=
-- v_my_tenant_id check -- QA fleet has no cross-tenant share agreement
-- so was never reachable through it).
--
-- Check query, once applied (run as anon and as QA fleet owner --
-- first must be empty, second must include it):
--   select count(*) from vehicle_routes where vehicle_id in
--     (select id from vehicles where fleet_id = '0ad2186e-6cd6-4369-81f2-74bda2d30558');

ALTER TABLE fleets ADD COLUMN IF NOT EXISTS is_test boolean NOT NULL DEFAULT false;

UPDATE fleets SET is_test = true WHERE id = '0ad2186e-6cd6-4369-81f2-74bda2d30558';

CREATE OR REPLACE FUNCTION public.fleet_hidden_from_public(p_fleet_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT EXISTS (SELECT 1 FROM fleets WHERE id = p_fleet_id AND is_test)
    AND NOT is_platform_admin()
    AND NOT EXISTS (SELECT 1 FROM fleets WHERE id = p_fleet_id AND owning_portal_user_id = current_portal_user_id())
    AND NOT EXISTS (SELECT 1 FROM fleet_staff WHERE fleet_id = p_fleet_id AND portal_user_id = current_portal_user_id())
    AND NOT EXISTS (SELECT 1 FROM vehicles WHERE fleet_id = p_fleet_id AND portal_user_id = current_portal_user_id());
$function$;

REVOKE ALL ON FUNCTION public.fleet_hidden_from_public(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.fleet_hidden_from_public(uuid) TO authenticated, anon;

CREATE OR REPLACE FUNCTION public.vehicle_hidden_from_public(p_vehicle_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT COALESCE((SELECT fleet_hidden_from_public(fleet_id) FROM vehicles WHERE id = p_vehicle_id), false);
$function$;

REVOKE ALL ON FUNCTION public.vehicle_hidden_from_public(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.vehicle_hidden_from_public(uuid) TO authenticated, anon;

ALTER POLICY public_read_vehicle_routes ON vehicle_routes
  USING ((tenant_id = COALESCE(request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)) AND NOT vehicle_hidden_from_public(vehicle_id));

ALTER POLICY vehicle_routes_authenticated_read ON vehicle_routes
  USING (tenant_id = my_tenant_id() AND NOT vehicle_hidden_from_public(vehicle_id));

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
      AND NOT fleet_hidden_from_public(v.fleet_id)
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
    'service_name', COALESCE(f.name, v.vehicle_number, v.owner_name), 'service_name_ur', f.name_ur, 'service_logo_url', COALESCE(f.logo_url, v.logo_url),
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
    AND lower(trim(o.destination)) = lower(trim(p_city_key))
    AND NOT fleet_hidden_from_public(v.fleet_id);
$function$
;
