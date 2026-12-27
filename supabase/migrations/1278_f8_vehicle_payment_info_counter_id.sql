-- F8, Dec 27 fix order (Part 4 features): "Terminal pages (address,
-- map pin, phone, hours) linked from results and ticket." The rider's
-- own ticket (RideTicketSheet.tsx) already matches a boarding counter
-- out of vehicle_payment_info()'s counters[] by city -- it just never
-- had the counter's id to link to, unlike fleet_company_profile()'s
-- own counters[] (which already includes id). Add it here too, body
-- only, no signature change.
CREATE OR REPLACE FUNCTION public.vehicle_payment_info(p_vehicle_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
        'id', c.id, 'city', c.city, 'city_ur', c.city_ur, 'name', c.name, 'name_ur', c.name_ur,
        'address', c.address, 'address_ur', c.address_ur, 'phone', c.phone, 'opening_hours', c.opening_hours
      )) FROM fleet_counters c WHERE c.fleet_id = f.id), '[]'::jsonb)
  )
  FROM vehicles v LEFT JOIN fleets f ON f.id = v.fleet_id
  WHERE v.id = p_vehicle_id
    AND (can_manage_vehicle(v.id) OR is_admin_of_tenant(v.tenant_id) OR has_active_vehicle_booking(v.id));
$function$;
