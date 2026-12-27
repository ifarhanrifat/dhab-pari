-- Dec 27 security review, batch 1 (S1-S10). Each item closes a hole found
-- by a read-only audit against the live schema: every function/policy
-- below was dumped via pg_get_functiondef/pg_policies before being
-- replaced, nothing here is reconstructed from memory.

-- ============================================================
-- Shared helpers
-- ============================================================

-- S5: the correct, narrower gate for permanent route configuration
-- (fare, refund, stop, pricing) -- owner or fleet_manager only, never a
-- driver/terminal_staff/accountant, and never today's substitute driver
-- (is_route_owner's substitution branch is right for day-of operations,
-- wrong for a route's standing settings).
create or replace function is_route_administrator(p_route_id uuid)
returns boolean
language sql stable security definer set search_path to 'public'
as $$
  select exists (
    select 1 from vehicle_routes vr where vr.id = p_route_id and can_administer_vehicle(vr.vehicle_id)
  );
$$;

-- S2/S6: fleets has no tenant_id of its own -- resolve village through
-- its vehicles. True only for an admin who both holds the permission and
-- is scoped to the same village as this fleet/vehicle.
create or replace function is_admin_of_fleet_village(p_fleet_id uuid, p_perm varchar default 'manage_parties')
returns boolean
language sql stable security definer set search_path to 'public'
as $$
  select current_admin_permission(p_perm)
    and exists (select 1 from vehicles v where v.fleet_id = p_fleet_id and v.tenant_id = my_tenant_id());
$$;

create or replace function is_admin_of_vehicle_village(p_vehicle_id uuid, p_perm varchar default 'manage_parties')
returns boolean
language sql stable security definer set search_path to 'public'
as $$
  select current_admin_permission(p_perm)
    and exists (select 1 from vehicles v where v.id = p_vehicle_id and v.tenant_id = my_tenant_id());
$$;

-- ============================================================
-- S1. assign_route_substitute had no caller check at all -- any
-- authenticated user could make any vehicle a route's substitute.
-- ============================================================

create or replace function public.assign_route_substitute(p_route_id uuid, p_substitute_vehicle_id uuid, p_reason character varying)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
DECLARE
  v_route vehicle_routes%ROWTYPE; v_original_owner_name varchar; v_substitute_portal_user_id uuid; v_original_portal_user_id uuid;
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_substitute_seats int; v_mismatched_count int;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;

  -- S1 fix: only this route's own administrator (owner/fleet_manager) or
  -- a village admin scoped to its vehicle may assign a substitute for it.
  IF NOT (can_administer_vehicle(v_route.vehicle_id) OR is_admin_of_vehicle_village(v_route.vehicle_id)) THEN
    RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001';
  END IF;

  SELECT total_seats INTO v_substitute_seats FROM vehicles WHERE id = p_substitute_vehicle_id AND is_active;
  IF v_substitute_seats IS NULL THEN
    RAISE EXCEPTION 'Pick an active vehicle.' USING ERRCODE = 'P0001';
  END IF;
  IF p_substitute_vehicle_id = v_route.vehicle_id THEN RAISE EXCEPTION 'That is already this route''s own vehicle.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO route_run_substitutions (route_id, run_date, original_vehicle_id, substitute_vehicle_id, reason, created_by)
  VALUES (p_route_id, v_today, v_route.vehicle_id, p_substitute_vehicle_id, p_reason, current_portal_user_id())
  ON CONFLICT (route_id, run_date) DO UPDATE SET substitute_vehicle_id = excluded.substitute_vehicle_id, reason = excluded.reason, status = 'active', created_by = excluded.created_by, created_at = now();

  SELECT owner_name, portal_user_id INTO v_original_owner_name, v_original_portal_user_id FROM vehicles WHERE id = v_route.vehicle_id;
  SELECT portal_user_id INTO v_substitute_portal_user_id FROM vehicles WHERE id = p_substitute_vehicle_id;

  SELECT count(*) INTO v_mismatched_count FROM (
    SELECT seat_number FROM ride_booking_seat_numbers WHERE route_id = p_route_id AND travel_date = v_today AND seat_number > v_substitute_seats
    UNION
    SELECT seat_number FROM route_subscriptions WHERE route_id = p_route_id AND status IN ('active', 'pending') AND seat_number > v_substitute_seats
  ) x;
  IF v_mismatched_count > 0 AND v_original_portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_original_portal_user_id, 'route_substitute_seat_mismatch', 'Seat mismatch with today''s substitute vehicle',
      'آج کی متبادل گاڑی میں نشست کا فرق',
      v_mismatched_count || ' already-booked seat(s) don''t exist on today''s substitute (' || v_substitute_seats || ' seats) — contact the affected rider(s) to arrange their seat.',
      v_mismatched_count || ' پہلے سے بک شدہ نشست(یں) آج کی متبادل گاڑی (' || v_substitute_seats || ' نشستیں) میں موجود نہیں — متاثرہ مسافر(وں) سے رابطہ کر کے نشست طے کریں۔',
      '/portal/my-vehicle/routes');
  END IF;

  IF v_substitute_portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_substitute_portal_user_id, 'route_substitute_assigned', 'You''re covering a route today',
      'آج آپ یہ روٹ سنبھال رہے ہیں',
      v_route.origin || ' → ' || v_route.destination || ' for today — settle today''s fare with ' || COALESCE(v_original_owner_name, 'the regular driver') || ' directly, the app does not move this money.',
      COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' — آج کا کرایہ ' || COALESCE(v_original_owner_name, 'باقاعدہ ڈرائیور') || ' سے خود طے کریں، ایپ یہ رقم منتقل نہیں کرتی۔',
      '/portal/my-vehicle/routes');
  END IF;
  IF v_original_portal_user_id IS NOT NULL AND v_original_portal_user_id IS DISTINCT FROM v_substitute_portal_user_id THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_original_portal_user_id, 'route_substitute_assigned', 'A substitute is covering your route today',
      'آج آپ کے روٹ پر متبادل گاڑی چلے گی',
      v_route.origin || ' → ' || v_route.destination || ' is being covered today.',
      COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' آج متبادل گاڑی سنبھال رہی ہے۔',
      '/portal/my-vehicle/routes');
  END IF;
  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
  SELECT rp.portal_user_id, 'route_substitute_assigned', 'A substitute driver is covering today',
    'آج متبادل گاڑی یہ سفر کرے گی',
    v_route.origin || ' → ' || v_route.destination || ' will be run by a substitute vehicle today.',
    COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' آج متبادل گاڑی چلائے گی۔',
    '/portal/marketplace/route/' || p_route_id
  FROM route_participants rp WHERE rp.route_id = p_route_id AND rp.is_active = true;
END;
$function$;

-- ============================================================
-- S2. fleets admin UPDATE/SELECT had no village scoping at all, and
-- bank/owner columns were writable by raw UPDATE outside the audited
-- set_fleet_payment_info RPC.
-- ============================================================

revoke update (bank_account_title, bank_name, bank_account_number, easypaisa_number, easypaisa_account_title, jazzcash_number, jazzcash_account_title, owning_portal_user_id) on fleets from authenticated;

drop policy if exists fleets_admin_update on fleets;
create policy fleets_admin_update on fleets for update
  using (is_admin_of_fleet_village(id))
  with check (is_admin_of_fleet_village(id));

drop policy if exists fleets_owner_read on fleets;
create policy fleets_owner_read on fleets for select
  using (owning_portal_user_id = current_portal_user_id() OR is_admin_of_fleet_village(id));

drop policy if exists fleets_self_or_admin_write on fleets;
create policy fleets_self_or_admin_write on fleets for all
  using (owning_portal_user_id = current_portal_user_id() OR is_admin_of_fleet_village(id));

create or replace function public.fleet_payment_info(p_fleet_id uuid)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
DECLARE v_role varchar; v_result jsonb;
BEGIN
  SELECT fs.role INTO v_role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
  IF NOT (
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
    OR v_role = 'accountant'
    OR is_admin_of_fleet_village(p_fleet_id)
  ) THEN
    RAISE EXCEPTION 'You do not have payment-details access on this fleet.' USING ERRCODE = 'P0001';
  END IF;
  SELECT jsonb_build_object(
    'name', f.name, 'logo_url', f.logo_url, 'bank_account_title', f.bank_account_title, 'bank_name', f.bank_name,
    'bank_account_number', f.bank_account_number, 'easypaisa_number', f.easypaisa_number, 'easypaisa_account_title', f.easypaisa_account_title,
    'jazzcash_number', f.jazzcash_number, 'jazzcash_account_title', f.jazzcash_account_title
  ) INTO v_result FROM fleets f WHERE f.id = p_fleet_id;
  RETURN v_result;
END;
$function$;

-- ============================================================
-- S3. Storage read policy let ANY authenticated user list/download
-- vehicle registration documents (CNIC, licence, vehicle paper, driver
-- photo) via the "OR auth.role() = 'authenticated'" escape hatch, and
-- never covered the newer front/back-split columns.
-- ============================================================

drop policy if exists "Committee can read vehicle registration documents" on storage.objects;
create policy "Vehicle registration documents readable by applicant, owner or village admin"
on storage.objects for select to authenticated
using (
  bucket_id = 'vehicle_registration_documents'
  and exists (
    select 1 from vehicle_registration_requests vrr
    where (
      vrr.owner_id_card_url = objects.name or vrr.license_url = objects.name or
      vrr.vehicle_doc_url = objects.name or vrr.driver_photo_url = objects.name or
      vrr.owner_id_card_front_url = objects.name or vrr.owner_id_card_back_url = objects.name or
      vrr.license_front_url = objects.name or vrr.license_back_url = objects.name
    )
    and (
      vrr.portal_user_id = current_portal_user_id()
      or (vrr.vehicle_id is not null and can_administer_vehicle(vrr.vehicle_id))
      or (vrr.fleet_id is not null and exists (select 1 from fleets f where f.id = vrr.fleet_id and f.owning_portal_user_id = current_portal_user_id()))
      or (current_admin_permission('manage_parties') and vrr.tenant_id = my_tenant_id())
    )
  )
);

-- ============================================================
-- S5. Fare, refund, stop and pricing writes were gated by
-- is_route_owner -- which can_manage_vehicle makes true for ANY
-- fleet_staff role (driver, terminal_staff, accountant included).
-- Switched to is_route_administrator (owner/fleet_manager only).
-- ============================================================

create or replace function public.set_route_fare_policy(p_route_id uuid, p_fare_per_km_min_pkr numeric, p_fare_per_km_max_pkr numeric, p_round_trip_discount_pct numeric DEFAULT 0)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_cap numeric;
BEGIN
  IF NOT is_route_administrator(p_route_id) THEN RAISE EXCEPTION 'You can only manage your own route.' USING ERRCODE = 'P0001'; END IF;
  IF p_fare_per_km_min_pkr IS NULL OR p_fare_per_km_max_pkr IS NULL OR p_fare_per_km_min_pkr <= 0 OR p_fare_per_km_max_pkr < p_fare_per_km_min_pkr THEN
    RAISE EXCEPTION 'Pick a valid per-km fare range.' USING ERRCODE = 'P0001';
  END IF;
  IF p_round_trip_discount_pct IS NULL OR p_round_trip_discount_pct < 0 OR p_round_trip_discount_pct > 100 THEN
    RAISE EXCEPTION 'Pick a round-trip discount between 0 and 100%%.' USING ERRCODE = 'P0001';
  END IF;
  SELECT fare_per_km_cap_pkr INTO v_cap FROM platform_bus_fare_caps WHERE tenant_id = my_tenant_id();
  IF v_cap IS NOT NULL AND p_fare_per_km_max_pkr > v_cap THEN
    RAISE EXCEPTION 'The maximum per-km fare can''t exceed the platform cap of ₨%.', v_cap USING ERRCODE = 'P0001';
  END IF;
  UPDATE vehicle_routes SET fare_mode = 'stop_pair', fare_per_km_min_pkr = p_fare_per_km_min_pkr,
    fare_per_km_max_pkr = p_fare_per_km_max_pkr, round_trip_discount_pct = p_round_trip_discount_pct
  WHERE id = p_route_id;
END;
$function$;

