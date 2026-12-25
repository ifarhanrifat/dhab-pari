-- Part 2 of the relayed work order: wire the real operator identity
-- (company name, help number, terminal) onto what riders actually
-- see, now that migration 1200 marks which help numbers are safe to
-- show.
--
-- Investigating this surfaced a real, pre-existing bug: buses/page.tsx
-- has embedded `fleets(name, name_ur, logo_url)` through a raw client
-- select for a while (the "service_name" shown on trip cards), but
-- `fleets` has RLS enabled with zero policies -- so that embed has
-- always silently returned null, and every trip card has actually
-- been falling back to the vehicle's own owner_name this whole time.
-- Fixed at the root: a real SELECT policy for exactly the 3 safe
-- public columns (never bank/easypaisa/jazzcash, which stay
-- definer-only), and the same for fleet_help_numbers, scoped to
-- confirmed rows only so an unconfirmed owner-mobile placeholder can
-- never reach a rider or anon caller through this path either.
--
-- vehicle_payment_info is already the one place RideTicketSheet (and,
-- after this, the staff-printed ticket) safely reaches a vehicle's
-- fleet, gated by the existing booking-only/manage/admin check -- just
-- adding fields to its existing jsonb body, so no signature change.

revoke select on public.fleets from anon, authenticated;
grant select (id, name, name_ur, logo_url) on public.fleets to anon, authenticated;
create policy fleets_public_read_safe_fields on public.fleets for select to anon, authenticated using (true);

grant select on public.fleet_help_numbers to anon, authenticated;
create policy fleet_help_numbers_public_read_confirmed on public.fleet_help_numbers for select to anon, authenticated using (confirmed = true);

create or replace function public.vehicle_payment_info(p_vehicle_id uuid)
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  SELECT jsonb_build_object(
    'service_name', COALESCE(f.name, v.owner_name),
    'service_name_ur', f.name_ur,
    'logo_url', COALESCE(f.logo_url, v.logo_url),
    'bank_account_title', COALESCE(f.bank_account_title, v.bank_account_title),
    'bank_name', COALESCE(f.bank_name, v.bank_name),
    'bank_account_number', COALESCE(f.bank_account_number, v.bank_account_number),
    'easypaisa_number', COALESCE(f.easypaisa_number, v.easypaisa_number),
    'easypaisa_account_title', COALESCE(f.easypaisa_account_title, v.easypaisa_account_title),
    'jazzcash_number', COALESCE(f.jazzcash_number, v.jazzcash_number),
    'jazzcash_account_title', COALESCE(f.jazzcash_account_title, v.jazzcash_account_title),
    'has_payment_info', COALESCE(f.bank_account_number, v.bank_account_number, f.easypaisa_number, v.easypaisa_number, f.jazzcash_number, v.jazzcash_number) IS NOT NULL,
    'main_help_number', (SELECT h.phone FROM fleet_help_numbers h WHERE h.fleet_id = f.id AND h.is_main AND h.confirmed LIMIT 1),
    'counters', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'city', c.city, 'city_ur', c.city_ur, 'name', c.name, 'name_ur', c.name_ur,
        'address', c.address, 'address_ur', c.address_ur, 'phone', c.phone, 'opening_hours', c.opening_hours
      )) FROM fleet_counters c WHERE c.fleet_id = f.id), '[]'::jsonb)
  )
  FROM vehicles v LEFT JOIN fleets f ON f.id = v.fleet_id
  WHERE v.id = p_vehicle_id
    AND (can_manage_vehicle(v.id) OR is_admin_of_tenant(v.tenant_id) OR has_active_vehicle_booking(v.id));
$function$;

