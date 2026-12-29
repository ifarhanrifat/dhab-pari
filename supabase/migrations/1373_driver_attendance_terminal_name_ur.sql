-- Dec 29 live finding: the driver "checked in at <terminal>" hint
-- (dr.attendanceCheckedInHint) stays in English in Urdu mode -- same
-- root cause 1311 already fixed for fleet_terminal_schedule and
-- route_stops' own counter label (fleet_counters.name_ur/city_ur are
-- populated for every real terminal, confirmed live back then):
-- my_driver_attendance_status never selected or returned them at all.
-- Same signature, no grant/REVOKE regression risk (932's own REVOKE
-- ALL FROM PUBLIC, anon / GRANT TO authenticated re-applied below
-- anyway, matching house convention for any touched function).

CREATE OR REPLACE FUNCTION my_driver_attendance_status(p_fleet_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_fs fleet_staff%ROWTYPE; v_open driver_attendance_log%ROWTYPE; v_counter fleet_counters%ROWTYPE;
BEGIN
  SELECT * INTO v_fs FROM fleet_staff WHERE fleet_id = p_fleet_id AND portal_user_id = current_portal_user_id();
  IF v_fs.id IS NULL THEN RAISE EXCEPTION 'You do not work at this fleet.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v_open FROM driver_attendance_log WHERE fleet_staff_id = v_fs.id AND check_out_at IS NULL ORDER BY check_in_at DESC LIMIT 1;
  IF v_fs.home_terminal_id IS NOT NULL THEN SELECT * INTO v_counter FROM fleet_counters WHERE id = v_fs.home_terminal_id; END IF;

  RETURN jsonb_build_object(
    'has_terminal', v_fs.home_terminal_id IS NOT NULL,
    'counter_city', v_counter.city, 'counter_name', v_counter.name,
    'counter_city_ur', v_counter.city_ur, 'counter_name_ur', v_counter.name_ur,
    'checked_in', v_open.id IS NOT NULL, 'since', v_open.check_in_at
  );
END;
$$;
REVOKE ALL ON FUNCTION my_driver_attendance_status(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION my_driver_attendance_status(uuid) TO authenticated;