create or replace function public.set_route_refund_tiers(p_route_id uuid, p_tiers jsonb)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_tier jsonb; v_min_refund numeric;
BEGIN
  IF NOT is_route_administrator(p_route_id) THEN RAISE EXCEPTION 'You can only manage your own route.' USING ERRCODE = 'P0001'; END IF;
  IF jsonb_typeof(p_tiers) != 'array' THEN RAISE EXCEPTION 'Invalid refund schedule.' USING ERRCODE = 'P0001'; END IF;

  SELECT min_refund_pct INTO v_min_refund FROM platform_bus_fare_caps WHERE tenant_id = my_tenant_id();

  FOR v_tier IN SELECT * FROM jsonb_array_elements(p_tiers) LOOP
    IF NOT (v_tier ? 'min_hours_before_departure' AND v_tier ? 'refund_pct') THEN
      RAISE EXCEPTION 'Each refund tier needs min_hours_before_departure and refund_pct.' USING ERRCODE = 'P0001';
    END IF;
    IF (v_tier->>'min_hours_before_departure')::numeric < 0 THEN RAISE EXCEPTION 'Hours before departure can''t be negative.' USING ERRCODE = 'P0001'; END IF;
    IF (v_tier->>'refund_pct')::numeric < 0 OR (v_tier->>'refund_pct')::numeric > 100 THEN RAISE EXCEPTION 'Refund %% must be between 0 and 100.' USING ERRCODE = 'P0001'; END IF;
    IF v_min_refund IS NOT NULL AND (v_tier->>'refund_pct')::numeric < v_min_refund THEN
      RAISE EXCEPTION 'Every refund tier must offer at least % percent — that''s the platform floor.', v_min_refund USING ERRCODE = 'P0001';
    END IF;
  END LOOP;

  DELETE FROM route_refund_tiers WHERE route_id = p_route_id;
  INSERT INTO route_refund_tiers (route_id, min_hours_before_departure, refund_pct)
  SELECT p_route_id, (t->>'min_hours_before_departure')::numeric, (t->>'refund_pct')::numeric
  FROM jsonb_array_elements(p_tiers) t;
END;
$function$;

create or replace function public.set_route_stop_fare(p_route_id uuid, p_from_stop_id uuid, p_to_stop_id uuid, p_fare_pkr numeric)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  v_route vehicle_routes%ROWTYPE; v_from route_stops%ROWTYPE; v_to route_stops%ROWTYPE;
  v_distance_km numeric; v_min numeric; v_max numeric; v_lo uuid; v_hi uuid;
BEGIN
  IF NOT is_route_administrator(p_route_id) THEN RAISE EXCEPTION 'You can only manage your own route.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF v_route.fare_per_km_min_pkr IS NULL OR v_route.fare_per_km_max_pkr IS NULL THEN
    RAISE EXCEPTION 'Set a per-km fare range for this route first.' USING ERRCODE = 'P0001';
  END IF;
  IF p_from_stop_id = p_to_stop_id THEN RAISE EXCEPTION 'Pick two different stops.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_from FROM route_stops WHERE id = p_from_stop_id AND route_id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real stop on this route.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_to FROM route_stops WHERE id = p_to_stop_id AND route_id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real stop on this route.' USING ERRCODE = 'P0001'; END IF;

  v_distance_km := haversine_km(v_from.lat, v_from.lng, v_to.lat, v_to.lng);
  v_min := round(v_distance_km * v_route.fare_per_km_min_pkr);
  v_max := round(v_distance_km * v_route.fare_per_km_max_pkr);
  IF p_fare_pkr < v_min OR p_fare_pkr > v_max THEN
    RAISE EXCEPTION 'This fare must be between Rs % and Rs % for this distance (% km).', v_min, v_max, round(v_distance_km, 1) USING ERRCODE = 'P0001';
  END IF;

  v_lo := LEAST(p_from_stop_id, p_to_stop_id); v_hi := GREATEST(p_from_stop_id, p_to_stop_id);
  INSERT INTO route_stop_fares (route_id, from_stop_id, to_stop_id, fare_pkr)
  VALUES (p_route_id, v_lo, v_hi, p_fare_pkr)
  ON CONFLICT (route_id, from_stop_id, to_stop_id) DO UPDATE SET fare_pkr = EXCLUDED.fare_pkr, updated_at = now();
END;
$function$;

create or replace function public.set_route_fare_zone_fare(p_route_id uuid, p_from_city character varying, p_to_city character varying, p_fare_pkr numeric)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
BEGIN
  IF NOT is_route_administrator(p_route_id) THEN RAISE EXCEPTION 'You can only manage your own route.' USING ERRCODE = 'P0001'; END IF;
  IF p_fare_pkr IS NULL OR p_fare_pkr < 0 THEN RAISE EXCEPTION 'Enter a real fare.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO route_fare_zones (route_id, from_city, to_city, fare_pkr, is_auto_calculated)
  VALUES (p_route_id, p_from_city, p_to_city, round(p_fare_pkr), false)
  ON CONFLICT (route_id, from_city, to_city) DO UPDATE SET fare_pkr = round(p_fare_pkr), is_auto_calculated = false, updated_at = now();

  INSERT INTO route_fare_zones (route_id, from_city, to_city, fare_pkr, is_auto_calculated)
  VALUES (p_route_id, p_to_city, p_from_city, round(p_fare_pkr), false)
  ON CONFLICT (route_id, from_city, to_city) DO UPDATE SET fare_pkr = round(p_fare_pkr), is_auto_calculated = false, updated_at = now();
END;
$function$;

create or replace function public.clear_route_fare_zone_override(p_route_id uuid, p_from_city character varying, p_to_city character varying)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
BEGIN
  IF NOT is_route_administrator(p_route_id) THEN RAISE EXCEPTION 'You can only manage your own route.' USING ERRCODE = 'P0001'; END IF;
  DELETE FROM route_fare_zones WHERE route_id = p_route_id AND ((from_city = p_from_city AND to_city = p_to_city) OR (from_city = p_to_city AND to_city = p_from_city));
  PERFORM recompute_route_fare_zones(p_route_id);
END;
$function$;

create or replace function public.recompute_route_fare_zones(p_route_id uuid)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  v_route vehicle_routes%ROWTYPE;
  v_stop record;
  v_prev_lat double precision; v_prev_lng double precision;
  v_cum numeric := 0;
  v_cities jsonb := '[]'::jsonb;
  v_total_km numeric;
  v_a jsonb; v_b jsonb;
  v_fare decimal;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT is_route_administrator(p_route_id) THEN RAISE EXCEPTION 'You can only manage your own route.' USING ERRCODE = 'P0001'; END IF;

  FOR v_stop IN
    SELECT rs.lat, rs.lng, fc.city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id
    WHERE rs.route_id = p_route_id ORDER BY rs.stop_order ASC
  LOOP
    IF v_prev_lat IS NOT NULL THEN
      v_cum := v_cum + haversine_km(v_prev_lat::numeric, v_prev_lng::numeric, v_stop.lat::numeric, v_stop.lng::numeric);
    END IF;
    v_prev_lat := v_stop.lat; v_prev_lng := v_stop.lng;
    IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_cities) e WHERE e->>'city' = v_stop.city) THEN
      v_cities := v_cities || jsonb_build_object('city', v_stop.city, 'km', v_cum);
    END IF;
  END LOOP;

  IF jsonb_array_length(v_cities) < 2 THEN RETURN; END IF;
  v_total_km := (SELECT max((e->>'km')::numeric) FROM jsonb_array_elements(v_cities) e);
  IF v_total_km <= 0 THEN RETURN; END IF;

  FOR v_a IN SELECT * FROM jsonb_array_elements(v_cities) LOOP
    FOR v_b IN SELECT * FROM jsonb_array_elements(v_cities) LOOP
      IF (v_a->>'city') = (v_b->>'city') THEN CONTINUE; END IF;
      v_fare := round(v_route.fare_per_seat_pkr * abs((v_b->>'km')::numeric - (v_a->>'km')::numeric) / v_total_km / 100) * 100;
      INSERT INTO route_fare_zones (route_id, from_city, to_city, fare_pkr, is_auto_calculated)
      VALUES (p_route_id, v_a->>'city', v_b->>'city', v_fare, true)
      ON CONFLICT (route_id, from_city, to_city) DO UPDATE SET fare_pkr = EXCLUDED.fare_pkr, updated_at = now()
        WHERE route_fare_zones.is_auto_calculated = true;
    END LOOP;
  END LOOP;
END;
$function$;

create or replace function public.delete_route_stop(p_stop_id uuid)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_route_id uuid;
BEGIN
  SELECT route_id INTO v_route_id FROM route_stops WHERE id = p_stop_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Stop not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT is_route_administrator(v_route_id) THEN RAISE EXCEPTION 'You can only manage stops on your own route.' USING ERRCODE = 'P0001'; END IF;

  IF EXISTS (SELECT 1 FROM ride_bookings WHERE board_stop_id = p_stop_id OR alight_stop_id = p_stop_id)
     OR EXISTS (SELECT 1 FROM manual_ride_bookings WHERE board_stop_id = p_stop_id OR alight_stop_id = p_stop_id)
  THEN
    RAISE EXCEPTION 'This stop has real bookings referencing it and can''t be removed.' USING ERRCODE = 'P0001';
  END IF;

  DELETE FROM route_stops WHERE id = p_stop_id;
END;
$function$;

create or replace function public.update_route_stop_schedule(p_stop_id uuid, p_counter_id uuid DEFAULT NULL::uuid, p_arrival_time time without time zone DEFAULT NULL::time without time zone, p_departure_time time without time zone DEFAULT NULL::time without time zone)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_route_id uuid; v_fleet_id uuid;
BEGIN
  SELECT route_id INTO v_route_id FROM route_stops WHERE id = p_stop_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Stop not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT is_route_administrator(v_route_id) THEN RAISE EXCEPTION 'You can only manage stops on your own route.' USING ERRCODE = 'P0001'; END IF;

  IF p_counter_id IS NOT NULL THEN
    SELECT v.fleet_id INTO v_fleet_id FROM vehicle_routes vr JOIN vehicles v ON v.id = vr.vehicle_id WHERE vr.id = v_route_id;
    IF NOT EXISTS (SELECT 1 FROM fleet_counters WHERE id = p_counter_id AND fleet_id = v_fleet_id) THEN
      RAISE EXCEPTION 'That terminal is not part of this route''s fleet.' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  UPDATE route_stops SET counter_id = p_counter_id, arrival_time = p_arrival_time, departure_time = p_departure_time WHERE id = p_stop_id;
END;
$function$;

create or replace function public.set_route_monthly_pricing(p_route_id uuid, p_is_monthly_fixed boolean, p_monthly_reference_fee_pkr numeric)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
BEGIN
  IF NOT is_route_administrator(p_route_id) THEN RAISE EXCEPTION 'You can only edit your own route.' USING ERRCODE = 'P0001'; END IF;
  IF p_is_monthly_fixed AND (p_monthly_reference_fee_pkr IS NULL OR p_monthly_reference_fee_pkr <= 0) THEN
    RAISE EXCEPTION 'Enter the monthly reference fee' USING ERRCODE = 'P0001';
  END IF;
  UPDATE vehicle_routes SET is_monthly_fixed = p_is_monthly_fixed, monthly_reference_fee_pkr = p_monthly_reference_fee_pkr WHERE id = p_route_id;
END;
$function$;

create or replace function public.mark_monthly_charge_paid(p_charge_id uuid)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  v_charge route_subscription_charges%ROWTYPE;
  v_sub route_subscriptions%ROWTYPE;
  v_route vehicle_routes%ROWTYPE;
  v vehicles%ROWTYPE;
  v_vehicle_account uuid; v_cash_account uuid; v_commission_account uuid;
  v_commission_pct decimal; v_commission_amount decimal;
  v_fare_voucher_id uuid;
BEGIN
  SELECT * INTO v_charge FROM route_subscription_charges WHERE id = p_charge_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Charge not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_sub FROM route_subscriptions WHERE id = v_charge.subscription_id;
  IF NOT is_route_administrator(v_sub.route_id) THEN RAISE EXCEPTION 'You can only manage your own route''s charges.' USING ERRCODE = 'P0001'; END IF;
  IF v_charge.status = 'paid' THEN RAISE EXCEPTION 'Already marked paid.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v_route FROM vehicle_routes WHERE id = v_sub.route_id;
  SELECT * INTO v FROM vehicles WHERE id = v_route.vehicle_id;

  v_vehicle_account := ensure_vehicle_account(v.id);
  SELECT id INTO v_cash_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-1001' AND tenant_id = v_route.tenant_id;

  INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
  VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
    v_route.origin || ' → ' || v_route.destination || ' — monthly seat, ' || v_charge.month || '/' || v_charge.year || ' · paid directly, confirmed',
    v_charge.amount_pkr, v_vehicle_account, v_cash_account, v.owner_name)
  RETURNING id INTO v_fare_voucher_id;

  IF v.commission_mode = 'per_order' THEN
    v_commission_pct := vehicle_commission_pct(v.vehicle_type, v_route.classification);
    v_commission_amount := round(v_charge.amount_pkr * v_commission_pct / 100, 2);
    IF v_commission_amount > 0 THEN
      SELECT id INTO v_commission_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-4050' AND tenant_id = v_route.tenant_id;
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
      VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
        'Marketplace commission — ' || v_route.origin || ' → ' || v_route.destination || ' monthly seat', v_commission_amount, v_commission_account, v_vehicle_account, v.owner_name);
    END IF;
  END IF;

  UPDATE route_subscription_charges SET status = 'paid', paid_at = now(), marked_paid_by = current_portal_user_id(), voucher_id = v_fare_voucher_id WHERE id = p_charge_id;
