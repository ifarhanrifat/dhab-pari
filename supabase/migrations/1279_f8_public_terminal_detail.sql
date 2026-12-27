-- F8, Dec 27 fix order (Part 4 features): a real, linkable terminal
-- page needs a way to fetch one fleet_counters row's public-safe
-- detail with no session at all (reached from a public search result
-- or a ticket that may be viewed signed out). fleet_company_profile()
-- already returns the same counters, but is gated to the fleet's own
-- owner/fleet_manager -- this is the public-read equivalent, scoped to
-- exactly the fields a visitor should see (no internal ids beyond the
-- counter's own, no financial columns).
CREATE OR REPLACE FUNCTION public.public_terminal_detail(p_counter_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT jsonb_build_object(
    'id', c.id, 'city', c.city, 'city_ur', c.city_ur, 'name', c.name, 'name_ur', c.name_ur,
    'address', c.address, 'address_ur', c.address_ur, 'phone', c.phone, 'opening_hours', c.opening_hours,
    'lat', c.lat, 'lng', c.lng,
    'fleet_name', f.name, 'fleet_name_ur', f.name_ur, 'fleet_logo_url', f.logo_url
  )
  FROM fleet_counters c JOIN fleets f ON f.id = c.fleet_id
  WHERE c.id = p_counter_id;
$function$;

GRANT EXECUTE ON FUNCTION public.public_terminal_detail(uuid) TO anon, authenticated;
