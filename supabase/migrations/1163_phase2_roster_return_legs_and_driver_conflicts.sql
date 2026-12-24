-- Phase 2 (Roster) of Rizwan's 2026-12-24 combined audit.
-- NOT YET APPLIED. Dry-run verified via rolled-back transactions only.
-- Do not run against the live database without an explicit go.
--
-- R1. The reported "QA Driver Coaster Three double-booked on two routes"
--     turned out to be a QA data artifact, not a real same-identity
--     double-booking: QA-922-TEST's vehicles.portal_user_id points at the
--     FLEET OWNER's own login (portal_user e48c45f4-...), whose full_name
--     happens to also read "QA Driver Coaster Three" — a different person
--     (and a different uuid) from the real registered driver on QA-COA-03
--     (portal_user 3c25f18f-...). Investigating it surfaced two real,
--     generally-applicable bugs, both fixed here:
--       (a) effective_route_driver()'s unregistered-default fallback
--           branch returns ANY portal_user's name sitting in
--           vehicles.portal_user_id, even when that person has no
--           fleet_staff(role='driver') row at all — so a vehicle whose
--           permanent-driver column points at a non-driver (the owner,
--           in this case) shows a confident name on every schedule/
--           dispatch/departures card while the Bus Management page's own
--           driver dropdown (which correctly requires role='driver')
--           shows "not assigned" for the same vehicle. Fixed by making
--           the fallback return NULL instead of a borrowed name — every
--           caller already does COALESCE(driver_name, vehicle.owner_name)
--           for display, so this doesn't regress any UI, it just stops
--           claiming a non-driver is "the driver."
--       (b) the overlap/clash check that blocks double-booking a driver
--           only exists on set_route_day_driver() (the per-date roster
--           override RPC) — set_vehicle_primary_driver() (the PERMANENT
--           default-driver RPC, used by the Bus Management page) never
--           checked for a conflict at all. A real double-booking made
--           through that screen would ship with zero warning. Fixed by
--           adding the same busy-window overlap check there too, at the
--           day-of-week level (a permanent assignment isn't date-
--           specific), via a new shared helper
--           assert_vehicle_driver_no_conflict().
--     Also found and fixed, independent of the above: route_busy_window()
--     returned a plain `time`, which wraps at 24h — any route with
--     route_duration_min >= 1440 (exactly QA-COA-03's shape, a 24h
--     Peshawar<->Karachi round trip) collapsed its real multi-day busy
--     span down to a fake few-hour window, which would silently miss a
--     genuine same-driver double-booking on a long route. Rewritten to
--     return numeric minutes-from-midnight (unbounded, no wraparound)
--     instead of `time`; set_route_day_driver() updated to match.
--     NOT attempted here: a conflict whose busy window spills into the
--     NEXT calendar day (e.g. a route starting 11pm day X and ending
--     6am day X+1) is still only checked against other routes running
--     on day X itself, not day X+1 — flagging as a known remaining gap,
--     out of scope for what was actually reported.
--
-- R2. fleet_route_roster() and my_driver_job_calendar() both filtered
--     purely on vr.days_of_week and always emitted the outbound leg
--     (vr.origin -> vr.destination, vr.departure_time) — neither ever
--     checked vr.is_two_way / vr.return_days_of_week /
--     vr.return_departure_time, so a route's return leg never appeared
--     on either the owner's roster or the driver's own job calendar, even
--     though the route data itself (migration 876) already fully encodes
--     it. Fixed by adding a UNION ALL branch to both functions that emits
--     the return leg (origin/destination swapped, departure_time =
--     return_departure_time) on any date matching return_days_of_week,
--     tagged 'is_return_leg' so the frontend can label it if useful (not
--     required to use it -- both pages already render whatever rows come
--     back without filtering).
--
-- R3. Same root cause as R1(a) -- no separate fix needed once
--     effective_route_driver() stops returning a non-driver's name.
--
-- Data note: QA-922-TEST's vehicles.portal_user_id is left untouched by
-- this migration -- it's QA fixture data, not something to silently
-- correct without asking. Once R1(a) ships, that vehicle's schedule/
-- dispatch cards will fall back to its owner_name column (same value
-- today, since the fixture happens to reuse the same display name) and
-- its Bus Management dropdown will correctly agree it has "not assigned"
-- -- both sides will finally say the same thing. If Rizwan wants the
-- underlying vehicles.portal_user_id cleared to NULL (or set to a real
-- driver) as a one-time data fix, say so and I'll do it separately.