END;
$function$;

drop policy if exists route_stops_owner_delete on route_stops;
create policy route_stops_owner_delete on route_stops for delete using (is_route_administrator(route_id));

drop policy if exists route_stops_owner_insert on route_stops;
create policy route_stops_owner_insert on route_stops for insert with check (is_route_administrator(route_id));

drop policy if exists route_stops_owner_update on route_stops;
create policy route_stops_owner_update on route_stops for update using (is_route_administrator(route_id)) with check (is_route_administrator(route_id));

-- ============================================================
-- S6. Admin access to fleet-staff/cash/booking tables and RPCs was
-- gated by a bare current_admin_permission('manage_parties') with no
-- village scoping, so any village's admin reached every village's
-- fleet staff, cash positions, salaries and bookings.
-- ============================================================

drop policy if exists fleet_staff_owner_read on fleet_staff;
create policy fleet_staff_owner_read on fleet_staff for select
  using (is_admin_of_fleet_village(fleet_id) OR EXISTS (SELECT 1 FROM fleets f WHERE f.id = fleet_staff.fleet_id AND f.owning_portal_user_id = current_portal_user_id()) OR (portal_user_id = current_portal_user_id()));

drop policy if exists fleet_staff_owner_write on fleet_staff;
create policy fleet_staff_owner_write on fleet_staff for insert
  with check (is_admin_of_fleet_village(fleet_id) OR EXISTS (SELECT 1 FROM fleets f WHERE f.id = fleet_staff.fleet_id AND f.owning_portal_user_id = current_portal_user_id()));

drop policy if exists fleet_staff_owner_delete on fleet_staff;
create policy fleet_staff_owner_delete on fleet_staff for delete
  using (is_admin_of_fleet_village(fleet_id) OR EXISTS (SELECT 1 FROM fleets f WHERE f.id = fleet_staff.fleet_id AND f.owning_portal_user_id = current_portal_user_id()));

drop policy if exists fleet_staff_salaries_manager_read on fleet_staff_salaries;
create policy fleet_staff_salaries_manager_read on fleet_staff_salaries for select
  using (EXISTS (SELECT 1 FROM fleet_staff fs JOIN fleets f ON f.id = fs.fleet_id WHERE fs.id = fleet_staff_salaries.fleet_staff_id AND (f.owning_portal_user_id = current_portal_user_id() OR fs.portal_user_id = current_portal_user_id())) OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.id = fleet_staff_salaries.fleet_staff_id AND is_admin_of_fleet_village(fs.fleet_id)));

drop policy if exists fleet_staff_salary_payments_manager_read on fleet_staff_salary_payments;
create policy fleet_staff_salary_payments_manager_read on fleet_staff_salary_payments for select
  using (EXISTS (SELECT 1 FROM fleet_staff fs JOIN fleets f ON f.id = fs.fleet_id WHERE fs.id = fleet_staff_salary_payments.fleet_staff_id AND (f.owning_portal_user_id = current_portal_user_id() OR fs.portal_user_id = current_portal_user_id())) OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.id = fleet_staff_salary_payments.fleet_staff_id AND is_admin_of_fleet_village(fs.fleet_id)));

drop policy if exists fleet_staff_commissions_manager_read on fleet_staff_commissions;
create policy fleet_staff_commissions_manager_read on fleet_staff_commissions for select
  using (EXISTS (SELECT 1 FROM fleet_staff fs JOIN fleets f ON f.id = fs.fleet_id WHERE fs.id = fleet_staff_commissions.fleet_staff_id AND (f.owning_portal_user_id = current_portal_user_id() OR fs.portal_user_id = current_portal_user_id())) OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.id = fleet_staff_commissions.fleet_staff_id AND is_admin_of_fleet_village(fs.fleet_id)));

drop policy if exists manual_ride_bookings_manager_read on manual_ride_bookings;
create policy manual_ride_bookings_manager_read on manual_ride_bookings for select
  using (EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.id = manual_ride_bookings.route_id AND can_manage_vehicle(vr.vehicle_id)) OR EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.id = manual_ride_bookings.route_id AND is_admin_of_vehicle_village(vr.vehicle_id)));

drop policy if exists manual_ride_booking_passengers_manager_read on manual_ride_booking_passengers;
create policy manual_ride_booking_passengers_manager_read on manual_ride_booking_passengers for select
  using (EXISTS (SELECT 1 FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id WHERE mb.id = manual_ride_booking_passengers.manual_ride_booking_id AND can_manage_vehicle(vr.vehicle_id)) OR EXISTS (SELECT 1 FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id WHERE mb.id = manual_ride_booking_passengers.manual_ride_booking_id AND is_admin_of_vehicle_village(vr.vehicle_id)));

drop policy if exists fleet_counter_remittances_owner_read on fleet_counter_remittances;
create policy fleet_counter_remittances_owner_read on fleet_counter_remittances for select
  using (EXISTS (SELECT 1 FROM fleet_counters c JOIN fleets f ON f.id = c.fleet_id WHERE c.id = fleet_counter_remittances.counter_id AND f.owning_portal_user_id = current_portal_user_id()) OR EXISTS (SELECT 1 FROM fleet_counters c WHERE c.id = fleet_counter_remittances.counter_id AND is_admin_of_fleet_village(c.fleet_id)));

drop policy if exists fleet_counters_manager_read on fleet_counters;
create policy fleet_counters_manager_read on fleet_counters for select
  using (EXISTS (SELECT 1 FROM fleets f WHERE f.id = fleet_counters.fleet_id AND f.owning_portal_user_id = current_portal_user_id()) OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = fleet_counters.fleet_id AND fs.portal_user_id = current_portal_user_id()) OR is_admin_of_fleet_village(fleet_counters.fleet_id));

drop policy if exists route_driver_cash_handovers_manager_read on route_driver_cash_handovers;
create policy route_driver_cash_handovers_manager_read on route_driver_cash_handovers for select
  using (EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.id = route_driver_cash_handovers.route_id AND can_manage_vehicle(vr.vehicle_id)) OR EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.id = route_driver_cash_handovers.route_id AND is_admin_of_vehicle_village(vr.vehicle_id)));

drop policy if exists route_stop_challans_manager_read on route_stop_challans;
create policy route_stop_challans_manager_read on route_stop_challans for select
  using (EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.id = route_stop_challans.route_id AND can_manage_vehicle(vr.vehicle_id)) OR EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.id = route_stop_challans.route_id AND is_admin_of_vehicle_village(vr.vehicle_id)));

drop policy if exists vehicle_cash_remittances_manager_read on vehicle_cash_remittances;
create policy vehicle_cash_remittances_manager_read on vehicle_cash_remittances for select
  using (can_manage_vehicle(vehicle_id) OR is_admin_of_vehicle_village(vehicle_id));

drop policy if exists vehicle_expenses_manager_read on vehicle_expenses;
create policy vehicle_expenses_manager_read on vehicle_expenses for select
  using ((can_manage_vehicle(vehicle_id) AND NOT EXISTS (SELECT 1 FROM vehicles v JOIN fleet_staff fs ON fs.fleet_id = v.fleet_id WHERE v.id = vehicle_expenses.vehicle_id AND fs.portal_user_id = current_portal_user_id() AND fs.role = 'terminal_staff')) OR is_admin_of_vehicle_village(vehicle_id));

drop policy if exists vehicle_fuel_log_manager_read on vehicle_fuel_log;
create policy vehicle_fuel_log_manager_read on vehicle_fuel_log for select
  using (can_manage_vehicle(vehicle_id) OR is_admin_of_vehicle_village(vehicle_id));

create or replace function public.admin_recent_route_runs(p_from date DEFAULT NULL::date, p_to date DEFAULT NULL::date)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE v_from date := COALESCE(p_from, (now() AT TIME ZONE 'Asia/Karachi')::date - 13);
  v_to date := COALESCE(p_to, (now() AT TIME ZONE 'Asia/Karachi')::date);
  v_result jsonb;
BEGIN
  IF NOT COALESCE(current_admin_permission('manage_parties'), false) THEN RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001'; END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', rr.id, 'route_id', rr.route_id, 'direction', rr.direction, 'started_at', rr.started_at, 'ended_at', rr.ended_at,
    'origin', vr.origin, 'destination', vr.destination, 'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type
  ) ORDER BY rr.started_at DESC), '[]'::jsonb) INTO v_result
  FROM route_runs rr JOIN vehicle_routes vr ON vr.id = rr.route_id JOIN vehicles v ON v.id = vr.vehicle_id
  WHERE (rr.started_at AT TIME ZONE 'Asia/Karachi')::date BETWEEN v_from AND v_to
    AND v.tenant_id = my_tenant_id()
  LIMIT 200;

  RETURN v_result;
END;
$function$;

create or replace function public.correct_route_run(p_route_run_id uuid, p_started_at timestamp with time zone DEFAULT NULL::timestamp with time zone, p_ended_at timestamp with time zone DEFAULT NULL::timestamp with time zone, p_vehicle_id uuid DEFAULT NULL::uuid, p_driver_portal_user_id uuid DEFAULT NULL::uuid, p_reason text DEFAULT NULL::text)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  v_run route_runs%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_date date;
  v_current_vehicle_id uuid; v_current_vehicle_label text; v_new_vehicle_label text;
  v_current_driver_name text; v_new_driver_name text;
  v_changed jsonb := '[]'::jsonb;
