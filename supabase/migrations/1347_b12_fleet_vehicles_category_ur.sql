-- B12, Dec 29 fix order: "type 'Bus/Coaster' English" on the owner's
-- vehicles page -- vehicleDisplayName()-style localization needs the
-- caller's own query to select a category_name_ur, same gap already
-- found and fixed for RouteDetailPanel/buses/page.tsx (B4/B5/B6) on
-- the rider side. my_fleet_vehicles() (true-latest: 1140) selects
-- vc.name but never vc.name_ur.
CREATE OR REPLACE FUNCTION public.my_fleet_vehicles()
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

-- Read-only check: run after applying.
-- select category_name, category_name_ur from my_fleet_vehicles() limit 5;
