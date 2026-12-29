-- Dec 29 live retest, item 2.1 fix-up: route_sale_blocked_by_company_
-- profile (1357) was written as plain LANGUAGE sql STABLE, no
-- SECURITY DEFINER -- unlike every sibling helper in this same retest
-- batch (effective_route_co_driver, route_day_has_rest_violation,
-- fleet_route_roster, etc.), all of which are SECURITY DEFINER.
--
-- Caught via a real anon-role call against production: anon can see
-- vehicle_routes (3/3 QA routes visible) but cannot see vehicles at
-- all (0/1 visible) under RLS, so the function's own
-- "vehicle_routes vr JOIN vehicles v" finds zero rows for anon and
-- silently returns NULL instead of true/false -- !!null is false in
-- the frontend, so the gate did nothing for every logged-out rider,
-- exactly the audience 1357's own anon grant was for.
--
-- Fix: SECURITY DEFINER + SET search_path TO 'public', same
-- convention as every sibling function. Still returns only a boolean
-- -- no row/column from vehicles or fleet_help_numbers is exposed,
-- so this doesn't widen what anon can actually read.
--
-- Read-only check, once applied (run as anon and as a signed-in
-- rider -- both must return a real true/false, not NULL):
--   select route_sale_blocked_by_company_profile(id) from vehicle_routes
--   where id in (select vr.id from vehicle_routes vr join vehicles v on v.id = vr.vehicle_id
--     join fleet_help_numbers hn on hn.fleet_id = v.fleet_id and hn.is_main where not hn.confirmed limit 3);
CREATE OR REPLACE FUNCTION public.route_sale_blocked_by_company_profile(p_route_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT v.fleet_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM fleet_help_numbers WHERE fleet_id = v.fleet_id AND is_main AND confirmed)
  FROM vehicle_routes vr JOIN vehicles v ON v.id = vr.vehicle_id WHERE vr.id = p_route_id;
$function$;
REVOKE ALL ON FUNCTION public.route_sale_blocked_by_company_profile(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.route_sale_blocked_by_company_profile(uuid) TO authenticated, anon;