BEGIN
  SELECT * INTO v_run FROM route_runs WHERE id = p_route_run_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Trip not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = v_run.route_id;
  IF NOT (can_administer_vehicle(v_route.vehicle_id) OR is_admin_of_vehicle_village(v_route.vehicle_id)) THEN
    RAISE EXCEPTION 'Only a fleet manager, the owner or an admin can correct a trip.' USING ERRCODE = 'P0001';
  END IF;
  v_date := (v_run.started_at AT TIME ZONE 'Asia/Karachi')::date;

  IF p_started_at IS NOT NULL AND p_started_at IS DISTINCT FROM v_run.started_at THEN
    INSERT INTO route_run_corrections (route_run_id, field, old_value, new_value, reason, corrected_by)
    VALUES (p_route_run_id, 'started_at', to_char(v_run.started_at, 'DD Mon HH24:MI'), to_char(p_started_at, 'DD Mon HH24:MI'), p_reason, current_portal_user_id());
    UPDATE route_runs SET started_at = p_started_at WHERE id = p_route_run_id;
    v_changed := v_changed || '"started_at"'::jsonb;
  END IF;

  IF p_ended_at IS NOT NULL AND p_ended_at IS DISTINCT FROM v_run.ended_at THEN
    INSERT INTO route_run_corrections (route_run_id, field, old_value, new_value, reason, corrected_by)
    VALUES (p_route_run_id, 'ended_at', to_char(v_run.ended_at, 'DD Mon HH24:MI'), to_char(p_ended_at, 'DD Mon HH24:MI'), p_reason, current_portal_user_id());
    UPDATE route_runs SET ended_at = p_ended_at WHERE id = p_route_run_id;
    v_changed := v_changed || '"ended_at"'::jsonb;
  END IF;

  IF p_vehicle_id IS NOT NULL THEN
    SELECT COALESCE(
      (SELECT s.substitute_vehicle_id FROM route_run_substitutions s WHERE s.route_id = v_run.route_id AND s.run_date = v_date AND s.status = 'active'),
      v_route.vehicle_id
    ) INTO v_current_vehicle_id;
    IF p_vehicle_id IS DISTINCT FROM v_current_vehicle_id THEN
      IF NOT EXISTS (SELECT 1 FROM vehicles WHERE id = p_vehicle_id AND is_active) THEN
        RAISE EXCEPTION 'Pick an active vehicle.' USING ERRCODE = 'P0001';
      END IF;
      SELECT owner_name || ' · ' || COALESCE(vehicle_number, vehicle_type) INTO v_current_vehicle_label FROM vehicles WHERE id = v_current_vehicle_id;
      SELECT owner_name || ' · ' || COALESCE(vehicle_number, vehicle_type) INTO v_new_vehicle_label FROM vehicles WHERE id = p_vehicle_id;
      INSERT INTO route_run_corrections (route_run_id, field, old_value, new_value, reason, corrected_by)
      VALUES (p_route_run_id, 'vehicle', v_current_vehicle_label, v_new_vehicle_label, p_reason, current_portal_user_id());

      IF p_vehicle_id = v_route.vehicle_id THEN
        UPDATE route_run_substitutions SET status = 'cancelled' WHERE route_id = v_run.route_id AND run_date = v_date AND status = 'active';
      ELSE
        INSERT INTO route_run_substitutions (route_id, run_date, original_vehicle_id, substitute_vehicle_id, reason, created_by)
        VALUES (v_run.route_id, v_date, v_route.vehicle_id, p_vehicle_id, 'admin_assigned', current_portal_user_id())
        ON CONFLICT (route_id, run_date) DO UPDATE SET substitute_vehicle_id = excluded.substitute_vehicle_id, reason = 'admin_assigned', status = 'active', created_by = excluded.created_by, created_at = now();
      END IF;
      v_changed := v_changed || '"vehicle"'::jsonb;
    END IF;
  END IF;

  IF p_driver_portal_user_id IS NOT NULL THEN
    SELECT pu.full_name INTO v_current_driver_name
    FROM route_run_driver_shifts sh JOIN portal_users pu ON pu.id = sh.driver_portal_user_id
    WHERE sh.route_run_id = p_route_run_id ORDER BY sh.started_at DESC LIMIT 1;
    IF v_current_driver_name IS NULL THEN
      SELECT v.owner_name INTO v_current_driver_name FROM vehicles v WHERE v.id = v_route.vehicle_id;
    END IF;
    SELECT full_name INTO v_new_driver_name FROM portal_users WHERE id = p_driver_portal_user_id;
    IF v_new_driver_name IS NULL THEN RAISE EXCEPTION 'Driver not found.' USING ERRCODE = 'P0001'; END IF;
    IF v_new_driver_name IS DISTINCT FROM v_current_driver_name THEN
      INSERT INTO route_run_corrections (route_run_id, field, old_value, new_value, reason, corrected_by)
      VALUES (p_route_run_id, 'driver', v_current_driver_name, v_new_driver_name, p_reason, current_portal_user_id());
      DELETE FROM route_run_driver_shifts WHERE route_run_id = p_route_run_id;
      INSERT INTO route_run_driver_shifts (route_run_id, driver_portal_user_id, started_at, ended_at)
      VALUES (p_route_run_id, p_driver_portal_user_id, COALESCE(p_started_at, v_run.started_at), COALESCE(p_ended_at, v_run.ended_at));
      v_changed := v_changed || '"driver"'::jsonb;
    END IF;
  END IF;

  RETURN jsonb_build_object('changed', v_changed);
END;
$function$;

create or replace function public.fleet_counter_cash_positions(p_fleet_id uuid)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE
  v_result jsonb;
  v_is_owner boolean;
  v_role varchar;
  v_my_counter_id uuid;
  v_is_admin boolean;
BEGIN
  v_is_owner := EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id());
  SELECT fs.role, fs.counter_id INTO v_role, v_my_counter_id FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
  v_is_admin := is_admin_of_fleet_village(p_fleet_id);

  IF NOT (
    v_is_owner
    OR fleet_staff_role_has_permission(p_fleet_id, v_role, 'cash')
    OR v_is_admin
  ) THEN
    RAISE EXCEPTION 'You do not have cash access on this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'counter_id', c.id, 'city', c.city, 'name', c.name,
    'total_collected_pkr', COALESCE(collected.amt, 0), 'total_remitted_pkr', COALESCE(remitted.amt, 0),
    'cash_in_hand_pkr', COALESCE(collected.amt, 0) - COALESCE(remitted.amt, 0)
  ) ORDER BY c.city), '[]'::jsonb) INTO v_result
  FROM fleet_counters c
  LEFT JOIN LATERAL (
    SELECT SUM(CASE
      WHEN mb.status = 'confirmed' THEN mb.total_amount_pkr
      WHEN mb.status = 'cancelled' THEN mb.total_amount_pkr - COALESCE(mb.refund_amount_pkr, mb.total_amount_pkr)
      ELSE 0
    END) AS amt
    FROM manual_ride_bookings mb
    WHERE mb.counter_id = c.id AND mb.payment_method = 'cash' AND mb.status IN ('confirmed', 'cancelled')
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r.amount_pkr) AS amt FROM fleet_counter_remittances r WHERE r.counter_id = c.id AND r.status = 'confirmed') remitted ON true
  WHERE c.fleet_id = p_fleet_id
    AND (v_is_owner OR v_is_admin OR v_role = 'accountant' OR c.id = v_my_counter_id);
  RETURN v_result;
END;
$function$;

create or replace function public.fleet_vehicle_cash_positions(p_fleet_id uuid)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE v_result jsonb; v_role varchar;
BEGIN
  SELECT fs.role INTO v_role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
  IF NOT (
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
    OR v_role = 'accountant'
    OR is_admin_of_fleet_village(p_fleet_id)
  ) THEN
    RAISE EXCEPTION 'You do not have cash access on this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'vehicle_id', v.id, 'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type, 'vehicle_number', v.vehicle_number,
    'total_collected_pkr', COALESCE(collected.amt, 0), 'total_remitted_pkr', COALESCE(remitted.amt, 0),
    'cash_in_hand_pkr', COALESCE(collected.amt, 0) - COALESCE(remitted.amt, 0)
  ) ORDER BY v.owner_name), '[]'::jsonb) INTO v_result
  FROM vehicles v
  LEFT JOIN LATERAL (
    SELECT
      COALESCE((SELECT SUM(rb.total_amount_pkr) FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id
        WHERE vr.vehicle_id = v.id AND rb.announced_method = 'cash' AND rb.status = 'confirmed'), 0)
      + COALESCE((SELECT SUM(CASE
          WHEN mb.status = 'confirmed' OR mb.status = 'no_show' THEN mb.total_amount_pkr
          WHEN mb.status = 'cancelled' THEN mb.total_amount_pkr - COALESCE(mb.refund_amount_pkr, mb.total_amount_pkr)
          ELSE 0
        END) FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id
        WHERE vr.vehicle_id = v.id AND mb.payment_method = 'cash' AND mb.status IN ('confirmed', 'no_show', 'cancelled') AND mb.counter_id IS NULL), 0)
    AS amt
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r.amount_pkr) AS amt FROM vehicle_cash_remittances r WHERE r.vehicle_id = v.id) remitted ON true
  WHERE v.fleet_id = p_fleet_id AND v.is_active;
  RETURN v_result;
END;
$function$;

create or replace function public.driver_photo_for_vehicle(p_vehicle_id uuid)
 returns text language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_photo text;
BEGIN
  IF v_portal_user_id IS NULL THEN RETURN NULL; END IF;
  IF NOT (
    EXISTS (SELECT 1 FROM vehicles WHERE id = p_vehicle_id AND portal_user_id = v_portal_user_id)
    OR EXISTS (SELECT 1 FROM vehicle_trip_bookings WHERE vehicle_id = p_vehicle_id AND portal_user_id = v_portal_user_id)
    OR EXISTS (SELECT 1 FROM hourly_bookings WHERE vehicle_id = p_vehicle_id AND portal_user_id = v_portal_user_id)
    OR EXISTS (SELECT 1 FROM equipment_bookings WHERE vehicle_id = p_vehicle_id AND portal_user_id = v_portal_user_id)
    OR EXISTS (SELECT 1 FROM rental_bookings WHERE vehicle_id = p_vehicle_id AND portal_user_id = v_portal_user_id)
    OR can_manage_vehicle(p_vehicle_id)
    OR is_admin_of_vehicle_village(p_vehicle_id)
  ) THEN RETURN NULL; END IF;

  SELECT driver_photo_url INTO v_photo FROM vehicle_registration_requests
  WHERE vehicle_id = p_vehicle_id AND driver_photo_url IS NOT NULL
  ORDER BY created_at DESC LIMIT 1;
  RETURN v_photo;
END;
$function$;

create or replace function public.cancel_ride_booking(p_booking_id uuid, p_reason text)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  b ride_bookings%ROWTYPE; r vehicle_routes%ROWTYPE; v vehicles%ROWTYPE;
  v_portal_user_id uuid := current_portal_user_id();
  v_is_rider boolean; v_is_driver boolean; v_is_admin boolean; v_is_fleet_manager boolean;
  v_departure timestamptz;
  v_within_cutoff boolean;
  v_late boolean := false;
  v_is_ghost boolean := false;
  v_escalation_min numeric;
  v_reversal_id uuid; v_reversal_no varchar;
  v_refund_pct numeric := 100;
  v_hours_before numeric;
  v_has_tiers boolean;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found' USING ERRCODE = 'P0001'; END IF;
  IF b.status = 'cancelled' THEN RAISE EXCEPTION 'This booking is already cancelled.' USING ERRCODE = 'P0001'; END IF;
  IF b.status = 'rejected' THEN RAISE EXCEPTION 'This booking was already declined.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM vehicle_routes WHERE id = b.route_id;
  SELECT * INTO v FROM vehicles WHERE id = r.vehicle_id;

  v_is_rider := v_portal_user_id IS NOT NULL AND b.portal_user_id = v_portal_user_id;
  v_is_driver := v.portal_user_id IS NOT NULL AND v.portal_user_id = v_portal_user_id;
  v_is_admin := is_admin_of_vehicle_village(r.vehicle_id, 'post_transactions');
  v_is_fleet_manager := can_manage_vehicle(r.vehicle_id);
  IF NOT (v_is_rider OR v_is_driver OR v_is_admin OR v_is_fleet_manager) THEN
    RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001';
  END IF;

  IF b.route_id IS NOT NULL AND b.direction = 'outbound' THEN
    SELECT COALESCE(value::numeric, 45) INTO v_escalation_min FROM site_settings WHERE key = 'ghost_departure_escalation_minutes' LIMIT 1;
    SELECT true INTO v_is_ghost FROM route_day_delays
      WHERE route_id = b.route_id AND travel_date = b.travel_date AND direction = 'outbound'
        AND auto_detected AND pre_departure AND delay_minutes >= v_escalation_min
      LIMIT 1;
  END IF;

  IF (v_is_rider OR v_is_fleet_manager) AND NOT v_is_driver AND NOT v_is_admin AND b.status = 'confirmed' AND NOT COALESCE(v_is_ghost, false) THEN
    v_departure := (b.travel_date + COALESCE(r.departure_time, '00:00'::time)) AT TIME ZONE 'Asia/Karachi';
    SELECT EXISTS(SELECT 1 FROM route_refund_tiers WHERE route_id = r.id) INTO v_has_tiers;
    IF v_has_tiers THEN
      v_hours_before := extract(epoch FROM (v_departure - now())) / 3600;
      v_refund_pct := COALESCE(
        (SELECT refund_pct FROM route_refund_tiers WHERE route_id = r.id AND min_hours_before_departure <= v_hours_before ORDER BY min_hours_before_departure DESC LIMIT 1),
        0
      );
      v_late := v_refund_pct < 100;
    ELSE
      v_within_cutoff := r.departure_time IS NOT NULL AND v_departure - now() < interval '2 hours';
      v_late := v_within_cutoff;
      v_refund_pct := CASE WHEN v_late THEN 0 ELSE 100 END;
    END IF;
  END IF;

  IF b.status = 'confirmed' AND v_refund_pct > 0 THEN
    IF b.commission_voucher_id IS NOT NULL THEN
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name, reverses_voucher_id, reversal_reason)
      SELECT system, voucher_type, (now() AT TIME ZONE 'Asia/Karachi')::date,
        (CASE WHEN v_refund_pct < 100 THEN round(v_refund_pct) || '% reversal of ' ELSE 'Reversal of ' END) || voucher_no || ' — ride booking cancelled: ' || COALESCE(trim(p_reason), 'no reason given'),
        round(amount_pkr * v_refund_pct / 100, 2), to_account_id, from_account_id, party_name, id,
        COALESCE(trim(p_reason), 'Ride booking cancelled') || CASE WHEN v_refund_pct < 100 THEN ' (' || round(v_refund_pct) || '% refund)' ELSE '' END
      FROM vouchers WHERE id = b.commission_voucher_id
      RETURNING id INTO v_reversal_id;
      IF v_refund_pct = 100 THEN
        UPDATE vouchers SET reversed_by_voucher_id = v_reversal_id WHERE id = b.commission_voucher_id;
      END IF;
    END IF;
    IF b.gross_voucher_id IS NOT NULL THEN
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name, reverses_voucher_id, reversal_reason)
      SELECT system, voucher_type, (now() AT TIME ZONE 'Asia/Karachi')::date,
        (CASE WHEN v_refund_pct < 100 THEN round(v_refund_pct) || '% reversal of ' ELSE 'Reversal of ' END) || voucher_no || ' — ride booking cancelled: ' || COALESCE(trim(p_reason), 'no reason given'),
        round(amount_pkr * v_refund_pct / 100, 2), to_account_id, from_account_id, party_name, id,
        COALESCE(trim(p_reason), 'Ride booking cancelled') || CASE WHEN v_refund_pct < 100 THEN ' (' || round(v_refund_pct) || '% refund)' ELSE '' END
      FROM vouchers WHERE id = b.gross_voucher_id
      RETURNING id INTO v_reversal_id;
      IF v_refund_pct = 100 THEN
        UPDATE vouchers SET reversed_by_voucher_id = v_reversal_id WHERE id = b.gross_voucher_id;
      END IF;
    END IF;
  END IF;

  UPDATE ride_bookings SET status = 'cancelled', cancelled_at = now(), cancelled_by_portal_user_id = v_portal_user_id,
    cancellation_reason = COALESCE(trim(p_reason), CASE WHEN v_is_ghost THEN 'Bus never departed' ELSE NULL END), is_late_cancellation = v_late,
    refund_pct = CASE WHEN b.status = 'confirmed' THEN v_refund_pct ELSE NULL END,
    refund_amount_pkr = CASE WHEN b.status = 'confirmed' THEN round(b.total_amount_pkr * v_refund_pct / 100, 2) ELSE NULL END
  WHERE id = p_booking_id;
  DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = p_booking_id;
  DELETE FROM ride_booking_catch_locations WHERE ride_booking_id = p_booking_id;

  IF v_is_rider AND NOT v_is_driver THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
    SELECT rec.portal_user_id, 'ride_booking_cancelled', 'A rider cancelled', 'ایک مسافر نے بکنگ منسوخ کر دی',
      'A seat booking for ' || r.origin || ' → ' || r.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' was cancelled'
        || (CASE WHEN v_is_ghost THEN ' (the route never departed).' WHEN v_late AND v_refund_pct = 0 THEN ' (late — no refund).' WHEN v_late THEN ' (late — ' || round(v_refund_pct) || '% refund).' ELSE '.' END),
      to_char(b.travel_date, 'DD Mon YYYY') || ' کو ' || COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کی ایک نشست کی بکنگ منسوخ کر دی گئی'
        || (CASE WHEN v_is_ghost THEN ' (سفر کبھی روانہ نہیں ہوا)۔' WHEN v_late AND v_refund_pct = 0 THEN ' (تاخیر سے — کوئی واپسی نہیں)۔' WHEN v_late THEN ' (تاخیر سے — ' || round(v_refund_pct) || '% واپسی)۔' ELSE '۔' END),
      '/portal/fleet/bookings?route=' || r.id, v.tenant_id
    FROM fleet_ops_recipients(r.id) rec;
  ELSE
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (b.portal_user_id, 'ride_booking_cancelled', 'Your booking was cancelled',
      'Your seat booking for ' || r.origin || ' → ' || r.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' was cancelled.'
        || COALESCE(' ' || trim(p_reason), ''), '/accounts');
  END IF;

  RETURN jsonb_build_object('status', 'cancelled', 'was_late', v_late, 'refund_pct', v_refund_pct, 'reversed', b.status = 'confirmed' AND v_refund_pct > 0);
