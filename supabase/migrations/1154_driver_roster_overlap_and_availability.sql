-- Applied live and verified 2026-12-23.
--
-- Job 3: driver roster. Audited what exists first — 942's Job Calendar
-- (route_day_assignments, driver_leave, effective_route_driver,
-- set_route_day_driver/clear_route_day_override, fleet_route_roster,
-- my_driver_job_calendar) already does almost all of this: plan ahead
-- which driver covers a route on a date, record leave, and see a
-- leave conflict. Three real gaps, not a rebuild:
--
-- 1. set_route_day_driver never checked whether the driver being
--    assigned is already covering a DIFFERENT route that overlaps in
--    time on the same date — it would happily double-book a driver
--    across two routes departing the same hour. Added the same
--    route_busy_window overlap check assert_no_route_conflict already
--    uses for vehicle-level conflicts, scoped to this driver across
--    every other active route in the fleet scheduled that day-of-week,
--    resolved through effective_route_driver so a same-day substitute
--    or an existing roster override both count as "already covering."
-- 2. No driver-centric "who's free on this date" view — fleet_route_
--    roster is route-centric (for each route, who's driving). The
--    frontend below computes it from data already being fetched
--    (fleet_route_roster + fleet_driver_leave_list + my_fleet_staff),
--    so no new read RPC is needed.
-- 3. set_route_day_driver's assignment notice was English-only, and
--    there was no notice at all when a driver was REMOVED from a
--    route+date (replaced by someone else, or cleared back to the
--    default driver). Added title_ur/body_ur, and a removal notice to
--    whoever held the slot before, in both functions.
--
-- Everything else (leave recording, the conflicts panel, the reassign
-- UI) is untouched and already live.

CREATE OR REPLACE FUNCTION set_route_day_driver(p_route_id uuid, p_date date, p_fleet_staff_id uuid, p_note text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_route vehicle_routes%ROWTYPE; v_fleet_id uuid; v_driver_portal_user_id uuid;
  v_new_start time; v_new_end time; v_existing_start time; v_existing_end time;
  v_other_staff uuid; r record;
  v_prev_fleet_staff_id uuid; v_prev_portal_user_id uuid; v_prev_name varchar;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF v_route.id IS NULL THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_administer_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  SELECT fleet_id INTO v_fleet_id FROM vehicles WHERE id = v_route.vehicle_id;

  IF p_fleet_staff_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM fleet_staff WHERE id = p_fleet_staff_id AND fleet_id = v_fleet_id AND role = 'driver') THEN
      RAISE EXCEPTION 'That staff member is not a driver on this fleet.' USING ERRCODE = 'P0001';
    END IF;

    -- Gap 1: block double-booking this driver across two overlapping
    -- routes on the same date. Same window math as
    -- assert_no_route_conflict (route_busy_window), but per-driver and
    -- resolved through effective_route_driver so a same-day substitute
    -- or an existing roster override on the OTHER route still counts.
    SELECT * INTO v_new_start, v_new_end FROM route_busy_window(v_route.departure_time, v_route.return_departure_time, v_route.route_duration_min);
    FOR r IN
      SELECT vr2.id, vr2.origin, vr2.destination, vr2.departure_time, vr2.return_departure_time, vr2.route_duration_min
      FROM vehicle_routes vr2 JOIN vehicles v2 ON v2.id = vr2.vehicle_id
      WHERE v2.fleet_id = v_fleet_id AND vr2.is_active AND vr2.id != p_route_id AND vr2.departure_time IS NOT NULL
        AND extract(dow FROM p_date)::int = ANY(vr2.days_of_week)
    LOOP
      SELECT eff.fleet_staff_id INTO v_other_staff FROM effective_route_driver(r.id, p_date) eff;
      IF v_other_staff = p_fleet_staff_id THEN
        SELECT * INTO v_existing_start, v_existing_end FROM route_busy_window(r.departure_time, r.return_departure_time, r.route_duration_min);
        IF v_new_start < v_existing_end AND v_existing_start < v_new_end THEN
          RAISE EXCEPTION 'This driver already covers % → % (%–%) on % — pick a different driver or a route outside that window.',
            r.origin, r.destination, to_char(v_existing_start, 'HH24:MI'), to_char(v_existing_end, 'HH24:MI'), to_char(p_date, 'DD Mon')
            USING ERRCODE = 'P0001';
        END IF;
      END IF;
    END LOOP;
  END IF;

  -- Gap 3 (removal half): whoever held this route+date slot before —
  -- an explicit override if one existed, else today's default/
  -- same-day-substitute driver — gets a removal notice if the new
  -- assignment hands it to someone else (or clears it to NULL).
  SELECT fleet_staff_id, portal_user_id, driver_name INTO v_prev_fleet_staff_id, v_prev_portal_user_id, v_prev_name
  FROM effective_route_driver(p_route_id, p_date);

  INSERT INTO route_day_assignments (route_id, assignment_date, fleet_staff_id, note, created_by)
  VALUES (p_route_id, p_date, p_fleet_staff_id, nullif(trim(coalesce(p_note, '')), ''), current_portal_user_id())
  ON CONFLICT (route_id, assignment_date) DO UPDATE SET fleet_staff_id = excluded.fleet_staff_id, note = excluded.note, created_by = excluded.created_by, created_at = now();

  -- Fixed in review, 2026-12-23: a notice insert must never be able to
  -- fail the whole assignment — a driver with no app account yet
  -- (fleet_staff can exist before signup completes) simply gets no
  -- notice instead of blocking the roster change.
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
$$;
REVOKE ALL ON FUNCTION set_route_day_driver(uuid, date, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION set_route_day_driver(uuid, date, uuid, text) TO authenticated;

CREATE OR REPLACE FUNCTION clear_route_day_override(p_route_id uuid, p_date date) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_vehicle_id uuid; v_removed route_day_assignments%ROWTYPE; v_removed_portal_user_id uuid; v_route vehicle_routes%ROWTYPE;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  v_vehicle_id := v_route.vehicle_id;
  IF v_vehicle_id IS NULL OR NOT can_administer_vehicle(v_vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v_removed FROM route_day_assignments WHERE route_id = p_route_id AND assignment_date = p_date;
  DELETE FROM route_day_assignments WHERE route_id = p_route_id AND assignment_date = p_date;

  -- Gap 3 (revert-to-default half): clearing an override that was
  -- actively covering a route removes that driver's job just as much
  -- as reassigning it does — same removal notice.
  IF v_removed.fleet_staff_id IS NOT NULL THEN
    SELECT portal_user_id INTO v_removed_portal_user_id FROM fleet_staff WHERE id = v_removed.fleet_staff_id;
    IF v_removed_portal_user_id IS NOT NULL THEN
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
      VALUES (v_removed_portal_user_id, 'route_day_unassigned', 'Removed from a job',
        'آپ کی ڈیوٹی سے ہٹا دیا گیا',
        v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(p_date, 'DD Mon') || ' is no longer your job — it reverted to the usual driver.',
        v_route.origin || ' → ' || v_route.destination || ' بتاریخ ' || to_char(p_date, 'DD Mon') || ' اب آپ کی ذمہ داری نہیں رہی — یہ معمول کے ڈرائیور کو واپس چلی گئی ہے۔',
        '/portal/drive');
    END IF;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION clear_route_day_override(uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION clear_route_day_override(uuid, date) TO authenticated;
