-- Part 1 of the relayed Dec 26 order: same-village trip cards
-- (buses/page.tsx) have shown the vehicle OWNER's personal name instead
-- of the real bus service's brand since the 1201 incident (migration
-- 1202 reverted the grant/RLS-policy attempt that broke production --
-- see that migration's own history). fleets has RLS enabled with ZERO
-- policies (deny-all at the row level, confirmed live), so the page's
-- own client-side `fleets(name, name_ur, logo_url, ...)` embed always
-- comes back null regardless of table grants.
--
-- Per explicit instruction after the 1201 incident: do NOT touch
-- fleets' own grants or RLS policies again to fix this -- a narrow
-- SECURITY DEFINER RPC instead, returning only the same public fields
-- nearby_tehsil_rides already exposes for cross-tenant cards (name,
-- name_ur, logo_url, a CONFIRMED-only main help number, and counter
-- city/name/address/phone) -- never owning_portal_user_id, bank/
-- easypaisa/jazzcash fields, or anything else on the row.

create or replace function public.fleet_public_trip_card_info(p_fleet_ids uuid[])
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'fleet_id', f.id, 'name', f.name, 'name_ur', f.name_ur, 'logo_url', f.logo_url,
    'main_help_number', (
      SELECT h.phone FROM fleet_help_numbers h WHERE h.fleet_id = f.id AND h.is_main AND h.confirmed LIMIT 1
    ),
    'counters', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'city', c.city, 'city_ur', c.city_ur, 'name', c.name, 'name_ur', c.name_ur,
        'address', c.address, 'address_ur', c.address_ur, 'phone', c.phone, 'opening_hours', c.opening_hours
      )), '[]'::jsonb)
      FROM fleet_counters c WHERE c.fleet_id = f.id
    )
  )), '[]'::jsonb)
  FROM fleets f
  WHERE f.id = ANY(p_fleet_ids);
$function$;
