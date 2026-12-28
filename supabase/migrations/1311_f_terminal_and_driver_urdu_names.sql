-- Part F remainder (Dec 28 continuation order): "Terminal heading
-- 'Peshawar · GT Road Terminal' ... in English" and "driver names
-- English (needs Urdu display name fields)".
--
-- Checked live first: fleet_counters.city_ur/name_ur (1146/1244) are
-- fully populated for every real terminal, including Peshawar
-- ('پشاور' / 'جی ٹی روڈ ٹرمینل') -- confirmed via a live read-only
-- query. This was never a missing-data problem. The real bug is in
-- fleet_terminal_schedule (true-latest: 1203, confirmed via the
-- corrected `basename | sort -n` check) -- it never selected city_ur/
-- name_ur at all, so terminal-schedule/page.tsx's own
-- `${city} · ${name}` heading had nothing to fall back to even though
-- the data was sitting right there. Same gap for route origin_ur/
-- destination_ur, which vehicle_routes already carries.

CREATE OR REPLACE FUNCTION public.fleet_terminal_schedule(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT (EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id())) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(row ORDER BY terminal_city, terminal_name, sort_time) FROM (
      SELECT jsonb_build_object(
        'stop_id', rs.id, 'counter_id', rs.counter_id, 'terminal_city', fc.city, 'terminal_name', fc.name,
        'terminal_city_ur', fc.city_ur, 'terminal_name_ur', fc.name_ur,
        'arrival_time', rs.arrival_time, 'departure_time', rs.departure_time, 'stop_order', rs.stop_order,
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'origin_ur', vr.origin_ur, 'destination_ur', vr.destination_ur,
        'is_two_way', vr.is_two_way,
        'days_of_week', vr.days_of_week, 'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type
      ) AS row, fc.city AS terminal_city, fc.name AS terminal_name, COALESCE(rs.arrival_time, rs.departure_time, '00:00'::time) AS sort_time
      FROM route_stops rs
      JOIN fleet_counters fc ON fc.id = rs.counter_id
      JOIN vehicle_routes vr ON vr.id = rs.route_id
      JOIN vehicles v ON v.id = vr.vehicle_id
      WHERE v.fleet_id = p_fleet_id AND vr.is_active AND v.is_active

      UNION ALL

      SELECT jsonb_build_object(
        'stop_id', 'origin-' || vr.id, 'counter_id', fc.id, 'terminal_city', fc.city, 'terminal_name', fc.name,
        'terminal_city_ur', fc.city_ur, 'terminal_name_ur', fc.name_ur,
        'arrival_time', NULL, 'departure_time', vr.departure_time, 'stop_order', -1,
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'origin_ur', vr.origin_ur, 'destination_ur', vr.destination_ur,
        'is_two_way', vr.is_two_way,
        'days_of_week', vr.days_of_week, 'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type
      ) AS row, fc.city AS terminal_city, fc.name AS terminal_name, COALESCE(vr.departure_time, '00:00'::time) AS sort_time
      FROM vehicle_routes vr
      JOIN vehicles v ON v.id = vr.vehicle_id
      JOIN fleet_counters fc ON fc.fleet_id = v.fleet_id AND lower(fc.city) = lower(vr.origin)
      WHERE v.fleet_id = p_fleet_id AND vr.is_active AND v.is_active
        AND NOT EXISTS (SELECT 1 FROM route_stops rs2 WHERE rs2.route_id = vr.id AND rs2.counter_id = fc.id)
        AND (SELECT count(*) FROM fleet_counters fc3 WHERE fc3.fleet_id = v.fleet_id AND lower(fc3.city) = lower(vr.origin)) = 1

      UNION ALL

      SELECT jsonb_build_object(
        'stop_id', 'dest-' || vr.id, 'counter_id', fc.id, 'terminal_city', fc.city, 'terminal_name', fc.name,
        'terminal_city_ur', fc.city_ur, 'terminal_name_ur', fc.name_ur,
        'arrival_time', CASE WHEN NOT vr.is_two_way THEN vr.departure_time ELSE NULL END,
        'departure_time', CASE WHEN vr.is_two_way THEN vr.return_departure_time ELSE NULL END, 'stop_order', 1000001,
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'origin_ur', vr.origin_ur, 'destination_ur', vr.destination_ur,
        'is_two_way', vr.is_two_way,
        'days_of_week', vr.days_of_week, 'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type
      ) AS row, fc.city AS terminal_city, fc.name AS terminal_name, COALESCE(vr.return_departure_time, vr.departure_time, '00:00'::time) AS sort_time
      FROM vehicle_routes vr
      JOIN vehicles v ON v.id = vr.vehicle_id
      JOIN fleet_counters fc ON fc.fleet_id = v.fleet_id AND lower(fc.city) = lower(vr.destination)
      WHERE v.fleet_id = p_fleet_id AND vr.is_active AND v.is_active
        AND NOT EXISTS (SELECT 1 FROM route_stops rs2 WHERE rs2.route_id = vr.id AND rs2.counter_id = fc.id)
        AND (SELECT count(*) FROM fleet_counters fc3 WHERE fc3.fleet_id = v.fleet_id AND lower(fc3.city) = lower(vr.destination)) = 1
    ) sub
  ), '[]'::jsonb);
