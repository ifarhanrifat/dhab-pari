-- Dec 24 review, Plan 2, order 2, item 2.7: the roster already blocked
-- a driver being double-booked onto two OVERLAPPING routes on the same
-- date (set_route_day_driver's "Gap 1", migration 1163) but said
-- nothing about REST between two non-overlapping duties -- a driver
-- could finish a 24-hour trip and be rostered straight back onto
-- another one an hour later. Widens that same check into a minimum
-- rest gap (site_settings 'driver_min_rest_hours', default 8) either
-- side of the new duty, scanning the day before/of/after since a long
-- duty's busy window can run past midnight.
--
-- No parameter list change, so no DROP FUNCTION needed.

CREATE OR REPLACE FUNCTION public.set_route_day_driver(p_route_id uuid, p_date date, p_fleet_staff_id uuid, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_route vehicle_routes%ROWTYPE; v_fleet_id uuid; v_driver_portal_user_id uuid;
  v_new_start numeric; v_new_end numeric; v_existing_start numeric; v_existing_end numeric;
  v_other_staff uuid; r record;
  v_prev_fleet_staff_id uuid; v_prev_portal_user_id uuid; v_prev_name varchar;
  v_rest_min numeric;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF v_route.id IS NULL THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_administer_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  SELECT fleet_id INTO v_fleet_id FROM vehicles WHERE id = v_route.vehicle_id;

  IF p_fleet_staff_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM fleet_staff WHERE id = p_fleet_staff_id AND fleet_id = v_fleet_id AND role = 'driver') THEN
      RAISE EXCEPTION 'That staff member is not a driver on this fleet.' USING ERRCODE = 'P0001';
    END IF;

    SELECT COALESCE((SELECT value::numeric FROM site_settings WHERE key = 'driver_min_rest_hours' LIMIT 1), 8) * 60 INTO v_rest_min;

    -- 2.7, Dec 24 review: was a bare overlap check (new_start < existing_end
    -- AND existing_start < new_end); now also blocks a duty starting
    -- less than v_rest_min after another ends (or ending less than
    -- v_rest_min before another starts), by padding both windows with
    -- the rest requirement. Scans the day before/of/after p_date,
    -- shifting each candidate's window onto p_date's own timeline
    -- (day_offset * 1440) so a duty spanning midnight compares
    -- correctly either direction.
    -- A route's own next/previous scheduled occurrence is not a new
    -- conflict to introduce rest-checking against -- it's the route's
    -- existing recurring cadence, already running today under exactly
    -- this driver by default. Only check OTHER routes (vr2.id !=
    -- p_route_id), same exclusion the original overlap-only check
    -- used, just now scanned across the day before/of/after too.
    SELECT * INTO v_new_start, v_new_end FROM route_busy_window(v_route.departure_time, v_route.return_departure_time, v_route.route_duration_min);
    FOR r IN
      SELECT vr2.id, vr2.origin, vr2.destination, vr2.departure_time, vr2.return_departure_time, vr2.route_duration_min, d.day_offset, (p_date + d.day_offset) AS r_date
      FROM vehicle_routes vr2 JOIN vehicles v2 ON v2.id = vr2.vehicle_id
      CROSS JOIN (VALUES (-1), (0), (1)) AS d(day_offset)
      WHERE v2.fleet_id = v_fleet_id AND vr2.is_active AND vr2.departure_time IS NOT NULL
        AND vr2.id != p_route_id
        AND extract(dow FROM (p_date + d.day_offset))::int = ANY(vr2.days_of_week)
    LOOP
      SELECT eff.fleet_staff_id INTO v_other_staff FROM effective_route_driver(r.id, r.r_date) eff;
      IF v_other_staff = p_fleet_staff_id THEN
        SELECT * INTO v_existing_start, v_existing_end FROM route_busy_window(r.departure_time, r.return_departure_time, r.route_duration_min);
        v_existing_start := v_existing_start + r.day_offset * 1440;
        v_existing_end := v_existing_end + r.day_offset * 1440;
        IF v_new_start < v_existing_end + v_rest_min AND v_existing_start < v_new_end + v_rest_min THEN
          -- The window may be shifted by a negative day_offset (a
          -- candidate from the day before p_date), so %/24 on a plain
          -- floor-divided hour can go negative -- wrap it into [0,24)
          -- rather than letting lpad print e.g. "-1:00".
          RAISE EXCEPTION 'This driver needs at least %h rest around % → % on % (%–%) — pick a different driver, or a route further from that window.',
            round(v_rest_min / 60, 1), r.origin, r.destination, to_char(r.r_date, 'DD Mon'),
            lpad((((floor(v_existing_start / 60)::int % 24) + 24) % 24)::text, 2, '0') || ':' || lpad((((v_existing_start::int % 60) + 60) % 60)::text, 2, '0'),
            lpad((((floor(v_existing_end / 60)::int % 24) + 24) % 24)::text, 2, '0') || ':' || lpad((((v_existing_end::int % 60) + 60) % 60)::text, 2, '0')
            USING ERRCODE = 'P0001';
        END IF;
      END IF;
    END LOOP;
  END IF;

  SELECT fleet_staff_id, portal_user_id, driver_name INTO v_prev_fleet_staff_id, v_prev_portal_user_id, v_prev_name
  FROM effective_route_driver(p_route_id, p_date);

  INSERT INTO route_day_assignments (route_id, assignment_date, fleet_staff_id, note, created_by)
  VALUES (p_route_id, p_date, p_fleet_staff_id, nullif(trim(coalesce(p_note, '')), ''), current_portal_user_id())
  ON CONFLICT (route_id, assignment_date) DO UPDATE SET fleet_staff_id = excluded.fleet_staff_id, note = excluded.note, created_by = excluded.created_by, created_at = now();

  IF v_prev_fleet_staff_id IS NOT NULL AND v_prev_fleet_staff_id IS DISTINCT FROM p_fleet_staff_id AND v_prev_portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_prev_portal_user_id, 'route_day_unassigned', 'Removed from a job',
      'آپ کی ڈیوٹی سے ہٹا دیا گیا',
      v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(p_date, 'DD Mon') || ' is no longer your job — it has been given to someone else.',
      v_route.origin || ' → ' || v_route.destination || ' بتاریخ ' || to_char(p_date, 'DD Mon') || ' اب آپ کی ذمہ داری نہیں رہی — یہ کسی اور کو دے دی گئی ہے۔',
      '/portal/drive');
  END IF;

  IF p_fleet_staff_id IS NOT NULL THEN
    SELECT portal_user_id INTO v_driver_portal_user_id FROM fleet_staff WHERE id = p_fleet_staff_id;
    IF v_driver_portal_user_id IS NOT NULL THEN
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
      VALUES (v_driver_portal_user_id, 'route_day_assigned', 'New job on your calendar',
        'آپ کے کیلنڈر میں نئی ڈیوٹی',
        v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(p_date, 'DD Mon') || '.',
        v_route.origin || ' → ' || v_route.destination || ' بتاریخ ' || to_char(p_date, 'DD Mon') || '۔',
        '/portal/drive');
    END IF;
  END IF;