END;
$function$;

create or replace function public.ride_booking_cancellation_quote(p_booking_id uuid)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE
  b ride_bookings%ROWTYPE; r vehicle_routes%ROWTYPE;
  v_portal_user_id uuid := current_portal_user_id();
  v_departure timestamptz; v_hours_before numeric; v_has_tiers boolean;
  v_refund_pct numeric := 100;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM vehicle_routes WHERE id = b.route_id;
  IF NOT (
    (v_portal_user_id IS NOT NULL AND b.portal_user_id = v_portal_user_id)
    OR is_admin_of_vehicle_village(r.vehicle_id, 'post_transactions')
    OR can_manage_vehicle(r.vehicle_id)
  ) THEN
    RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001';
  END IF;

  IF b.status != 'confirmed' THEN
    RETURN jsonb_build_object('refund_pct', 100, 'refund_amount_pkr', b.total_amount_pkr, 'total_amount_pkr', b.total_amount_pkr);
  END IF;

  v_departure := (b.travel_date + COALESCE(r.departure_time, '00:00'::time)) AT TIME ZONE 'Asia/Karachi';
  SELECT EXISTS(SELECT 1 FROM route_refund_tiers WHERE route_id = r.id) INTO v_has_tiers;
  IF v_has_tiers THEN
    v_hours_before := extract(epoch FROM (v_departure - now())) / 3600;
    v_refund_pct := COALESCE(
      (SELECT refund_pct FROM route_refund_tiers WHERE route_id = r.id AND min_hours_before_departure <= v_hours_before ORDER BY min_hours_before_departure DESC LIMIT 1),
      0
    );
  ELSE
    v_refund_pct := CASE WHEN v_departure - now() < interval '2 hours' THEN 0 ELSE 100 END;
  END IF;

  RETURN jsonb_build_object('refund_pct', v_refund_pct, 'refund_amount_pkr', round(b.total_amount_pkr * v_refund_pct / 100, 2), 'total_amount_pkr', b.total_amount_pkr);
END;
$function$;

-- ============================================================
-- S7. record_vehicle_cash_remittance let any fleet_staff (the driver
-- who owes the cash included) record any amount as "remitted" with no
-- receiver or confirmation.
-- ============================================================

create or replace function public.record_vehicle_cash_remittance(p_vehicle_id uuid, p_amount_pkr numeric, p_note text DEFAULT NULL::text)
 returns uuid language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_portal_user_id uuid := current_portal_user_id(); v_id uuid; v_role varchar;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  SELECT fs.role INTO v_role FROM vehicles veh JOIN fleet_staff fs ON fs.fleet_id = veh.fleet_id
    WHERE veh.id = p_vehicle_id AND fs.portal_user_id = v_portal_user_id;
  IF NOT (can_administer_vehicle(p_vehicle_id) OR v_role = 'accountant') THEN
    RAISE EXCEPTION 'Only the owner, fleet manager or accountant can record a cash remittance.' USING ERRCODE = 'P0001';
  END IF;
  IF p_amount_pkr IS NULL OR p_amount_pkr <= 0 THEN RAISE EXCEPTION 'Enter a real amount.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO vehicle_cash_remittances (vehicle_id, amount_pkr, note, recorded_by_portal_user_id)
  VALUES (p_vehicle_id, p_amount_pkr, nullif(trim(coalesce(p_note, '')), ''), v_portal_user_id)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

-- ============================================================
-- S8/S9. is_my_counter_or_admin treated a NULL counter_id as "every
-- counter" for anyone, not just owner/fleet_manager; counter sales and
-- cancellations lost their counter lock and fleet-match checks.
-- ============================================================

-- is_my_counter_or_admin's old single-arg shape could never tell which
-- fleet a NULL target counter belonged to, which is exactly how it
-- ended up always returning true for a NULL counter_id regardless of
-- caller. All 4 real callers already resolve the fleet before calling
-- this, so the fix takes it explicitly: owner or fleet_manager pass for
-- any counter (including a NULL one, e.g. a driver-direct sale with no
-- physical counter); every other role (terminal_staff, accountant,
-- driver) only passes for their own exact assigned counter, never via
-- a NULL match on either side.
drop function if exists public.is_my_counter_or_admin(uuid);

create or replace function public.is_my_counter_or_admin(p_counter_id uuid, p_fleet_id uuid)
 returns boolean language sql stable security definer set search_path to 'public'
as $function$
  SELECT
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
    OR EXISTS (
      SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id()
        AND fs.role = 'fleet_manager'
    )
    OR (p_counter_id IS NOT NULL AND EXISTS (
      SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id()
        AND fs.counter_id = p_counter_id
    ));
$function$;

create or replace function public.board_manual_ticket(p_id uuid, p_luggage_note character varying DEFAULT NULL::character varying)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  mb manual_ride_bookings%ROWTYPE; r vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
  v_fleet_staff fleet_staff%ROWTYPE; v_payroll_settings fleet_payroll_settings%ROWTYPE; v_commission_rate decimal;
  v_board_counter_id uuid;
