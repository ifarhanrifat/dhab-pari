-- Dec 24 review, Plan 4, item 4.4: "A profile for each driver."
-- fleet_staff already carries license_number, license_expiry,
-- cnic_number, home_terminal_id and photo_url (893) -- but nothing
-- ever read or wrote most of them: my_fleet_drivers (a co-driver
-- picker, not a profile) surfaces license fields only, and there was
-- no page or RPC to set any of them, nor one to see duty hours, trips
-- or rating. driver_duty_shifts (941) is reused as both the duty-hours
-- and trip-history source -- there's no separate per-driver trip log
-- in this schema, and a shift (one continuous spell on one
-- vehicle/route) is the honest unit here. ratings already supports
-- target_party_type='portal_user', used by riders rating a driver.

CREATE OR REPLACE FUNCTION public.fleet_driver_roster(p_fleet_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $function$
DECLARE v_result jsonb;
BEGIN
  IF NOT (EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id())) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(row ORDER BY row->>'vehicle_number'), '[]'::jsonb) INTO v_result FROM (
    SELECT jsonb_build_object(
      'vehicle_id', v.id, 'vehicle_number', v.vehicle_number, 'owner_name', v.owner_name, 'owner_mobile', v.owner_mobile, 'vehicle_type', v.vehicle_type,
      'fleet_staff_id', fs.id,
      'status', CASE WHEN active.id IS NOT NULL THEN 'on_trip' ELSE 'free' END,
      'active_route', CASE WHEN active.id IS NOT NULL THEN jsonb_build_object('origin', avr.origin, 'destination', avr.destination, 'started_at', active.started_at) ELSE NULL END,
      'free_at_station', CASE WHEN active.id IS NULL THEN COALESCE(last_run.city, home.origin) ELSE NULL END
    ) AS row
    FROM vehicles v
    LEFT JOIN fleet_staff fs ON fs.portal_user_id = v.portal_user_id AND fs.fleet_id = p_fleet_id
    LEFT JOIN LATERAL (
      SELECT rr.id, rr.started_at, rr.route_id FROM route_runs rr JOIN vehicle_routes vr2 ON vr2.id = rr.route_id
      WHERE vr2.vehicle_id = v.id AND rr.ended_at IS NULL ORDER BY rr.started_at DESC LIMIT 1
    ) active ON true
    LEFT JOIN vehicle_routes avr ON avr.id = active.route_id
    LEFT JOIN LATERAL (
      SELECT CASE WHEN rr.direction = 'outbound' THEN vr3.destination ELSE vr3.origin END AS city
      FROM route_runs rr JOIN vehicle_routes vr3 ON vr3.id = rr.route_id
      WHERE vr3.vehicle_id = v.id AND rr.ended_at IS NOT NULL ORDER BY rr.ended_at DESC LIMIT 1
    ) last_run ON true
    LEFT JOIN LATERAL (
      SELECT origin FROM vehicle_routes WHERE vehicle_id = v.id AND is_active ORDER BY created_at LIMIT 1
    ) home ON true
    WHERE v.fleet_id = p_fleet_id
  ) rows;
  RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_fleet_driver_profile(
  p_fleet_staff_id uuid, p_license_number varchar DEFAULT NULL, p_license_expiry date DEFAULT NULL,
  p_cnic_number varchar DEFAULT NULL, p_home_terminal_id uuid DEFAULT NULL, p_photo_url text DEFAULT NULL
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_fleet_id uuid;
BEGIN
  SELECT fleet_id INTO v_fleet_id FROM fleet_staff WHERE id = p_fleet_staff_id;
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
END;
$$;

CREATE OR REPLACE FUNCTION public.fleet_driver_profile(p_fleet_staff_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_fleet_id uuid; v_portal_user_id uuid; v_is_owner boolean; v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_result jsonb;
BEGIN
  SELECT fleet_id, portal_user_id INTO v_fleet_id, v_portal_user_id FROM fleet_staff WHERE id = p_fleet_staff_id;
  IF v_fleet_id IS NULL OR NOT (
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = v_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
    OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = v_fleet_id AND fs.portal_user_id = current_portal_user_id())
  ) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;
  v_is_owner := EXISTS (SELECT 1 FROM fleets f WHERE f.id = v_fleet_id AND f.owning_portal_user_id = current_portal_user_id());

  SELECT jsonb_build_object(
    'full_name', pu.full_name, 'mobile', pu.mobile, 'photo_url', fs.photo_url,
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