-- Cross-tenant trip cards (nearby_tehsil_rides) are definer-side, so
-- they need the same name_ur/confirmed-help-number fields added
-- directly rather than relying on the fleets/fleet_help_numbers RLS
-- fix above (which only covers same-tenant client-side embeds).
create or replace function public.nearby_tehsil_rides()
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
DECLARE
  v_my_tenant_id uuid := my_tenant_id();
  v_tehsil_id uuid;
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
BEGIN
  IF v_my_tenant_id IS NULL THEN RETURN '[]'::jsonb; END IF;
  SELECT tehsil_id INTO v_tehsil_id FROM tenants WHERE id = v_my_tenant_id;
  IF v_tehsil_id IS NULL THEN RETURN '[]'::jsonb; END IF;

  RETURN (
    SELECT COALESCE(jsonb_agg(merged.row), '[]'::jsonb) FROM (
      SELECT jsonb_build_object(
        'kind', 'route', 'id', r.id, 'origin', r.origin, 'origin_ur', r.origin_ur,
        'destination', r.destination, 'destination_ur', r.destination_ur,
        'fare_per_seat_pkr', COALESCE(route_headline_fare_per_seat(r), r.fare_per_seat_pkr), 'departure_time', r.departure_time,
        'return_departure_time', r.return_departure_time, 'days_of_week', r.days_of_week,
        'is_two_way', r.is_two_way, 'distance_km', r.distance_km, 'route_duration_min', r.route_duration_min,
        'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type, 'model', v.model, 'color', v.color,
        'total_seats', v.total_seats, 'has_ac', v.has_ac, 'vehicle_number', v.vehicle_number,
        'fleet_name', f.name, 'fleet_name_ur', f.name_ur, 'logo_url', COALESCE(f.logo_url, v.logo_url),
        'main_help_number', (SELECT h.phone FROM fleet_help_numbers h WHERE h.fleet_id = f.id AND h.is_main AND h.confirmed LIMIT 1),
        'source_tenant_id', v.tenant_id, 'source_tenant_name', t.name
      ) AS row
      FROM vehicle_routes r
      JOIN vehicles v ON v.id = r.vehicle_id
      JOIN tenants t ON t.id = v.tenant_id
      LEFT JOIN fleets f ON f.id = v.fleet_id
      WHERE r.is_active AND NOT r.is_monthly_fixed AND v.tenant_id != v_my_tenant_id
        AND t.tehsil_id = v_tehsil_id
        AND has_share_agreement(v.tenant_id, v_my_tenant_id, 'route')

      UNION ALL

      SELECT jsonb_build_object(
        'kind', 'trip', 'id', o.id, 'origin', o.origin, 'origin_ur', o.origin_ur,
        'destination', o.destination, 'destination_ur', o.destination_ur,
        'fare_per_seat_pkr', o.listed_fare_per_seat_pkr, 'travel_date', o.travel_date,
        'departure_time_estimate', o.departure_time_estimate, 'seats_available', o.seats_available,
        'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type, 'model', v.model, 'color', v.color,
        'total_seats', v.total_seats, 'has_ac', v.has_ac, 'vehicle_number', v.vehicle_number,
        'fleet_name', f.name, 'fleet_name_ur', f.name_ur, 'logo_url', COALESCE(f.logo_url, v.logo_url),
        'main_help_number', (SELECT h.phone FROM fleet_help_numbers h WHERE h.fleet_id = f.id AND h.is_main AND h.confirmed LIMIT 1),
        'source_tenant_id', v.tenant_id, 'source_tenant_name', t.name
      ) AS row
      FROM vehicle_trip_offers o
      JOIN vehicles v ON v.id = o.vehicle_id
      JOIN tenants t ON t.id = v.tenant_id
      LEFT JOIN fleets f ON f.id = v.fleet_id
      WHERE o.status = 'open' AND o.travel_date >= v_today AND v.tenant_id != v_my_tenant_id
        AND t.tehsil_id = v_tehsil_id
        AND has_share_agreement(v.tenant_id, v_my_tenant_id, 'trip_share')
    ) merged
  );
END;
$function$;