BEGIN
  SELECT * INTO mb FROM manual_ride_bookings WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Ticket not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM vehicle_routes WHERE id = mb.route_id;
  IF NOT can_manage_vehicle(r.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  IF fleet_staff_accountant_blocked(r.vehicle_id) THEN RAISE EXCEPTION 'Accountants do not handle bookings on this fleet.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = r.vehicle_id;
  SELECT counter_id INTO v_board_counter_id FROM route_stops WHERE id = mb.board_stop_id;
  IF mb.board_stop_id IS NULL THEN v_board_counter_id := route_origin_counter_id(mb.route_id); END IF;
  IF NOT is_my_counter_or_admin(v_board_counter_id, v_vehicle.fleet_id) THEN RAISE EXCEPTION 'You can only board passengers at your own terminal.' USING ERRCODE = 'P0001'; END IF;
  IF mb.status != 'confirmed' THEN RAISE EXCEPTION 'This ticket is not valid for boarding.' USING ERRCODE = 'P0001'; END IF;
  IF mb.boarded_at IS NOT NULL THEN RAISE EXCEPTION 'This ticket has already boarded.' USING ERRCODE = 'P0001'; END IF;
  UPDATE manual_ride_bookings SET boarded_at = now(), luggage_note = COALESCE(nullif(trim(coalesce(p_luggage_note, '')), ''), luggage_note) WHERE id = p_id;

  SELECT * INTO v_payroll_settings FROM fleet_payroll_settings WHERE fleet_id = v_vehicle.fleet_id;
  IF FOUND AND v_payroll_settings.commission_eligibility = 'completed_journey' THEN
    SELECT * INTO v_fleet_staff FROM fleet_staff WHERE portal_user_id = mb.recorded_by_portal_user_id AND fleet_id = v_vehicle.fleet_id;
    IF FOUND THEN
      v_commission_rate := COALESCE(v_fleet_staff.commission_amount_pkr, v_payroll_settings.default_commission_per_seat_pkr);
      IF v_commission_rate IS NOT NULL AND v_commission_rate > 0 THEN
        INSERT INTO fleet_staff_commissions (fleet_staff_id, manual_ride_booking_id, seats, amount_pkr)
        VALUES (v_fleet_staff.id, p_id, mb.seats, v_commission_rate * mb.seats)
        ON CONFLICT (manual_ride_booking_id) DO NOTHING;
      END IF;
    END IF;
  END IF;
END;
$function$;

create or replace function public.mark_manual_ticket_no_show(p_id uuid, p_reason text DEFAULT NULL::text)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_route_id uuid; v_fleet_id uuid; v_vehicle_id uuid; v_board_stop_id uuid; v_board_counter_id uuid;
BEGIN
  SELECT route_id, board_stop_id INTO v_route_id, v_board_stop_id FROM manual_ride_bookings WHERE id = p_id AND status = 'confirmed' FOR UPDATE;
  IF v_route_id IS NULL THEN RAISE EXCEPTION 'Booking not found or not eligible for no-show.' USING ERRCODE = 'P0001'; END IF;
  SELECT vr.vehicle_id INTO v_vehicle_id FROM vehicle_routes vr WHERE vr.id = v_route_id;
  IF NOT can_manage_vehicle(v_vehicle_id) THEN
    RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001';
  END IF;
  IF fleet_staff_accountant_blocked(v_vehicle_id) THEN RAISE EXCEPTION 'Accountants do not handle bookings on this fleet.' USING ERRCODE = 'P0001'; END IF;
  SELECT v.fleet_id INTO v_fleet_id FROM vehicles v WHERE v.id = v_vehicle_id;
  SELECT counter_id INTO v_board_counter_id FROM route_stops WHERE id = v_board_stop_id;
  IF v_board_stop_id IS NULL THEN v_board_counter_id := route_origin_counter_id(v_route_id); END IF;
  IF NOT is_my_counter_or_admin(v_board_counter_id, v_fleet_id) THEN RAISE EXCEPTION 'You can only manage passengers at your own terminal.' USING ERRCODE = 'P0001'; END IF;

  UPDATE manual_ride_bookings SET status = 'no_show' WHERE id = p_id;
  DELETE FROM ride_booking_seat_numbers WHERE manual_ride_booking_id = p_id;
  UPDATE fleet_staff_commissions SET status = 'reversed', reversed_at = now() WHERE manual_ride_booking_id = p_id AND status = 'earned';

  IF v_fleet_id IS NOT NULL THEN
    PERFORM log_fleet_action(v_fleet_id, 'manual_booking_no_show', jsonb_build_object('manual_ride_booking_id', p_id, 'reason', p_reason));
  END IF;
END;
$function$;

create or replace function public.correct_manual_booking(p_id uuid, p_passenger_name character varying, p_passenger_mobile character varying DEFAULT NULL::character varying, p_board_stop_id uuid DEFAULT NULL::uuid, p_alight_stop_id uuid DEFAULT NULL::uuid, p_total_amount_pkr numeric DEFAULT NULL::numeric)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  mb manual_ride_bookings%ROWTYPE;
  r vehicle_routes%ROWTYPE;
  v vehicles%ROWTYPE;
  v_new_name varchar := trim(coalesce(p_passenger_name, ''));
  v_new_mobile varchar := nullif(trim(coalesce(p_passenger_mobile, '')), '');
  v_changes jsonb := '[]'::jsonb;
  v_lo int; v_hi int; v_sn int; v_seat_numbers int[];
  v_old_commission numeric; v_new_commission numeric; v_commission_pct numeric; v_commission_delta numeric;
  v_commission_account uuid; v_vehicle_account uuid;
BEGIN
  SELECT * INTO mb FROM manual_ride_bookings WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM vehicle_routes WHERE id = mb.route_id;
  IF NOT can_manage_vehicle(r.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  IF fleet_staff_accountant_blocked(r.vehicle_id) THEN RAISE EXCEPTION 'Accountants do not handle bookings on this fleet.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v FROM vehicles WHERE id = r.vehicle_id;
  IF NOT is_my_counter_or_admin(mb.counter_id, v.fleet_id) THEN RAISE EXCEPTION 'You can only manage bookings sold at your own terminal.' USING ERRCODE = 'P0001'; END IF;
  IF mb.status != 'confirmed' THEN RAISE EXCEPTION 'This booking can no longer be corrected.' USING ERRCODE = 'P0001'; END IF;
  -- "available until boarding" (Rizwan's words) -- once boarded, a name/
  -- fare/stop correction can no longer change what already happened.
  IF mb.boarded_at IS NOT NULL THEN RAISE EXCEPTION 'This passenger has already boarded.' USING ERRCODE = 'P0001'; END IF;

  IF v_new_name = '' THEN RAISE EXCEPTION 'Enter the passenger''s name.' USING ERRCODE = 'P0001'; END IF;
  IF p_total_amount_pkr IS NULL OR p_total_amount_pkr < 0 THEN RAISE EXCEPTION 'Enter the fare collected.' USING ERRCODE = 'P0001'; END IF;

  IF p_board_stop_id IS DISTINCT FROM mb.board_stop_id OR p_alight_stop_id IS DISTINCT FROM mb.alight_stop_id THEN
    v_lo := seat_stop_order(p_board_stop_id, -1);
    v_hi := seat_stop_order(p_alight_stop_id, 2000000000);
    SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) INTO v_seat_numbers
      FROM ride_booking_seat_numbers sn WHERE sn.manual_ride_booking_id = p_id;
    IF v_seat_numbers IS NOT NULL THEN
      DELETE FROM ride_booking_seat_numbers WHERE manual_ride_booking_id = p_id;
      FOREACH v_sn IN ARRAY v_seat_numbers LOOP
        PERFORM assert_seat_segment_free(mb.route_id, mb.travel_date, mb.direction, v_sn, v_lo, v_hi);
        INSERT INTO ride_booking_seat_numbers (manual_ride_booking_id, route_id, travel_date, direction, seat_number, board_order, alight_order)
        VALUES (p_id, mb.route_id, mb.travel_date, mb.direction, v_sn, v_lo, v_hi);
      END LOOP;
    END IF;
  END IF;

  IF v_new_name IS DISTINCT FROM mb.passenger_name THEN
    v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'passenger_name', 'old', mb.passenger_name, 'new', v_new_name));
  END IF;
  IF v_new_mobile IS DISTINCT FROM mb.passenger_mobile THEN
    v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'passenger_mobile', 'old', mb.passenger_mobile, 'new', v_new_mobile));
  END IF;
  IF p_board_stop_id IS DISTINCT FROM mb.board_stop_id THEN
    v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'board_stop_id', 'old', mb.board_stop_id, 'new', p_board_stop_id));
  END IF;
  IF p_alight_stop_id IS DISTINCT FROM mb.alight_stop_id THEN
    v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'alight_stop_id', 'old', mb.alight_stop_id, 'new', p_alight_stop_id));
  END IF;
  IF p_total_amount_pkr IS DISTINCT FROM mb.total_amount_pkr THEN
    v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'total_amount_pkr', 'old', mb.total_amount_pkr, 'new', p_total_amount_pkr));
  END IF;

  IF jsonb_array_length(v_changes) = 0 THEN RETURN; END IF;

  UPDATE manual_ride_bookings SET
    passenger_name = v_new_name, passenger_mobile = v_new_mobile,
    board_stop_id = p_board_stop_id, alight_stop_id = p_alight_stop_id,
    total_amount_pkr = p_total_amount_pkr
  WHERE id = p_id;

  IF p_total_amount_pkr IS DISTINCT FROM mb.total_amount_pkr AND mb.commission_voucher_id IS NOT NULL THEN
    SELECT amount_pkr INTO v_old_commission FROM vouchers WHERE id = mb.commission_voucher_id AND reversed_by_voucher_id IS NULL;
    IF FOUND THEN
      v_commission_pct := vehicle_commission_pct(v.vehicle_type, r.classification);
      v_new_commission := round(p_total_amount_pkr * v_commission_pct / 100, 2);
      v_commission_delta := v_new_commission - v_old_commission;
      IF v_commission_delta != 0 THEN
        v_vehicle_account := ensure_vehicle_account(v.id);
        SELECT id INTO v_commission_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-4050' AND tenant_id = v.tenant_id;
        INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
        VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
          'Fare correction adjustment — ' || r.origin || ' → ' || r.destination || ' counter ticket ' || COALESCE(mb.ticket_no, mb.id::text),
          abs(v_commission_delta),
          CASE WHEN v_commission_delta > 0 THEN v_commission_account ELSE v_vehicle_account END,
          CASE WHEN v_commission_delta > 0 THEN v_vehicle_account ELSE v_commission_account END,
          v.owner_name);
      END IF;
    END IF;
  END IF;

  PERFORM log_fleet_action(v.fleet_id, 'manual_booking_corrected', jsonb_build_object('manual_ride_booking_id', p_id, 'ticket_no', mb.ticket_no, 'changes', v_changes));
END;
$function$;

create or replace function public.reschedule_manual_booking(p_id uuid, p_new_travel_date date, p_seat_numbers integer[] DEFAULT NULL::integer[])
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE mb manual_ride_bookings%ROWTYPE; r vehicle_routes%ROWTYPE; v vehicles%ROWTYPE; v_available int; v_weekday int; v_lo int; v_hi int; v_sn int;
BEGIN
  SELECT * INTO mb FROM manual_ride_bookings WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM vehicle_routes WHERE id = mb.route_id;
  IF NOT can_manage_vehicle(r.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  IF fleet_staff_accountant_blocked(r.vehicle_id) THEN RAISE EXCEPTION 'Accountants do not handle bookings on this fleet.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v FROM vehicles WHERE id = r.vehicle_id;
  IF NOT is_my_counter_or_admin(mb.counter_id, v.fleet_id) THEN RAISE EXCEPTION 'You can only manage bookings sold at your own terminal.' USING ERRCODE = 'P0001'; END IF;
  IF mb.status != 'confirmed' THEN RAISE EXCEPTION 'This booking can no longer be rescheduled.' USING ERRCODE = 'P0001'; END IF;
  IF p_new_travel_date < (now() AT TIME ZONE 'Asia/Karachi')::date THEN RAISE EXCEPTION 'Pick a date in the future.' USING ERRCODE = 'P0001'; END IF;

  v_weekday := extract(dow FROM p_new_travel_date)::int;
  IF NOT (v_weekday = ANY(r.days_of_week)) THEN RAISE EXCEPTION 'This route does not run on that day.' USING ERRCODE = 'P0001'; END IF;

  v_available := route_seats_available(mb.route_id, p_new_travel_date);
  IF mb.seats > v_available THEN RAISE EXCEPTION 'Only % seat(s) left on that date.', v_available USING ERRCODE = 'P0001'; END IF;

  UPDATE manual_ride_bookings SET travel_date = p_new_travel_date WHERE id = p_id;

  v_lo := seat_stop_order(mb.board_stop_id, -1);
  v_hi := seat_stop_order(mb.alight_stop_id, 2000000000);

  IF p_seat_numbers IS NOT NULL THEN
    IF array_length(p_seat_numbers, 1) IS DISTINCT FROM mb.seats THEN
      RAISE EXCEPTION 'Pick exactly % seat(s).', mb.seats USING ERRCODE = 'P0001';
    END IF;
    IF EXISTS (SELECT 1 FROM unnest(p_seat_numbers) sn WHERE sn < 1 OR sn > route_effective_seats_for_date(mb.route_id, p_new_travel_date)) THEN
      RAISE EXCEPTION 'That seat doesn''t exist on this vehicle.' USING ERRCODE = 'P0001';
    END IF;
    DELETE FROM ride_booking_seat_numbers WHERE manual_ride_booking_id = p_id;
    FOREACH v_sn IN ARRAY (SELECT array_agg(x ORDER BY x) FROM unnest(p_seat_numbers) x) LOOP
      PERFORM assert_seat_segment_free(mb.route_id, p_new_travel_date, 'outbound', v_sn, v_lo, v_hi);
      INSERT INTO ride_booking_seat_numbers (manual_ride_booking_id, route_id, travel_date, direction, seat_number, board_order, alight_order)
      VALUES (p_id, mb.route_id, p_new_travel_date, 'outbound', v_sn, v_lo, v_hi);
    END LOOP;
  ELSE
    PERFORM assert_seat_segment_free(mb.route_id, p_new_travel_date, 'outbound', sn.seat_number, v_lo, v_hi)
      FROM ride_booking_seat_numbers sn WHERE sn.manual_ride_booking_id = p_id ORDER BY sn.seat_number;
    UPDATE ride_booking_seat_numbers SET travel_date = p_new_travel_date WHERE manual_ride_booking_id = p_id;
  END IF;
END;
$function$;

create or replace function public.cancel_manual_booking(p_id uuid, p_reason text DEFAULT NULL::text)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  v_booking manual_ride_bookings%ROWTYPE;
  v_fleet_id uuid;
  v_role varchar;
  v_commission_voucher vouchers%ROWTYPE;
  v_reversal_id uuid;
  v_quote jsonb;
  v_refund_pct numeric;
  v_refund_amount numeric;
BEGIN
  SELECT * INTO v_booking FROM manual_ride_bookings WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.id = v_booking.route_id AND can_manage_vehicle(vr.vehicle_id)) THEN
    RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001';
  END IF;
  SELECT v.fleet_id INTO v_fleet_id FROM vehicle_routes vr JOIN vehicles v ON v.id = vr.vehicle_id WHERE vr.id = v_booking.route_id;
  SELECT fs.role INTO v_role FROM fleet_staff fs WHERE fs.fleet_id = v_fleet_id AND fs.portal_user_id = current_portal_user_id();

  -- S8 fix: accountants never cancel sales they could also be settling
  -- the books for; a terminal_staff may only cancel their own counter's
  -- sale, not any counter fleet-wide.
  IF v_role = 'accountant' THEN
    RAISE EXCEPTION 'An accountant cannot cancel a counter booking — ask the owner, fleet manager or that counter''s staff.' USING ERRCODE = 'P0001';
  END IF;
  IF v_role = 'terminal_staff' AND NOT is_my_counter_or_admin(v_booking.counter_id, v_fleet_id) THEN
    RAISE EXCEPTION 'You can only cancel bookings sold at your own counter.' USING ERRCODE = 'P0001';
  END IF;
  IF v_booking.status = 'cancelled' THEN RAISE EXCEPTION 'This booking is already cancelled.' USING ERRCODE = 'P0001'; END IF;

  v_quote := manual_booking_cancellation_quote(p_id);
  v_refund_pct := (v_quote->>'refund_pct')::numeric;
  v_refund_amount := (v_quote->>'refund_amount_pkr')::numeric;

  UPDATE manual_ride_bookings SET status = 'cancelled', cancelled_at = now(), cancellation_reason = nullif(trim(coalesce(p_reason, '')), ''),
    is_late_cancellation = v_refund_pct < 100, refund_pct = v_refund_pct, refund_amount_pkr = v_refund_amount
  WHERE id = p_id;
  DELETE FROM ride_booking_seat_numbers WHERE manual_ride_booking_id = p_id;

  IF v_booking.commission_voucher_id IS NOT NULL THEN
    SELECT * INTO v_commission_voucher FROM vouchers WHERE id = v_booking.commission_voucher_id;
    IF FOUND AND v_commission_voucher.reversed_by_voucher_id IS NULL AND v_refund_pct > 0 THEN
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name, reverses_voucher_id, reversal_reason)
      VALUES (v_commission_voucher.system, v_commission_voucher.voucher_type, (now() AT TIME ZONE 'Asia/Karachi')::date,
        (CASE WHEN v_refund_pct < 100 THEN round(v_refund_pct) || '% reversal of ' ELSE 'Reversal of ' END) || COALESCE(v_commission_voucher.voucher_no, 'voucher') || ' — counter booking cancelled',
        round(v_commission_voucher.amount_pkr * v_refund_pct / 100, 2), v_commission_voucher.to_account_id, v_commission_voucher.from_account_id, v_commission_voucher.party_name,
        v_commission_voucher.id, COALESCE(nullif(trim(p_reason), ''), 'Counter booking cancelled') || CASE WHEN v_refund_pct < 100 THEN ' (' || round(v_refund_pct) || '% refund)' ELSE '' END)
      RETURNING id INTO v_reversal_id;
      IF v_refund_pct = 100 THEN
        UPDATE vouchers SET reversed_by_voucher_id = v_reversal_id WHERE id = v_commission_voucher.id;
      END IF;
    END IF;
  END IF;

  PERFORM log_fleet_action(v_fleet_id, 'manual_booking_cancelled', jsonb_build_object(
    'booking_id', p_id, 'ticket_no', v_booking.ticket_no, 'refund_pct', v_refund_pct, 'reason', p_reason
  ));

  RETURN jsonb_build_object('refund_pct', v_refund_pct, 'refund_amount_pkr', v_refund_amount, 'is_late_cancellation', v_refund_pct < 100);
