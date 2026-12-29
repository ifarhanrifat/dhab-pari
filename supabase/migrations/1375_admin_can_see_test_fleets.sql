-- Dec 29, relayed via another Claude session: "every bus company on the
-- site right now is a test company... the bus page shows nothing to
-- anyone except the QA test riders, and that includes your own
-- account." fleet_hidden_from_public (1365, true-latest) already lets
-- is_platform_admin() through -- a cross-tenant super-admin role this
-- app's own tenant admins have never been rows in (confirmed live:
-- platform_admins is empty for every real admin_users account,
-- riz.official355@gmail.com included). So the site owner's own admin
-- login was treated exactly like a stranger.
--
-- Fix: a new is_tenant_admin() -- any active admin_users row at all,
-- not filtered by role, since which exact role a given admin login
-- carries (super_admin/admin/water_accountant/...) is incidental here;
-- the thing that matters is "this is one of our own back-office
-- accounts," which admin_users already is. Confirmed live:
-- riz.official355@gmail.com is an active admin_users row (role
-- water_accountant, tenant bf9e4815-4104-472a-ab32-114171b7e34d --
-- the same tenant the QA fleet's own routes carry), so this covers his
-- real login without needing to know which specific role he signs in
-- with. Signed-out visitors and ordinary riders have no admin_users
-- row at all (auth.uid() either null or a portal_users-only account),
-- so they are completely unaffected -- same as the existing
-- is_platform_admin()/owner/staff/qa_otp_allowlist bypasses already
-- are for them.
--
-- Also threads fleets.is_test through routes_to_destination and
-- browse_open_trip_offers as a plain `is_test` boolean so the two
-- admin-visible surfaces can badge it -- previously is_test existed
-- only in the fleets table itself, never reached either RPC's jsonb.
--
-- Check query, once applied:
--   set local role authenticated;
--   set local request.jwt.claims = '{"sub":"<riz.official355 auth_user_id>","role":"authenticated"}';
--   select fleet_hidden_from_public('0ad2186e-6cd6-4369-81f2-74bda2d30558'); -- expect false now
--   -- as anon / a real rider: still expect true (unchanged).

CREATE OR REPLACE FUNCTION public.is_tenant_admin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT EXISTS (SELECT 1 FROM admin_users WHERE auth_user_id = auth.uid() AND is_active = true);
$function$;

REVOKE ALL ON FUNCTION public.is_tenant_admin() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_tenant_admin() TO authenticated, anon;

CREATE OR REPLACE FUNCTION public.fleet_hidden_from_public(p_fleet_id uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT EXISTS (SELECT 1 FROM fleets WHERE id = p_fleet_id AND is_test)
    AND NOT is_platform_admin()
    AND NOT is_tenant_admin()
    AND NOT EXISTS (SELECT 1 FROM fleets WHERE id = p_fleet_id AND owning_portal_user_id = current_portal_user_id())
    AND NOT EXISTS (SELECT 1 FROM fleet_staff WHERE fleet_id = p_fleet_id AND portal_user_id = current_portal_user_id())
    AND NOT EXISTS (SELECT 1 FROM vehicles WHERE fleet_id = p_fleet_id AND portal_user_id = current_portal_user_id())
    AND NOT EXISTS (SELECT 1 FROM qa_otp_allowlist WHERE account_type = 'portal_user' AND account_id = current_portal_user_id());
$function$;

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
      'has_ac', v.has_ac, 'has_wifi', v.has_wifi, 'has_charging', v.has_charging, 'has_toilet', v.has_toilet,
      'is_test', COALESCE(f.is_test, false)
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
    'adda_name', a.name, 'adda_name_ur', a.name_ur, 'queue_position', aqe.position,
    'is_test', COALESCE(f.is_test, false)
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