-- ============================================================
-- route_busy_window: minutes-from-midnight, no 24h wraparound.
-- Output column names/types changed (time -> numeric), so the old
-- signature must be dropped first.
-- ============================================================
DROP FUNCTION IF EXISTS public.route_busy_window(time, time, numeric);

CREATE OR REPLACE FUNCTION public.route_busy_window(p_departure_time time, p_return_departure_time time, p_duration_min numeric)
 RETURNS TABLE(window_start_min numeric, window_end_min numeric)
 LANGUAGE sql
 IMMUTABLE
AS $function$
  SELECT
    (extract(hour FROM p_departure_time) * 60 + extract(minute FROM p_departure_time))::numeric AS window_start_min,
    CASE
      WHEN p_return_departure_time IS NOT NULL THEN
        (extract(hour FROM p_return_departure_time) * 60 + extract(minute FROM p_return_departure_time))::numeric + COALESCE(p_duration_min, 120)
      WHEN p_duration_min IS NOT NULL THEN
        (extract(hour FROM p_departure_time) * 60 + extract(minute FROM p_departure_time))::numeric + p_duration_min * 2
      ELSE
        (extract(hour FROM p_departure_time) * 60 + extract(minute FROM p_departure_time))::numeric + 240
    END AS window_end_min;
$function$;

GRANT EXECUTE ON FUNCTION public.route_busy_window(time, time, numeric) TO authenticated;
REVOKE ALL ON FUNCTION public.route_busy_window(time, time, numeric) FROM PUBLIC, anon;

-- ============================================================
-- effective_route_driver: never claim a non-driver is "the driver."
-- ============================================================
CREATE OR REPLACE FUNCTION public.effective_route_driver(p_route_id uuid, p_date date)
 RETURNS TABLE(fleet_staff_id uuid, portal_user_id uuid, driver_name character varying, via character varying)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_vehicle_id uuid; v_fleet_id uuid; v_default_portal_user_id uuid;
  v_sub_vehicle_id uuid; v_override route_day_assignments%ROWTYPE; v_has_override boolean;
BEGIN
  SELECT vr.vehicle_id INTO v_vehicle_id FROM vehicle_routes vr WHERE vr.id = p_route_id;
  SELECT v.fleet_id, v.portal_user_id INTO v_fleet_id, v_default_portal_user_id FROM vehicles v WHERE v.id = v_vehicle_id;

  IF p_date = (now() AT TIME ZONE 'Asia/Karachi')::date THEN
    SELECT s.substitute_vehicle_id INTO v_sub_vehicle_id
    FROM route_run_substitutions s WHERE s.route_id = p_route_id AND s.run_date = p_date AND s.status = 'active';
    IF v_sub_vehicle_id IS NOT NULL THEN
      RETURN QUERY
        SELECT fs.id, sv.portal_user_id, pu.full_name, 'same_day_substitute'::varchar
        FROM vehicles sv
        LEFT JOIN fleet_staff fs ON fs.portal_user_id = sv.portal_user_id AND fs.fleet_id = v_fleet_id
        LEFT JOIN portal_users pu ON pu.id = sv.portal_user_id
        WHERE sv.id = v_sub_vehicle_id;
      RETURN;
    END IF;
  END IF;

  SELECT EXISTS (SELECT 1 FROM route_day_assignments a WHERE a.route_id = p_route_id AND a.assignment_date = p_date) INTO v_has_override;
  IF v_has_override THEN
    SELECT * INTO v_override FROM route_day_assignments a WHERE a.route_id = p_route_id AND a.assignment_date = p_date;
    IF v_override.fleet_staff_id IS NULL THEN
      RETURN QUERY SELECT NULL::uuid, NULL::uuid, NULL::varchar, 'needs_cover'::varchar;
    ELSE
      RETURN QUERY
        SELECT fs.id, fs.portal_user_id, pu.full_name, 'roster_override'::varchar
        FROM fleet_staff fs JOIN portal_users pu ON pu.id = fs.portal_user_id WHERE fs.id = v_override.fleet_staff_id;
    END IF;
    RETURN;
  END IF;

  RETURN QUERY
    SELECT fs.id, fs.portal_user_id, pu.full_name, 'default'::varchar
    FROM fleet_staff fs JOIN portal_users pu ON pu.id = fs.portal_user_id
    WHERE fs.portal_user_id = v_default_portal_user_id AND fs.fleet_id = v_fleet_id
    LIMIT 1;
  IF NOT FOUND THEN
    -- Used to fall back to whatever name sits on vehicles.portal_user_id
    -- (even a non-driver) via 'default_unregistered'. A vehicle with no
    -- real registered driver now honestly has no driver: NULL fields,
    -- 'no_driver' via. Callers already COALESCE(driver_name,
    -- vehicle.owner_name) for display, so nothing downstream breaks.
    RETURN QUERY SELECT NULL::uuid, NULL::uuid, NULL::varchar, 'no_driver'::varchar;
  END IF;