END;
$function$;

create or replace function public.record_luggage_booking(p_route_id uuid, p_travel_date date, p_sender_name character varying, p_receiver_name character varying, p_receiver_mobile character varying, p_description text, p_fare_pkr numeric, p_counter_id uuid DEFAULT NULL::uuid, p_sender_mobile character varying DEFAULT NULL::character varying, p_payment_method character varying DEFAULT 'cash'::character varying)
 returns uuid language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_portal_user_id uuid := current_portal_user_id(); v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE; v_id uuid;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_manage_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;
  IF p_counter_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM fleet_counters WHERE id = p_counter_id AND fleet_id = v_vehicle.fleet_id) THEN
    RAISE EXCEPTION 'That counter is not part of this vehicle''s fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF trim(coalesce(p_sender_name, '')) = '' OR trim(coalesce(p_receiver_name, '')) = '' OR trim(coalesce(p_receiver_mobile, '')) = '' THEN
    RAISE EXCEPTION 'Sender name, receiver name and receiver mobile are required.' USING ERRCODE = 'P0001';
  END IF;
  IF trim(coalesce(p_description, '')) = '' THEN RAISE EXCEPTION 'Describe what''s being sent.' USING ERRCODE = 'P0001'; END IF;
  IF p_fare_pkr IS NULL OR p_fare_pkr < 0 THEN RAISE EXCEPTION 'Enter the fare collected.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO route_luggage_bookings (route_id, counter_id, recorded_by_portal_user_id, travel_date, sender_name, sender_mobile, receiver_name, receiver_mobile, description, fare_pkr, payment_method)
  VALUES (p_route_id, p_counter_id, v_portal_user_id, p_travel_date, trim(p_sender_name), nullif(trim(coalesce(p_sender_mobile, '')), ''), trim(p_receiver_name), trim(p_receiver_mobile), trim(p_description), p_fare_pkr, p_payment_method)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

create or replace function public.submit_route_driver_handover(p_route_id uuid, p_travel_date date, p_direction character varying, p_amount_pkr numeric, p_received_by_counter_id uuid DEFAULT NULL::uuid, p_note text DEFAULT NULL::text)
 returns uuid language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE; v_id uuid;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_manage_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;
  IF p_received_by_counter_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM fleet_counters WHERE id = p_received_by_counter_id AND fleet_id = v_vehicle.fleet_id) THEN
    RAISE EXCEPTION 'That counter is not part of this vehicle''s fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF p_direction NOT IN ('outbound', 'return') THEN RAISE EXCEPTION 'Invalid direction.' USING ERRCODE = 'P0001'; END IF;
  IF p_amount_pkr IS NULL OR p_amount_pkr <= 0 THEN RAISE EXCEPTION 'Enter a real amount.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO route_driver_cash_handovers (route_id, travel_date, direction, amount_pkr, received_by_counter_id, note, recorded_by, status)
  VALUES (p_route_id, p_travel_date, p_direction, p_amount_pkr, p_received_by_counter_id, nullif(trim(coalesce(p_note, '')), ''), current_portal_user_id(), 'pending')
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

create or replace function public.record_manual_return_booking(p_route_id uuid, p_travel_date date, p_seats integer, p_passenger_name character varying, p_total_amount_pkr numeric DEFAULT NULL::numeric, p_counter_id uuid DEFAULT NULL::uuid, p_passenger_mobile character varying DEFAULT NULL::character varying, p_payment_method character varying DEFAULT 'cash'::character varying, p_board_stop_id uuid DEFAULT NULL::uuid, p_seat_numbers integer[] DEFAULT NULL::integer[], p_emergency_contact_phone character varying DEFAULT NULL::character varying, p_passengers jsonb DEFAULT NULL::jsonb, p_outbound_leg_of uuid DEFAULT NULL::uuid, p_discount_pct numeric DEFAULT 0, p_discount_value numeric DEFAULT 0)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE; v_vehicle_kind varchar;
  v_stop route_stops%ROWTYPE; v_forward_fraction numeric; v_weekday int; v_available int;
  v_total decimal; v_id uuid; v_ticket_no varchar;
  v_passenger jsonb; v_paid_idx int := 0;
  v_sn int;
  v_board_city varchar; v_origin_city varchar;
  v_commission_pct decimal; v_commission_amount decimal; v_commission_account uuid; v_vehicle_account uuid; v_commission_voucher_id uuid;
  v_grace_minutes numeric; v_departure timestamptz;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_manage_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  IF NOT v_route.is_two_way THEN RAISE EXCEPTION 'This route does not run a separate return leg.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  -- S8 fix: a terminal_staff may only sell at their own counter.
  IF NOT is_my_counter_or_admin(p_counter_id, v_vehicle.fleet_id) THEN
    RAISE EXCEPTION 'You can only sell at your own counter.' USING ERRCODE = 'P0001';
  END IF;

  IF p_discount_pct < 0 OR p_discount_pct > 100 THEN RAISE EXCEPTION 'Discount percentage must be between 0 and 100.' USING ERRCODE = 'P0001'; END IF;
  IF p_discount_value < 0 THEN RAISE EXCEPTION 'Discount amount cannot be negative.' USING ERRCODE = 'P0001'; END IF;

  v_weekday := extract(dow FROM p_travel_date)::int;
  IF NOT (v_weekday = ANY(COALESCE(v_route.return_days_of_week, v_route.days_of_week))) THEN
    RAISE EXCEPTION 'The return leg does not run on that day.' USING ERRCODE = 'P0001';
  END IF;

  IF p_travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date
     AND v_route.return_departure_time IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM route_runs WHERE route_id = p_route_id AND direction = 'return' AND (started_at AT TIME ZONE 'Asia/Karachi')::date = p_travel_date)
  THEN
    SELECT COALESCE(value::numeric, 15) INTO v_grace_minutes FROM site_settings WHERE key = 'ghost_departure_grace_minutes' LIMIT 1;
    v_departure := (p_travel_date + v_route.return_departure_time) AT TIME ZONE 'Asia/Karachi';
    IF now() > v_departure + (v_grace_minutes * interval '1 minute') THEN
      RAISE EXCEPTION 'This return trip has not started and is past its %-minute selling window — reassign it from Dispatch, or confirm the bus genuinely departed first.', v_grace_minutes USING ERRCODE = 'P0001';
    END IF;
  END IF;

  IF p_counter_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM fleet_counters WHERE id = p_counter_id AND fleet_id = v_vehicle.fleet_id) THEN
    RAISE EXCEPTION 'That counter is not part of this vehicle''s fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF p_seats IS NULL OR p_seats <= 0 THEN RAISE EXCEPTION 'Enter at least one seat.' USING ERRCODE = 'P0001'; END IF;
  IF trim(coalesce(p_passenger_name, '')) = '' THEN RAISE EXCEPTION 'Enter the passenger''s name.' USING ERRCODE = 'P0001'; END IF;

  IF p_outbound_leg_of IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id
      WHERE mb.id = p_outbound_leg_of AND mb.direction = 'outbound' AND mb.return_leg_of IS NULL AND can_manage_vehicle(vr.vehicle_id)
    ) THEN
      RAISE EXCEPTION 'The outbound booking for this return leg was not found.' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  IF p_board_stop_id IS NOT NULL THEN
    SELECT * INTO v_stop FROM route_stops WHERE id = p_board_stop_id AND route_id = p_route_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real stop on this route.' USING ERRCODE = 'P0001'; END IF;
    v_forward_fraction := 1 - route_fraction_remaining(p_route_id, v_stop.lat, v_stop.lng);
  ELSE
    v_forward_fraction := 1;
  END IF;

  IF v_route.fare_mode = 'terminal_zone' THEN
    IF p_board_stop_id IS NOT NULL THEN
      SELECT fc.city INTO v_board_city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.id = p_board_stop_id;
    ELSE
      SELECT fc.city INTO v_board_city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.route_id = p_route_id ORDER BY rs.stop_order DESC LIMIT 1;
    END IF;
    SELECT fc.city INTO v_origin_city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.route_id = p_route_id ORDER BY rs.stop_order ASC LIMIT 1;
    v_total := COALESCE(p_total_amount_pkr, route_zone_fare_by_city(p_route_id, v_board_city, v_origin_city) * p_seats);
  ELSE
    v_total := COALESCE(p_total_amount_pkr, round(coalesce(v_route.fare_per_seat_pkr, 0) * p_seats * v_forward_fraction));
  END IF;
  v_total := GREATEST(0, round(v_total * (1 - p_discount_pct / 100.0) - p_discount_value));
  IF v_total IS NULL OR v_total < 0 THEN RAISE EXCEPTION 'Enter the fare collected.' USING ERRCODE = 'P0001'; END IF;

  v_available := return_seats_available(p_route_id, p_travel_date);
  IF p_seats > v_available THEN RAISE EXCEPTION 'Only % seat(s) left on the return leg for that date.', v_available USING ERRCODE = 'P0001'; END IF;

  SELECT vc.vehicle_kind INTO v_vehicle_kind FROM vehicle_categories vc WHERE vc.id = v_vehicle.category_id;
  IF v_vehicle_kind = 'van' THEN
    IF p_seat_numbers IS NULL OR array_length(p_seat_numbers, 1) IS DISTINCT FROM p_seats THEN
      RAISE EXCEPTION 'Pick exactly % seat(s).', p_seats USING ERRCODE = 'P0001';
    END IF;
    IF EXISTS (SELECT 1 FROM unnest(p_seat_numbers) sn WHERE sn < 1 OR sn > route_effective_seats_for_date(p_route_id, p_travel_date)) THEN
      RAISE EXCEPTION 'That seat doesn''t exist on this vehicle.' USING ERRCODE = 'P0001';
    END IF;
  ELSIF p_seat_numbers IS NOT NULL THEN
    RAISE EXCEPTION 'This vehicle doesn''t use seat numbers.' USING ERRCODE = 'P0001';
  END IF;

  v_ticket_no := generate_ticket_no();

  INSERT INTO manual_ride_bookings (
    route_id, counter_id, recorded_by_portal_user_id, travel_date, seats, passenger_name, passenger_mobile, board_stop_id,
    total_amount_pkr, payment_method, ticket_no, emergency_contact_phone, direction, return_leg_of, discount_pct, discount_value
  )
  VALUES (
    p_route_id, p_counter_id, v_portal_user_id, p_travel_date, p_seats, trim(p_passenger_name), nullif(trim(coalesce(p_passenger_mobile, '')), ''), p_board_stop_id,
    v_total, p_payment_method, v_ticket_no, nullif(trim(coalesce(p_emergency_contact_phone, '')), ''), 'return', p_outbound_leg_of, p_discount_pct, p_discount_value
  )
  RETURNING id INTO v_id;

  IF p_seat_numbers IS NOT NULL THEN
    FOREACH v_sn IN ARRAY (SELECT array_agg(x ORDER BY x) FROM unnest(p_seat_numbers) x) LOOP
      PERFORM assert_seat_segment_free(p_route_id, p_travel_date, 'return', v_sn, -1, 2000000000);
      INSERT INTO ride_booking_seat_numbers (manual_ride_booking_id, route_id, travel_date, direction, seat_number, board_order, alight_order)
      VALUES (v_id, p_route_id, p_travel_date, 'return', v_sn, -1, 2000000000);
    END LOOP;
  END IF;

  IF p_passengers IS NOT NULL THEN
    FOR v_passenger IN SELECT * FROM jsonb_array_elements(p_passengers) LOOP
      IF COALESCE((v_passenger->>'is_free_child')::boolean, false) THEN
        INSERT INTO manual_ride_booking_passengers (manual_ride_booking_id, full_name, gender, age, is_free_child, seat_number)
        VALUES (v_id, v_passenger->>'full_name', nullif(v_passenger->>'gender', ''), (v_passenger->>'age')::int, true, NULL);
      ELSE
        v_paid_idx := v_paid_idx + 1;
        INSERT INTO manual_ride_booking_passengers (manual_ride_booking_id, full_name, gender, age, is_free_child, seat_number)
        VALUES (v_id, v_passenger->>'full_name', nullif(v_passenger->>'gender', ''), (v_passenger->>'age')::int, false,
          CASE WHEN p_seat_numbers IS NOT NULL AND array_length(p_seat_numbers, 1) >= v_paid_idx THEN p_seat_numbers[v_paid_idx] ELSE NULL END);
      END IF;
    END LOOP;
  END IF;

  IF v_vehicle.commission_mode != 'monthly_lumpsum' THEN
    v_commission_pct := vehicle_commission_pct(v_vehicle.vehicle_type, v_route.classification);
    v_commission_amount := round(v_total * v_commission_pct / 100, 2);
    IF v_commission_amount > 0 THEN
      v_vehicle_account := ensure_vehicle_account(v_vehicle.id);
      SELECT id INTO v_commission_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-4050' AND tenant_id = v_vehicle.tenant_id;
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
      VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
        'Marketplace commission — ' || v_route.destination || ' → ' || v_route.origin || ' return counter seat sale (ticket ' || v_ticket_no || ')',
        v_commission_amount, v_commission_account, v_vehicle_account, v_vehicle.owner_name)
      RETURNING id INTO v_commission_voucher_id;
      UPDATE manual_ride_bookings SET commission_voucher_id = v_commission_voucher_id WHERE id = v_id;
      PERFORM check_seller_balance_notify('vehicle', v_vehicle.id);
    END IF;
  END IF;

  RETURN jsonb_build_object('id', v_id, 'ticket_no', v_ticket_no, 'total_amount_pkr', v_total);
