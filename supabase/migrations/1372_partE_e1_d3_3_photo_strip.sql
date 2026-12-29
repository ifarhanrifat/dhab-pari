-- Part E Stage E1, D3.3: trip detail sheet's photo strip (16:9, swipe,
-- dots) needs the bus's own uploaded photos (vehicles.photo_urls,
-- 1206), which vehicle_booking_profile never selected. Adding a
-- column to a RETURNS TABLE function needs DROP+CREATE, not just
-- CREATE OR REPLACE -- re-granting explicitly rather than relying on
-- the default PUBLIC execute grant that follows a bare CREATE
-- FUNCTION, since the real production grant (checked first) was also
-- plain PUBLIC, not anon/authenticated split.
DROP FUNCTION IF EXISTS public.vehicle_booking_profile(uuid);

CREATE FUNCTION public.vehicle_booking_profile(p_vehicle_id uuid)
RETURNS TABLE(
  id uuid, owner_name character varying, vehicle_type character varying, total_seats integer,
  commission_mode character varying, category_id uuid, vehicle_number character varying,
  is_sleeper boolean, ladies_seat_numbers integer[], has_ac boolean, has_wifi boolean,
  has_charging boolean, has_toilet boolean, category_name_ur character varying,
  logo_url character varying, fleet_logo_url character varying, photo_urls text[]
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT v.id, v.owner_name, v.vehicle_type, v.total_seats, v.commission_mode,
    v.category_id, v.vehicle_number, v.is_sleeper, v.ladies_seat_numbers,
    v.has_ac, v.has_wifi, v.has_charging, v.has_toilet, vc.name_ur,
    v.logo_url, f.logo_url, v.photo_urls
  FROM vehicles v LEFT JOIN vehicle_categories vc ON vc.id = v.category_id LEFT JOIN fleets f ON f.id = v.fleet_id WHERE v.id = p_vehicle_id;
$$;

GRANT EXECUTE ON FUNCTION public.vehicle_booking_profile(uuid) TO PUBLIC;