END;
$function$;

-- ============================================================
-- Shared conflict check, usable from both the per-date override RPC
-- and the permanent-default-driver RPC.
-- ============================================================
CREATE OR REPLACE FUNCTION public.assert_vehicle_driver_no_conflict(p_vehicle_id uuid, p_fleet_staff_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 STABLE
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_fleet_id uuid; r record; r2 record;
  v_new_start numeric; v_new_end numeric; v_existing_start numeric; v_existing_end numeric;
BEGIN
  IF p_fleet_staff_id IS NULL THEN RETURN; END IF;
  SELECT fleet_id INTO v_fleet_id FROM vehicles WHERE id = p_vehicle_id;

  FOR r IN
    SELECT vr.id AS route_id, vr.origin, vr.destination, vr.departure_time, vr.return_departure_time, vr.route_duration_min,
           vr.days_of_week, vr.is_two_way, vr.return_days_of_week
    FROM vehicle_routes vr WHERE vr.vehicle_id = p_vehicle_id AND vr.is_active AND vr.departure_time IS NOT NULL
  LOOP
    SELECT * INTO v_new_start, v_new_end FROM route_busy_window(r.departure_time, r.return_departure_time, r.route_duration_min);
    FOR r2 IN
      SELECT vr2.id AS route_id, vr2.origin, vr2.destination, vr2.departure_time, vr2.return_departure_time, vr2.route_duration_min
      FROM vehicle_routes vr2
      JOIN vehicles v2 ON v2.id = vr2.vehicle_id
      JOIN fleet_staff fs2 ON fs2.portal_user_id = v2.portal_user_id AND fs2.fleet_id = v_fleet_id
      WHERE v2.fleet_id = v_fleet_id AND v2.id != p_vehicle_id AND vr2.is_active AND vr2.departure_time IS NOT NULL
        AND fs2.id = p_fleet_staff_id
        AND (
          r.days_of_week && vr2.days_of_week
          OR (r.is_two_way AND r.return_days_of_week && vr2.days_of_week)
          OR (vr2.is_two_way AND vr2.return_days_of_week && r.days_of_week)
          OR (r.is_two_way AND vr2.is_two_way AND r.return_days_of_week && vr2.return_days_of_week)
        )
    LOOP
      SELECT * INTO v_existing_start, v_existing_end FROM route_busy_window(r2.departure_time, r2.return_departure_time, r2.route_duration_min);
      IF v_new_start < v_existing_end AND v_existing_start < v_new_end THEN
        RAISE EXCEPTION 'This driver already covers % → % as the permanent driver on another vehicle, on a day that overlaps % → % — pick a different driver.',
          r2.origin, r2.destination, r.origin, r.destination USING ERRCODE = 'P0001';
      END IF;
    END LOOP;
  END LOOP;
END;
$function$;

GRANT EXECUTE ON FUNCTION public.assert_vehicle_driver_no_conflict(uuid, uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.assert_vehicle_driver_no_conflict(uuid, uuid) FROM PUBLIC, anon;

-- ============================================================
-- set_vehicle_primary_driver: now checks for a conflict too.
-- ============================================================
CREATE OR REPLACE FUNCTION public.set_vehicle_primary_driver(p_vehicle_id uuid, p_fleet_staff_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_fleet_id uuid; v_driver_portal_user_id uuid;
BEGIN
  IF NOT can_administer_vehicle(p_vehicle_id) THEN RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001'; END IF;
  SELECT fleet_id INTO v_fleet_id FROM vehicles WHERE id = p_vehicle_id;
  IF v_fleet_id IS NULL THEN RAISE EXCEPTION 'This vehicle does not belong to a fleet.' USING ERRCODE = 'P0001'; END IF;

  SELECT portal_user_id INTO v_driver_portal_user_id FROM fleet_staff WHERE id = p_fleet_staff_id AND fleet_id = v_fleet_id AND role = 'driver';
  IF v_driver_portal_user_id IS NULL THEN RAISE EXCEPTION 'That driver is not part of this fleet.' USING ERRCODE = 'P0001'; END IF;

  PERFORM assert_vehicle_driver_no_conflict(p_vehicle_id, p_fleet_staff_id);

  UPDATE vehicles SET portal_user_id = v_driver_portal_user_id WHERE id = p_vehicle_id;
  PERFORM log_fleet_action(v_fleet_id, 'vehicle_driver_reassigned', jsonb_build_object('vehicle_id', p_vehicle_id, 'fleet_staff_id', p_fleet_staff_id));
END;
$function$;

-- ============================================================
-- set_route_day_driver: updated for route_busy_window's new numeric
-- (minutes-from-midnight) return type instead of `time`.
-- ============================================================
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
            r.origin, r.destination,
            lpad((floor(v_existing_start / 60)::int % 24)::text, 2, '0') || ':' || lpad((v_existing_start::int % 60)::text, 2, '0'),
            lpad((floor(v_existing_end / 60)::int % 24)::text, 2, '0') || ':' || lpad((v_existing_end::int % 60)::text, 2, '0'),
            to_char(p_date, 'DD Mon')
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
$function$;

-- ============================================================
-- R2: fleet_route_roster / my_driver_job_calendar now also emit the
-- return leg.
-- ============================================================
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
        'driver_on_leave', eff.fleet_staff_id IS NOT NULL AND EXISTS (SELECT 1 FROM driver_leave dl WHERE dl.fleet_staff_id = eff.fleet_staff_id AND dl.leave_date = d::date)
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
        'driver_on_leave', eff.fleet_staff_id IS NOT NULL AND EXISTS (SELECT 1 FROM driver_leave dl WHERE dl.fleet_staff_id = eff.fleet_staff_id AND dl.leave_date = d::date)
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

CREATE OR REPLACE FUNCTION public.my_driver_job_calendar(p_date_from date, p_date_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_portal_user_id uuid := current_portal_user_id();
BEGIN
  IF p_date_to - p_date_from > 60 THEN RAISE EXCEPTION 'Pick a range of at most 60 days.' USING ERRCODE = 'P0001'; END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(row ORDER BY (row->>'the_date')::date, row->>'departure_time') FROM (
      SELECT jsonb_build_object(
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'departure_time', vr.departure_time,
        'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type, 'the_date', d::date, 'via', eff.via, 'is_return_leg', false
      ) AS row
      FROM vehicle_routes vr
      JOIN vehicles v ON v.id = vr.vehicle_id
      CROSS JOIN generate_series(p_date_from, p_date_to, interval '1 day') d
      CROSS JOIN LATERAL effective_route_driver(vr.id, d::date) eff
      WHERE vr.is_active AND v.is_active AND extract(dow FROM d)::int = ANY(vr.days_of_week)
        AND eff.portal_user_id = v_portal_user_id

      UNION ALL

      SELECT jsonb_build_object(
        'route_id', vr.id, 'origin', vr.destination, 'destination', vr.origin, 'departure_time', vr.return_departure_time,
        'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type, 'the_date', d::date, 'via', eff.via, 'is_return_leg', true
      ) AS row
      FROM vehicle_routes vr
      JOIN vehicles v ON v.id = vr.vehicle_id
      CROSS JOIN generate_series(p_date_from, p_date_to, interval '1 day') d
      CROSS JOIN LATERAL effective_route_driver(vr.id, d::date) eff
      WHERE vr.is_active AND v.is_active AND vr.is_two_way AND vr.return_departure_time IS NOT NULL
        AND extract(dow FROM d)::int = ANY(vr.return_days_of_week)
        AND eff.portal_user_id = v_portal_user_id
    ) rows
  ), '[]'::jsonb) || jsonb_build_object('leave_dates', (
    SELECT COALESCE(jsonb_agg(jsonb_build_object('the_date', dl.leave_date, 'reason', dl.reason) ORDER BY dl.leave_date), '[]'::jsonb)
    FROM driver_leave dl JOIN fleet_staff fs ON fs.id = dl.fleet_staff_id
    WHERE fs.portal_user_id = v_portal_user_id AND dl.leave_date BETWEEN p_date_from AND p_date_to
  ));
END;
$function$;
