-- B7, Dec 29 fix order: /transport (the pre-login public search page)
-- needs the operator/company name for its results cards and a new
-- operator filter row -- but vehicles and fleets both have no anon
-- SELECT RLS policy at all (only `authenticated`-scoped ones:
-- vehicles_read_authenticated, vehicles_authenticated_read,
-- fleets_owner_read), so a plain anon .from()/embed join would
-- silently come back empty despite column grants existing. This is
-- the same "column grants on vehicles exist but RLS still blocks it"
-- trap documented in 1332's own header comment -- a curated,
-- non-financial SECURITY DEFINER RPC sidesteps it the same way
-- vehicle_kind_for_booking/vehicle_booking_profile already do.
--
-- route_duration_min and service_class are plain vehicle_routes
-- columns already covered by that table's own public_read anon
-- policy -- no RPC needed for those, just added to the page's
-- existing select().
CREATE OR REPLACE FUNCTION public.public_route_companies(p_route_ids uuid[])
RETURNS TABLE(route_id uuid, company_name varchar, company_name_ur varchar)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT vr.id, f.name, f.name_ur
  FROM vehicle_routes vr
  JOIN vehicles v ON v.id = vr.vehicle_id
  JOIN fleets f ON f.id = v.fleet_id
  WHERE vr.id = ANY(p_route_ids);
$$;
GRANT EXECUTE ON FUNCTION public.public_route_companies(uuid[]) TO anon, authenticated;

-- Read-only check: run after applying, with a couple of real active
-- route ids from vehicle_routes, confirms company names come back for
-- an anon-equivalent caller without exposing anything financial.
-- select * from public_route_companies(
--   (select array_agg(id) from (select id from vehicle_routes where is_active limit 3) s)
-- );