END;
$function$;

-- "Driver names English (needs Urdu display name fields)" — no such
-- field exists anywhere in the schema today, confirmed via grep. Real
-- backfill (an actual Urdu spelling per driver) is data entry, not
-- engineering — same reasoning already applied to fleet_counters'
-- own Ur columns (1146's own comment: "the column existing doesn't
-- give any row an Urdu value — that's manual data entry"). Adding the
-- column and a real way to set it; not inventing translated names for
-- existing drivers.
ALTER TABLE portal_users ADD COLUMN IF NOT EXISTS full_name_ur varchar;

CREATE OR REPLACE FUNCTION public.set_my_full_name_ur(p_full_name_ur varchar) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_portal_user_id uuid := current_portal_user_id();
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  UPDATE portal_users SET full_name_ur = NULLIF(trim(coalesce(p_full_name_ur, '')), '') WHERE id = v_portal_user_id;
END;
$$;
GRANT EXECUTE ON FUNCTION set_my_full_name_ur(varchar) TO authenticated;

-- Fleet owner/manager can also set it on a driver's behalf from the
-- driver profile screen, same as license/CNIC/home terminal there.
-- Reproducing set_fleet_driver_profile/fleet_driver_profile's own
-- true-latest bodies (1183 / 1305) with one additive trailing param
-- each -- no signature drop, same pattern as 987/895 earlier tonight.
CREATE OR REPLACE FUNCTION public.set_fleet_driver_profile(
  p_fleet_staff_id uuid, p_license_number varchar DEFAULT NULL, p_license_expiry date DEFAULT NULL,
  p_cnic_number varchar DEFAULT NULL, p_home_terminal_id uuid DEFAULT NULL, p_photo_url text DEFAULT NULL,
  p_full_name_ur varchar DEFAULT NULL
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_fleet_id uuid; v_portal_user_id uuid;
BEGIN
  SELECT fleet_id, portal_user_id INTO v_fleet_id, v_portal_user_id FROM fleet_staff WHERE id = p_fleet_staff_id;
  IF v_fleet_id IS NULL OR NOT fleet_viewer_is_owner_or_fleet_manager(v_fleet_id) THEN
    RAISE EXCEPTION 'You do not manage this driver.' USING ERRCODE = 'P0001';
  END IF;
  IF p_home_terminal_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM fleet_counters WHERE id = p_home_terminal_id AND fleet_id = v_fleet_id) THEN
    RAISE EXCEPTION 'Unknown home terminal.' USING ERRCODE = 'P0001';
  END IF;

  UPDATE fleet_staff SET
    license_number = COALESCE(nullif(trim(p_license_number), ''), license_number),
    license_expiry = COALESCE(p_license_expiry, license_expiry),
    cnic_number = COALESCE(nullif(trim(p_cnic_number), ''), cnic_number),
    home_terminal_id = COALESCE(p_home_terminal_id, home_terminal_id),
    photo_url = COALESCE(nullif(trim(p_photo_url), ''), photo_url)
  WHERE id = p_fleet_staff_id;

  IF nullif(trim(p_full_name_ur), '') IS NOT NULL THEN
    UPDATE portal_users SET full_name_ur = trim(p_full_name_ur) WHERE id = v_portal_user_id;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.fleet_driver_profile(p_fleet_staff_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_fleet_id uuid; v_portal_user_id uuid; v_is_owner boolean; v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_result jsonb;
BEGIN
  SELECT fleet_id, portal_user_id INTO v_fleet_id, v_portal_user_id FROM fleet_staff WHERE id = p_fleet_staff_id;
  IF v_fleet_id IS NULL THEN RAISE EXCEPTION 'Driver not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT (fleet_viewer_is_owner_or_fleet_manager(v_fleet_id) OR v_portal_user_id = current_portal_user_id()) THEN
    RAISE EXCEPTION 'You can only view your own driver profile.' USING ERRCODE = 'P0001';
  END IF;
  v_is_owner := EXISTS (SELECT 1 FROM fleets f WHERE f.id = v_fleet_id AND f.owning_portal_user_id = current_portal_user_id());

  SELECT jsonb_build_object(
    'full_name', pu.full_name, 'full_name_ur', pu.full_name_ur, 'mobile', pu.mobile, 'photo_url', fs.photo_url,
    'license_number', fs.license_number, 'license_expiry', fs.license_expiry,
    'license_status', CASE
      WHEN fs.license_expiry IS NULL THEN 'none'
      WHEN fs.license_expiry < v_today THEN 'expired'
      WHEN fs.license_expiry <= v_today + 30 THEN 'expiring_soon'
      ELSE 'valid' END,
    'cnic_number', CASE WHEN v_is_owner THEN fs.cnic_number ELSE NULL END,
    'home_terminal', (SELECT jsonb_build_object('id', fc.id, 'name', fc.name, 'city', fc.city) FROM fleet_counters fc WHERE fc.id = fs.home_terminal_id),
    'rating', (SELECT jsonb_build_object('average', round(avg(stars), 1), 'count', count(*)) FROM ratings WHERE target_party_type = 'portal_user' AND target_party_id = v_portal_user_id),
    'duty_shifts', COALESCE((SELECT jsonb_agg(jsonb_build_object(
      'vehicle_number', v.vehicle_number, 'route_label', vr.origin || ' → ' || vr.destination,
      'shift_start', ds.shift_start, 'shift_end', ds.shift_end
    ) ORDER BY ds.shift_start DESC) FROM (
      SELECT * FROM driver_duty_shifts WHERE fleet_staff_id = p_fleet_staff_id ORDER BY shift_start DESC LIMIT 15
    ) ds LEFT JOIN vehicles v ON v.id = ds.vehicle_id LEFT JOIN vehicle_routes vr ON vr.id = ds.route_id), '[]'::jsonb),
    'duty_hours_this_month', COALESCE((
      SELECT round(sum(extract(epoch FROM (COALESCE(shift_end, now()) - shift_start)) / 3600)::numeric, 1)
      FROM driver_duty_shifts WHERE fleet_staff_id = p_fleet_staff_id AND shift_start >= date_trunc('month', v_today)
    ), 0),
    'trips_count', (SELECT count(*) FROM driver_duty_shifts WHERE fleet_staff_id = p_fleet_staff_id AND shift_end IS NOT NULL)
  ) INTO v_result
  FROM fleet_staff fs JOIN portal_users pu ON pu.id = fs.portal_user_id
  WHERE fs.id = p_fleet_staff_id;

  RETURN v_result;
END;
$$;