END;
$function$;

-- ============================================================
-- S10. fleet_search_bookings accepted a client-supplied p_counter_id,
-- so a terminal_staff could pass NULL and see every passenger fleet-wide
-- instead of being forced to their own counter.
-- ============================================================

create or replace function public.fleet_search_bookings(p_fleet_id uuid, p_query text DEFAULT NULL::text, p_travel_date date DEFAULT NULL::date, p_status text DEFAULT NULL::text, p_route_id uuid DEFAULT NULL::uuid, p_counter_id uuid DEFAULT NULL::uuid, p_this_month boolean DEFAULT false)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
declare
  v_result jsonb; v_q text := nullif(trim(coalesce(p_query, '')), '');
  v_month_start timestamptz := date_trunc('month', (now() at time zone 'Asia/Karachi')) at time zone 'Asia/Karachi';
  v_month_end timestamptz := (date_trunc('month', (now() at time zone 'Asia/Karachi')) + interval '1 month') at time zone 'Asia/Karachi';
  v_role varchar; v_my_counter_id uuid; v_effective_counter_id uuid;
begin
  if not (exists (select 1 from fleets f where f.id = p_fleet_id and f.owning_portal_user_id = current_portal_user_id())
      or exists (select 1 from fleet_staff fs where fs.fleet_id = p_fleet_id and fs.portal_user_id = current_portal_user_id())) then
    raise exception 'You do not manage this fleet.' using errcode = 'P0001';
  end if;

  select fs.role, fs.counter_id into v_role, v_my_counter_id from fleet_staff fs where fs.fleet_id = p_fleet_id and fs.portal_user_id = current_portal_user_id();

  -- S10 fix: terminal_staff can never widen past their own assigned
  -- counter, whatever the client sends.
  if v_role = 'terminal_staff' and v_my_counter_id is not null then
    v_effective_counter_id := v_my_counter_id;
  else
    v_effective_counter_id := p_counter_id;
  end if;

  select coalesce(jsonb_agg(row order by row->>'travel_date' desc), '[]'::jsonb) into v_result from (
    select jsonb_build_object(
      'id', mb.id, 'source', 'manual', 'passenger_name', mb.passenger_name, 'passenger_mobile', mb.passenger_mobile,
      'route_id', mb.route_id, 'origin', vr.origin, 'destination', vr.destination, 'owner_name', v.owner_name,
      'travel_date', mb.travel_date, 'seats', mb.seats, 'amount_pkr', mb.total_amount_pkr,
      'status', mb.status, 'payment_method', mb.payment_method, 'counter_id', mb.counter_id,
      'vehicle_id', v.id, 'is_van_kind', vc.vehicle_kind = 'van', 'total_seats', v.total_seats, 'is_sleeper', v.is_sleeper,
      'seat_numbers', (select array_agg(sn.seat_number order by sn.seat_number) from ride_booking_seat_numbers sn where sn.manual_ride_booking_id = mb.id),
      'ticket_no', mb.ticket_no, 'boarded_at', mb.boarded_at, 'vehicle_number', v.vehicle_number, 'service_code', vr.service_code,
      'emergency_contact_phone', mb.emergency_contact_phone, 'luggage_note', mb.luggage_note,
      'seat_accepted_at', null::timestamptz, 'dropped_off_at', mb.dropped_off_at,
      'board_stop_id', mb.board_stop_id, 'board_stop_label', bs.label, 'alight_stop_id', mb.alight_stop_id, 'alight_stop_label', als.label,
      'discount_pct', mb.discount_pct, 'discount_value', mb.discount_value,
      'cancellation_reason', mb.cancellation_reason, 'refund_pct', mb.refund_pct, 'refund_amount_pkr', mb.refund_amount_pkr, 'cancelled_at', mb.cancelled_at,
      'booked_by_name', rec.full_name, 'created_at', mb.created_at, 'return_leg_of', mb.return_leg_of
    ) as row
    from manual_ride_bookings mb join vehicle_routes vr on vr.id = mb.route_id join vehicles v on v.id = vr.vehicle_id
    left join vehicle_categories vc on vc.id = v.category_id
    left join route_stops bs on bs.id = mb.board_stop_id
    left join route_stops als on als.id = mb.alight_stop_id
    left join portal_users rec on rec.id = mb.recorded_by_portal_user_id
    where v.fleet_id = p_fleet_id
      and (v_effective_counter_id is null or mb.counter_id = v_effective_counter_id)
      and (v_role != 'terminal_staff' or mb.counter_id is not null)
      and (p_travel_date is null or mb.travel_date = p_travel_date)
      and (p_route_id is null or mb.route_id = p_route_id)
      and (not p_this_month or (mb.created_at >= v_month_start and mb.created_at < v_month_end))
      and (v_q is null or mb.passenger_name ilike '%' || v_q || '%' or mb.passenger_mobile ilike '%' || v_q || '%' or mb.ticket_no ilike '%' || v_q || '%')
      and (
        (p_status is null and mb.status = 'confirmed')
        or p_status = 'all'
        or (p_status = 'confirmed' and mb.status = 'confirmed')
        or (p_status = 'cancelled' and mb.status = 'cancelled')
        or (p_status = 'no_show' and mb.status = 'no_show')
      )

    union all

    select jsonb_build_object(
      'id', rb.id, 'source', 'app', 'passenger_name', pu.full_name, 'passenger_mobile', pu.mobile,
      'route_id', rb.route_id, 'origin', vr.origin, 'destination', vr.destination, 'owner_name', v.owner_name,
      'travel_date', rb.travel_date, 'seats', rb.seats, 'amount_pkr', rb.total_amount_pkr,
      'status', rb.status, 'payment_method', rb.announced_method, 'counter_id', null,
      'vehicle_id', v.id, 'is_van_kind', vc.vehicle_kind = 'van', 'total_seats', v.total_seats, 'is_sleeper', v.is_sleeper,
      'seat_numbers', (select array_agg(sn.seat_number order by sn.seat_number) from ride_booking_seat_numbers sn where sn.ride_booking_id = rb.id),
      'ticket_no', rb.ticket_no, 'boarded_at', rb.boarded_at, 'vehicle_number', v.vehicle_number, 'service_code', vr.service_code,
      'emergency_contact_phone', null, 'luggage_note', rb.luggage_note,
      'seat_accepted_at', rb.seat_accepted_at, 'dropped_off_at', rb.dropped_off_at,
      'board_stop_id', rb.board_stop_id, 'board_stop_label', bs.label, 'alight_stop_id', rb.alight_stop_id, 'alight_stop_label', als.label,
      'discount_pct', null::numeric, 'discount_value', null::numeric,
      'cancellation_reason', rb.cancellation_reason, 'refund_pct', rb.refund_pct, 'refund_amount_pkr', rb.refund_amount_pkr, 'cancelled_at', rb.cancelled_at,
      'booked_by_name', null::text, 'created_at', rb.created_at, 'return_leg_of', null::uuid
    ) as row
    from ride_bookings rb join vehicle_routes vr on vr.id = rb.route_id join vehicles v on v.id = vr.vehicle_id
    left join vehicle_categories vc on vc.id = v.category_id
    join portal_users pu on pu.id = rb.portal_user_id
    left join route_stops bs on bs.id = rb.board_stop_id
    left join route_stops als on als.id = rb.alight_stop_id
    where v.fleet_id = p_fleet_id
      and v_role != 'terminal_staff'
      and p_counter_id is null
      and (p_travel_date is null or rb.travel_date = p_travel_date)
      and (p_route_id is null or rb.route_id = p_route_id)
      and (not p_this_month or (rb.created_at >= v_month_start and rb.created_at < v_month_end))
      and (v_q is null or pu.full_name ilike '%' || v_q || '%' or pu.mobile ilike '%' || v_q || '%' or rb.ticket_no ilike '%' || v_q || '%')
      and (
        (p_status is null and rb.status in ('announced', 'confirmed'))
        or p_status = 'all'
        or (p_status = 'confirmed' and rb.status = 'confirmed')
        or (p_status = 'pending' and rb.status = 'announced')
        or (p_status = 'cancelled' and rb.status in ('cancelled', 'rejected'))
        or (p_status = 'no_show' and rb.status = 'no_show')
      )
  ) rows;
  return v_result;
end;
$function$;

-- ============================================================
-- S4. Password-reset codes (portal + admin) had no attempt limit at
-- all -- a 6-digit code could be brute-forced within its own expiry
-- window. New table backs a hashed, attempt-capped, rate-limited code
-- for both flows, reusing the 1212 QA-login pattern.
-- ============================================================

create table verification_codes (
  id uuid primary key default gen_random_uuid(),
  purpose text not null,
  account_type text not null check (account_type in ('portal_user', 'admin_user')),
  account_id uuid not null,
  code_hash text not null,
  request_ip text,
  attempts int not null default 0,
  used_at timestamptz,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null
);
alter table verification_codes enable row level security;
create index verification_codes_account_idx on verification_codes (purpose, account_type, account_id, created_at desc);
create index verification_codes_ip_idx on verification_codes (request_ip, created_at desc);
