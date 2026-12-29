-- Dec 29 live retest, item 2.1 (second half -- the Urdu wording half
-- is in 1355, alongside enforce_fleet_company_profile_before_booking,
-- the same function this reads): "hide or disable سیٹ بک کریں on cards
-- and the counter list for a fleet without a confirmed main help
-- number" -- today a rider/staff only learns this AFTER tapping Book
-- and hitting the trigger's own exception. A real, cheap read-only
-- check so the UI can know before the tap, not just show a nicer
-- error after it.
--
-- Mirrors enforce_fleet_company_profile_before_booking's own check
-- exactly (same fleet_id-is-null exemption for a standalone owner-
-- driver, same "is_main and confirmed" test) -- a route the trigger
-- would actually block, and nothing else.
--
-- Read-only check, once applied:
--   select route_sale_blocked_by_company_profile(id) from vehicle_routes
--   where id in (select vr.id from vehicle_routes vr join vehicles v on v.id = vr.vehicle_id
--     join fleet_help_numbers hn on hn.fleet_id = v.fleet_id and hn.is_main where not hn.confirmed limit 3);
CREATE OR REPLACE FUNCTION public.route_sale_blocked_by_company_profile(p_route_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
AS $function$
  SELECT v.fleet_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM fleet_help_numbers WHERE fleet_id = v.fleet_id AND is_main AND confirmed)
  FROM vehicle_routes vr JOIN vehicles v ON v.id = vr.vehicle_id WHERE vr.id = p_route_id;
$function$;
REVOKE ALL ON FUNCTION public.route_sale_blocked_by_company_profile(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.route_sale_blocked_by_company_profile(uuid) TO authenticated, anon;