END;
$function$;

-- 2.7, part 2: "offer a second driver for trips over 12 hours" -- the
-- roster page's own reassign panel needs each duty's real span to
-- surface that nudge; fleet_route_roster never returned route_
-- duration_min/return_departure_time at all, so there was no way for
-- the frontend to compute it without a second round trip per row.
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
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'departure_time', vr.departure_time,
        'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type,
        'the_date', d::date, 'is_return_leg', false,
        'driver_fleet_staff_id', eff.fleet_staff_id, 'driver_name', eff.driver_name, 'via', eff.via,
        'is_override', EXISTS (SELECT 1 FROM route_day_assignments a WHERE a.route_id = vr.id AND a.assignment_date = d::date),
        'override_note', (SELECT note FROM route_day_assignments a WHERE a.route_id = vr.id AND a.assignment_date = d::date),
        'driver_on_leave', eff.fleet_staff_id IS NOT NULL AND EXISTS (SELECT 1 FROM driver_leave dl WHERE dl.fleet_staff_id = eff.fleet_staff_id AND dl.leave_date = d::date),
        'duty_hours', round(((SELECT window_end_min FROM route_busy_window(vr.departure_time, vr.return_departure_time, vr.route_duration_min)) - (SELECT window_start_min FROM route_busy_window(vr.departure_time, vr.return_departure_time, vr.route_duration_min))) / 60.0, 1)
      ) AS row
      FROM vehicle_routes vr
      JOIN vehicles v ON v.id = vr.vehicle_id
      CROSS JOIN generate_series(p_date_from, p_date_to, interval '1 day') d
      LEFT JOIN LATERAL effective_route_driver(vr.id, d::date) eff ON true
      WHERE v.fleet_id = p_fleet_id AND vr.is_active AND v.is_active
        AND extract(dow FROM d)::int = ANY(vr.days_of_week)

      UNION ALL

      SELECT jsonb_build_object(
        'route_id', vr.id, 'origin', vr.destination, 'destination', vr.origin, 'departure_time', vr.return_departure_time,
        'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type,
        'the_date', d::date, 'is_return_leg', true,
        'driver_fleet_staff_id', eff.fleet_staff_id, 'driver_name', eff.driver_name, 'via', eff.via,
        'is_override', EXISTS (SELECT 1 FROM route_day_assignments a WHERE a.route_id = vr.id AND a.assignment_date = d::date),
        'override_note', (SELECT note FROM route_day_assignments a WHERE a.route_id = vr.id AND a.assignment_date = d::date),
        'driver_on_leave', eff.fleet_staff_id IS NOT NULL AND EXISTS (SELECT 1 FROM driver_leave dl WHERE dl.fleet_staff_id = eff.fleet_staff_id AND dl.leave_date = d::date),
        'duty_hours', round(((SELECT window_end_min FROM route_busy_window(vr.departure_time, vr.return_departure_time, vr.route_duration_min)) - (SELECT window_start_min FROM route_busy_window(vr.departure_time, vr.return_departure_time, vr.route_duration_min))) / 60.0, 1)
      ) AS row
      FROM vehicle_routes vr
      JOIN vehicles v ON v.id = vr.vehicle_id
      CROSS JOIN generate_series(p_date_from, p_date_to, interval '1 day') d
      LEFT JOIN LATERAL effective_route_driver(vr.id, d::date) eff ON true
      WHERE v.fleet_id = p_fleet_id AND vr.is_active AND v.is_active AND vr.is_two_way AND vr.return_departure_time IS NOT NULL
        AND extract(dow FROM d)::int = ANY(vr.return_days_of_week)
    ) rows
  ), '[]'::jsonb);
END;
$function$;
