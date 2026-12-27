-- Dec 27 fix order, D2 (design/wording): the counter-sale form's
-- terminal dropdown always showed the counter's bare English city/name
-- ("Rawalpindi · Faizabad Terminal") even in Urdu mode -- fleet_counters
-- already has city_ur/name_ur columns (D1), but my_fleet_counters
-- never returned them to the client at all.
create or replace function public.my_fleet_counters(p_fleet_id uuid)
 returns jsonb language sql stable security definer set search_path to 'public'
as $function$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', c.id, 'city', c.city, 'city_ur', c.city_ur, 'name', c.name, 'name_ur', c.name_ur, 'lat', c.lat, 'lng', c.lng, 'cash_office_code', c.cash_office_code,
    'address', c.address, 'address_ur', c.address_ur, 'phone', c.phone, 'opening_hours', c.opening_hours,
    'manager_name', (SELECT pu.full_name FROM fleet_staff fs JOIN portal_users pu ON pu.id = fs.portal_user_id WHERE fs.counter_id = c.id LIMIT 1),
    'today_bookings_count', (
      SELECT COUNT(*) FROM manual_ride_bookings mb WHERE mb.counter_id = c.id AND mb.status = 'confirmed'
        AND mb.travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date
    ),
    'cash_in_hand_pkr', COALESCE(collected.amt, 0) - COALESCE(remitted.amt, 0)
  ) ORDER BY c.city), '[]'::jsonb)
  FROM fleet_counters c
  LEFT JOIN LATERAL (
    SELECT SUM(mb.total_amount_pkr) AS amt FROM manual_ride_bookings mb
    WHERE mb.counter_id = c.id AND mb.payment_method = 'cash' AND mb.status = 'confirmed'
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r.amount_pkr) AS amt FROM fleet_counter_remittances r WHERE r.counter_id = c.id) remitted ON true
  WHERE c.fleet_id = p_fleet_id
    AND (EXISTS (SELECT 1 FROM fleets f WHERE f.id = c.fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = c.fleet_id AND fs.portal_user_id = current_portal_user_id()));
$function$;
