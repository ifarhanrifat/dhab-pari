-- B12, Dec 29 fix order: "type 'Bus/Coaster' English" on the owner's
-- vehicles page -- vehicleDisplayName()-style localization needs the
-- caller's own query to select a category_name_ur, same gap already
-- found and fixed for RouteDetailPanel/buses/page.tsx (B4/B5/B6) on
-- the rider side. my_fleet_vehicles() (true-latest: 1140) selects
-- vc.name but never vc.name_ur.
--
-- Adding a column changes this RETURNS TABLE function's row type,
-- which CREATE OR REPLACE can't do in place (42P13: "cannot change
-- return type of existing function... Row type defined by OUT
-- parameters is different") -- found live when first applying this
-- migration. Live grants before the drop (confirmed via pg_proc.proacl):
-- authenticated and service_role have EXECUTE, postgres (owner) implicit,
-- no anon, no PUBLIC -- re-granted explicitly below per the standing
-- "DROP+CREATE resets grants to PUBLIC" rule.
DROP FUNCTION public.my_fleet_vehicles();
CREATE FUNCTION public.my_fleet_vehicles()
RETURNS TABLE(id uuid, owner_name character varying, vehicle_type character varying, vehicle_number character varying, portal_user_id uuid, category_name character varying, category_name_ur character varying, vehicle_kind character varying, total_seats integer, is_sleeper boolean, model character varying, model_year integer, has_ac boolean)
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT v.id, pu.full_name AS owner_name, v.vehicle_type, v.vehicle_number, v.portal_user_id,
    vc.name, vc.name_ur, vc.vehicle_kind, v.total_seats, v.is_sleeper, v.model, v.model_year, v.has_ac
  FROM vehicles v JOIN fleets f ON f.id = v.fleet_id
  LEFT JOIN vehicle_categories vc ON vc.id = v.category_id
  LEFT JOIN portal_users pu ON pu.id = v.portal_user_id
  WHERE v.is_active AND (
    f.owning_portal_user_id = current_portal_user_id()
    OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = f.id AND fs.portal_user_id = current_portal_user_id())
  );
$function$;
-- A fresh CREATE FUNCTION grants EXECUTE to PUBLIC by default (confirmed
-- live after the DROP+CREATE above: pg_proc.proacl picked up a bare
-- "=X/postgres" entry that wasn't there before) -- explicitly revoke it
-- to match this function's own pre-existing, deliberate no-PUBLIC
-- convention, then grant only the two roles that actually had it.
REVOKE EXECUTE ON FUNCTION public.my_fleet_vehicles() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.my_fleet_vehicles() TO authenticated, service_role;

-- Read-only check: run after applying.
-- select category_name, category_name_ur from my_fleet_vehicles() limit 5;
