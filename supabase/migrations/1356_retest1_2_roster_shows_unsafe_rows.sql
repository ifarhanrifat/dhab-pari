-- Dec 29 live retest, item 1.2 (continued from 1355): "Existing roster
-- is still unsafe and unflagged. The rules only run on new
-- assignments." 1355 gave the two-driver gate a real day-specific
-- co-driver to check; this migration makes the roster itself SHOW the
-- gap, on every row, not just the ones someone happens to re-save --
-- real asks: a red "دوسرا ڈرائیور چاہیے" chip when route_requires_
-- second_driver and no effective co-driver resolves for that day, and
-- a rest-rule warning on any row whose effective driver OR co-driver
-- doesn't have the 10h gap (driver_min_rest_hours) before/after
-- another duty -- exactly the two real rows the retest named (QA
-- Driver Bus One Dec 29 then Dec 31; QA Driver Coaster Three Dec 30
-- 3pm then Dec 31 2pm) are expected to light up once applied.
--
-- fleet_route_roster (true-latest: 1173) RETURNS jsonb (a single jsonb
-- array value, not RETURNS TABLE) -- adding keys to the objects inside
-- it is not a row-type change, so plain CREATE OR REPLACE is safe, no
-- DROP needed (unlike 1347's RETURNS TABLE case earlier tonight).
--
-- Read-only checks, once applied:
--   select jsonb_pretty(fleet_route_roster('0ad2186e-6cd6-4369-81f2-74bda2d30558'::uuid, '2026-12-29'::date, '2027-01-02'::date));
--   (expect requires_second_driver=true, co_driver_fleet_staff_id populated or null, and rest_violation=true on
--   QA Driver Bus One's Dec 29/Dec 31 rows and QA Driver Coaster Three's Dec 30/Dec 31 rows.)
--
-- Retest item 4.1 (same session, later pass): origin/destination had
-- no _ur counterpart at all here either -- roster rows could never
-- have shown anything but English. Added to both legs below.

-- ════════════════════════════════════════════════════════════════
-- route_day_has_rest_violation: pure read-only check, same conflict
-- scan set_route_day_driver (1341/1354/1355) already runs before
-- blocking a write, reused here just to report, never to block.
-- Checks both tiers effective_route_co_driver's own resolution
-- already folds together (day-specific override and the route's
-- static default), so this doesn't need its own separate static-field
-- branch the way 1354's original loop did.
-- ════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.route_day_has_rest_violation(p_route_id uuid, p_date date, p_fleet_staff_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_fleet_id uuid; v_route vehicle_routes%ROWTYPE;
  v_new_start numeric; v_new_end numeric; v_existing_start numeric; v_existing_end numeric;
  v_rest_min numeric; v_other_staff uuid; v_other_co_staff uuid; r record;
BEGIN
  IF p_fleet_staff_id IS NULL THEN RETURN false; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  SELECT v.fleet_id INTO v_fleet_id FROM vehicles v WHERE v.id = v_route.vehicle_id;
  SELECT COALESCE((SELECT value::numeric FROM site_settings WHERE key = 'driver_min_rest_hours' LIMIT 1), 10) * 60 INTO v_rest_min;
  SELECT * INTO v_new_start, v_new_end FROM route_busy_window(v_route.departure_time, v_route.return_departure_time, v_route.route_duration_min);

  FOR r IN
    SELECT vr2.id, vr2.departure_time, vr2.return_departure_time, vr2.route_duration_min, d.day_offset, (p_date + d.day_offset) AS r_date
    FROM vehicle_routes vr2 JOIN vehicles v2 ON v2.id = vr2.vehicle_id
    CROSS JOIN (VALUES (-3), (-2), (-1), (0), (1), (2), (3)) AS d(day_offset)
    WHERE v2.fleet_id = v_fleet_id AND vr2.is_active AND vr2.departure_time IS NOT NULL
      AND (vr2.id != p_route_id OR (p_date + d.day_offset) != p_date)
      AND extract(dow FROM (p_date + d.day_offset))::int = ANY(vr2.days_of_week)
  LOOP
    SELECT eff.fleet_staff_id INTO v_other_staff FROM effective_route_driver(r.id, r.r_date) eff;
    SELECT eff2.fleet_staff_id INTO v_other_co_staff FROM effective_route_co_driver(r.id, r.r_date) eff2;
    IF v_other_staff = p_fleet_staff_id OR v_other_co_staff = p_fleet_staff_id THEN
      SELECT * INTO v_existing_start, v_existing_end FROM route_busy_window(r.departure_time, r.return_departure_time, r.route_duration_min);
      v_existing_start := v_existing_start + r.day_offset * 1440;
      v_existing_end := v_existing_end + r.day_offset * 1440;
      IF v_new_start < v_existing_end + v_rest_min AND v_existing_start < v_new_end + v_rest_min THEN
        RETURN true;
      END IF;
    END IF;
  END LOOP;
  RETURN false;
END;
$function$;
REVOKE ALL ON FUNCTION public.route_day_has_rest_violation(uuid, date, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.route_day_has_rest_violation(uuid, date, uuid) TO authenticated;

-- ════════════════════════════════════════════════════════════════
-- fleet_route_roster: every output row gains requires_second_driver,
-- the resolved co-driver (fleet_staff_id/name/via, same shape as the
-- existing primary-driver fields), and rest_violation. Every existing
-- key and the two UNION ALL branches' own shape are otherwise
-- untouched, copied verbatim from 1173.
-- ════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.fleet_route_roster(p_fleet_id uuid, p_date_from date, p_date_to date)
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
  IF p_date_to - p_date_from > 60 THEN RAISE EXCEPTION 'Pick a range of at most 60 days.' USING ERRCODE = 'P0001'; END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(row ORDER BY (row->>'the_date')::date, row->>'departure_time') FROM (
      SELECT jsonb_build_object(
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'origin_ur', vr.origin_ur, 'destination_ur', vr.destination_ur, 'departure_time', vr.departure_time,
        'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type,
        'the_date', d::date, 'is_return_leg', false,
        'driver_fleet_staff_id', eff.fleet_staff_id, 'driver_name', eff.driver_name, 'via', eff.via,
        'is_override', EXISTS (SELECT 1 FROM route_day_assignments a WHERE a.route_id = vr.id AND a.assignment_date = d::date),
        'override_note', (SELECT note FROM route_day_assignments a WHERE a.route_id = vr.id AND a.assignment_date = d::date),
        'driver_on_leave', eff.fleet_staff_id IS NOT NULL AND EXISTS (SELECT 1 FROM driver_leave dl WHERE dl.fleet_staff_id = eff.fleet_staff_id AND dl.leave_date = d::date),
        'duty_hours', round(((SELECT window_end_min FROM route_busy_window(vr.departure_time, vr.return_departure_time, vr.route_duration_min)) - (SELECT window_start_min FROM route_busy_window(vr.departure_time, vr.return_departure_time, vr.route_duration_min))) / 60.0, 1),
        'requires_second_driver', route_requires_second_driver(vr.id),
        'co_driver_fleet_staff_id', co_eff.fleet_staff_id, 'co_driver_name', co_eff.driver_name, 'co_driver_via', co_eff.via,
        'rest_violation', route_day_has_rest_violation(vr.id, d::date, eff.fleet_staff_id) OR route_day_has_rest_violation(vr.id, d::date, co_eff.fleet_staff_id)
      ) AS row
      FROM vehicle_routes vr
      JOIN vehicles v ON v.id = vr.vehicle_id
      CROSS JOIN generate_series(p_date_from, p_date_to, interval '1 day') d
      LEFT JOIN LATERAL effective_route_driver(vr.id, d::date) eff ON true
      LEFT JOIN LATERAL effective_route_co_driver(vr.id, d::date) co_eff ON true
      WHERE v.fleet_id = p_fleet_id AND vr.is_active AND v.is_active
        AND extract(dow FROM d)::int = ANY(vr.days_of_week)

      UNION ALL

      SELECT jsonb_build_object(
        'route_id', vr.id, 'origin', vr.destination, 'destination', vr.origin, 'origin_ur', vr.destination_ur, 'destination_ur', vr.origin_ur, 'departure_time', vr.return_departure_time,
        'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type,
        'the_date', d::date, 'is_return_leg', true,
        'driver_fleet_staff_id', eff.fleet_staff_id, 'driver_name', eff.driver_name, 'via', eff.via,
        'is_override', EXISTS (SELECT 1 FROM route_day_assignments a WHERE a.route_id = vr.id AND a.assignment_date = d::date),
        'override_note', (SELECT note FROM route_day_assignments a WHERE a.route_id = vr.id AND a.assignment_date = d::date),
        'driver_on_leave', eff.fleet_staff_id IS NOT NULL AND EXISTS (SELECT 1 FROM driver_leave dl WHERE dl.fleet_staff_id = eff.fleet_staff_id AND dl.leave_date = d::date),
        'duty_hours', round(((SELECT window_end_min FROM route_busy_window(vr.departure_time, vr.return_departure_time, vr.route_duration_min)) - (SELECT window_start_min FROM route_busy_window(vr.departure_time, vr.return_departure_time, vr.route_duration_min))) / 60.0, 1),
        'requires_second_driver', route_requires_second_driver(vr.id),
        'co_driver_fleet_staff_id', co_eff.fleet_staff_id, 'co_driver_name', co_eff.driver_name, 'co_driver_via', co_eff.via,
        'rest_violation', route_day_has_rest_violation(vr.id, d::date, eff.fleet_staff_id) OR route_day_has_rest_violation(vr.id, d::date, co_eff.fleet_staff_id)
      ) AS row
      FROM vehicle_routes vr
      JOIN vehicles v ON v.id = vr.vehicle_id
      CROSS JOIN generate_series(p_date_from, p_date_to, interval '1 day') d
      LEFT JOIN LATERAL effective_route_driver(vr.id, d::date) eff ON true
      LEFT JOIN LATERAL effective_route_co_driver(vr.id, d::date) co_eff ON true
      WHERE v.fleet_id = p_fleet_id AND vr.is_active AND v.is_active AND vr.is_two_way AND vr.return_departure_time IS NOT NULL
        AND extract(dow FROM d)::int = ANY(vr.return_days_of_week)
    ) rows
  ), '[]'::jsonb);
END;
$function$;
