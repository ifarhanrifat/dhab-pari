-- Dec 29 second live retest, item 4: route_sale_blocked_by_company_
-- profile (1357/1360) only ever ran inside the route detail panel --
-- a rider or counter staffer could tap "Book" from the bus list cards,
-- /transport cards, or fill out the whole manual counter-sale form
-- before ever hitting the block. The underlying INSERT trigger
-- (enforce_fleet_company_profile_before_booking) was always the real
-- authority either way, so this is a discoverability fix, not a
-- security one: show the same block earlier, on the list itself.
--
-- New bulk variant so a list of N routes costs one round trip, not N
-- -- same shape convention as public_route_companies/fleet_public_
-- trip_card_info, which these same two public lists already use for
-- exactly this reason.
--
-- Check query, once applied:
--   select * from route_sale_blocked_by_company_profile_bulk(
--     ARRAY['e3a42546-0b37-4944-b200-ea798cf0267c','6ffbb14e-ff87-4087-b9ad-d97928c3a8a4']::uuid[]);

CREATE OR REPLACE FUNCTION public.route_sale_blocked_by_company_profile_bulk(p_route_ids uuid[])
 RETURNS TABLE(route_id uuid, blocked boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT vr.id, v.fleet_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM fleet_help_numbers WHERE fleet_id = v.fleet_id AND is_main AND confirmed)
  FROM vehicle_routes vr JOIN vehicles v ON v.id = vr.vehicle_id
  WHERE vr.id = ANY(p_route_ids);
$function$;

REVOKE ALL ON FUNCTION public.route_sale_blocked_by_company_profile_bulk(uuid[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.route_sale_blocked_by_company_profile_bulk(uuid[]) TO authenticated, anon;
