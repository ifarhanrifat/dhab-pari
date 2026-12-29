-- Round 5 retest, item H: the rider's route panel header showed the
-- driver's own personal name ("QA Driver Bus One") instead of the
-- fleet's name ("QA Peshawar-Karachi Coaches") -- confirmed live the
-- fleet row DOES have both name and name_ur set, so this isn't a data
-- gap. The real cause: RouteDetailPanel's header (step 1, shown to a
-- rider who hasn't booked yet) gets its company name from
-- vehicle_payment_info() (1278), whose own WHERE clause requires
-- can_manage_vehicle(v.id) OR is_admin_of_tenant(v.tenant_id) OR
-- has_active_vehicle_booking(v.id) -- a browsing, not-yet-booked rider
-- satisfies none of those, so the call returns NULL and the frontend's
-- own fallback (vehicle.owner_name) kicks in. That gate is right for
-- the bank/Easypaisa/JazzCash account numbers vehicle_payment_info
-- also carries (genuinely sensitive, correctly reserved for someone
-- who manages the vehicle or already has a booking on it) -- it was
-- just never meant to also hide the company's own display name and
-- counter list, which the booking flow needs to show before any
-- booking exists. New, narrower RPC for exactly those public-safe
-- fields; vehicle_payment_info itself is untouched, still the one
-- source for payment channels once a booking is real.
CREATE OR REPLACE FUNCTION public.vehicle_public_identity(p_vehicle_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT jsonb_build_object(
    'service_name', COALESCE(f.name, v.owner_name),
    'service_name_ur', f.name_ur,
    'logo_url', COALESCE(f.logo_url, v.logo_url),
    'counters', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'id', c.id, 'city', c.city, 'city_ur', c.city_ur, 'name', c.name, 'name_ur', c.name_ur,
        'address', c.address, 'address_ur', c.address_ur, 'phone', c.phone, 'opening_hours', c.opening_hours
      )) FROM fleet_counters c WHERE c.fleet_id = f.id), '[]'::jsonb)
  )
  FROM vehicles v LEFT JOIN fleets f ON f.id = v.fleet_id
  WHERE v.id = p_vehicle_id;
$function$;

REVOKE ALL ON FUNCTION public.vehicle_public_identity(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.vehicle_public_identity(uuid) TO authenticated, anon;

-- Read-only check: run after applying, as an ordinary rider with no
-- booking yet on this vehicle (was previously unable to see the name
-- at all via vehicle_payment_info).
-- select vehicle_public_identity('7c87a90e-bc71-42dc-b059-c0c54d1946b8');
