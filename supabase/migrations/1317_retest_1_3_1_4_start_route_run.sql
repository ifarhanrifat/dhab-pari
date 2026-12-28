-- Retest fix order, items 1.3 and 1.4 (launch blockers), both inside
-- start_route_run, plus one pre-existing regression found and fixed
-- along the way (see below) -- every other line is copied verbatim
-- from the true-latest body (1301) to avoid the exact mistake this
-- project has a standing rule about: never reconstruct a function
-- body from memory, only ever edit the real one.
--
-- 1.3 "Sold but won't start." QA-COA-03's days_of_week (outbound) is
-- [0,2,4,6] and return_days_of_week is [1,3,5] -- today, Monday (1),
-- is a real return day (the live "B2 Test" manual booking for today,
-- direction='return', confirms this), but start_route_run's day
-- check always tested v_route.days_of_week regardless of p_direction,
-- so starting today's valid return run failed with "This route is
-- not scheduled to run today." Every other place in this codebase
-- that checks a day-of-week already uses CASE WHEN p_direction =
-- 'return' THEN COALESCE(return_days_of_week, days_of_week) ELSE
-- days_of_week END (1132, 1135, 1172, 1165, 1174, 1209) --
-- start_route_run was the one place that never got it.
--
-- 1.4 "No vehicle check still lets the driver start." The old guard
-- was "IF FOUND AND NOT (all ok) THEN RAISE EXCEPTION" -- when no
-- inspection row exists for today at all, FOUND is false, so the
-- whole condition is false and the guard is skipped entirely. A
-- 'not_checked' status (1312) already correctly blocks a submitted-
-- but-incomplete inspection (tyres_ok etc. derive to false for
-- anything but 'pass'), so this only needed widening to also require
-- FOUND itself: IF NOT FOUND OR NOT (all ok).
--
-- Also covers part of item 4.1 (English left in Urdu screens): both
-- changed messages get Urdu entries in src/lib/errors.ts's
-- translation table in this same commit.
--
-- Found while copying the true-latest body forward for the above:
-- 1251 (L22, Dec 27) added a return-leg mirror of the outbound
-- "too early to start" cutoff -- 1301 (which added p_delay_reason)
-- silently dropped that whole ELSIF branch when it restructured this
-- IF around the outbound-only delay-reason logic, a regression two
-- migrations old that nothing since has caught (security-batch4.spec.ts's
-- own "too early to start the return" test asserts on it, unnoticed
-- because that spec's own slice hadn't been rerun since). Restored
-- below, unchanged from 1251's wording.
CREATE OR REPLACE FUNCTION public.start_route_run(p_route_id uuid, p_direction character varying DEFAULT 'outbound'::character varying, p_delay_reason text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_id uuid; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE; v_portal_user_id uuid := current_portal_user_id();
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_todow int := extract(dow FROM (now() AT TIME ZONE 'Asia/Karachi'))::int;
  v_origin_counter_id uuid;
  v_minutes_to_departure numeric;
  v_minutes_late numeric;
  v_grace_min numeric;
  v_stale_run route_runs%ROWTYPE;
  v_todays_check vehicle_inspections%ROWTYPE;
  v_run_days int[];
BEGIN
  IF NOT is_route_owner(p_route_id) THEN RAISE EXCEPTION 'You can only start your own route.' USING ERRCODE = 'P0001'; END IF;
  IF p_direction NOT IN ('outbound', 'return') THEN RAISE EXCEPTION 'Invalid direction.' USING ERRCODE = 'P0001'; END IF;

  IF EXISTS (SELECT 1 FROM route_day_delays WHERE route_id = p_route_id AND travel_date = v_today AND direction = p_direction AND not_run) THEN
    RAISE EXCEPTION 'This departure was marked as not run — ask the fleet manager or owner to clear it first.' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_stale_run FROM route_runs WHERE route_id = p_route_id AND ended_at IS NULL LIMIT 1;
  IF FOUND THEN
    IF EXTRACT(EPOCH FROM (now() - v_stale_run.started_at)) / 3600.0 > route_run_stale_cutoff_hours(p_route_id) THEN
      UPDATE route_run_driver_shifts SET ended_at = now() WHERE route_run_id = v_stale_run.id AND ended_at IS NULL;
      UPDATE route_runs SET ended_at = now() WHERE id = v_stale_run.id;
    ELSE
      RAISE EXCEPTION 'This route already has an active run — end it before starting another.' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  SELECT * INTO v_todays_check FROM vehicle_inspections
  WHERE vehicle_id = v_vehicle.id AND (created_at AT TIME ZONE 'Asia/Karachi')::date = v_today
  ORDER BY created_at DESC LIMIT 1;
  IF NOT FOUND OR NOT (v_todays_check.tyres_ok AND v_todays_check.lights_ok AND v_todays_check.brakes_ok AND v_todays_check.mirrors_ok AND v_todays_check.documents_ok) THEN
    RAISE EXCEPTION 'Submit a passing vehicle check for today before starting.' USING ERRCODE = 'P0001';
  END IF;

  IF v_route.one_off_date IS NOT NULL THEN
    IF v_route.one_off_date != v_today THEN
      RAISE EXCEPTION 'This route only runs once, on %.', to_char(v_route.one_off_date, 'DD Mon YYYY') USING ERRCODE = 'P0001';
    END IF;
  ELSE
    v_run_days := CASE WHEN p_direction = 'return' THEN COALESCE(v_route.return_days_of_week, v_route.days_of_week) ELSE v_route.days_of_week END;
    IF NOT (v_todow = ANY(v_run_days)) THEN
      RAISE EXCEPTION 'This route is not scheduled to run today.' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  IF p_direction = 'return' AND NOT EXISTS (
    SELECT 1 FROM route_runs
    WHERE route_id = p_route_id AND direction = 'outbound' AND ended_at IS NOT NULL
      AND (started_at AT TIME ZONE 'Asia/Karachi')::date = v_today
  ) THEN
    RAISE EXCEPTION 'Start and finish today''s departure run before starting the return (wapsi) run.' USING ERRCODE = 'P0001';
  END IF;

  IF p_direction = 'outbound' AND v_route.departure_time IS NOT NULL THEN
    v_minutes_to_departure := extract(epoch FROM (((v_today + v_route.departure_time) AT TIME ZONE 'Asia/Karachi') - now())) / 60;
    IF v_minutes_to_departure > 120 THEN
      RAISE EXCEPTION 'Too early to start — % departs at %, up to 2 hours before is allowed.',
        v_route.origin, to_char(v_route.departure_time, 'HH12:MI AM') USING ERRCODE = 'P0001';
    END IF;
  ELSIF p_direction = 'return' AND v_route.return_departure_time IS NOT NULL THEN
    v_minutes_to_departure := extract(epoch FROM (((v_today + v_route.return_departure_time) AT TIME ZONE 'Asia/Karachi') - now())) / 60;
    IF v_minutes_to_departure > 120 THEN
      RAISE EXCEPTION 'Too early to start the return — % departs at %, up to 2 hours before is allowed.',
        v_route.destination, to_char(v_route.return_departure_time, 'HH12:MI AM') USING ERRCODE = 'P0001';
    END IF;
  END IF;

  IF p_direction = 'outbound' AND v_route.departure_time IS NOT NULL THEN
    v_minutes_late := -v_minutes_to_departure;
    SELECT COALESCE(value::numeric, 15) INTO v_grace_min FROM site_settings WHERE key = 'ghost_departure_grace_minutes' LIMIT 1;
    IF v_minutes_late > v_grace_min THEN
      IF p_delay_reason IS NULL OR trim(p_delay_reason) = '' THEN
        RAISE EXCEPTION 'This trip is % minutes past its scheduled departure — enter a reason before starting.', round(v_minutes_late)::int USING ERRCODE = 'P0001';
      END IF;

      INSERT INTO route_day_delays (route_id, travel_date, direction, delay_minutes, note, marked_by, auto_detected)
      VALUES (p_route_id, v_today, p_direction, round(v_minutes_late)::int, trim(p_delay_reason), v_portal_user_id, false)
      ON CONFLICT (route_id, travel_date, direction) DO UPDATE SET
        delay_minutes = round(v_minutes_late)::int, note = trim(p_delay_reason), marked_by = v_portal_user_id, marked_at = now(), auto_detected = false;

      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
      SELECT DISTINCT pu_id, 'route_late_start_reason', 'Late start — driver gave a reason', 'دیر سے روانگی — ڈرائیور نے وجہ بتائی',
        v_route.origin || ' → ' || v_route.destination || ' started ' || round(v_minutes_late)::int || ' minutes late: ' || trim(p_delay_reason),
        COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' کا سفر '
          || round(v_minutes_late)::int || ' منٹ تاخیر سے شروع ہوا: ' || trim(p_delay_reason),
        '/portal/fleet/dispatch', v_route.tenant_id
      FROM (
        SELECT v_vehicle.portal_user_id AS pu_id
        UNION
        SELECT fs.portal_user_id FROM fleet_staff fs
        WHERE fs.fleet_id = v_vehicle.fleet_id AND fs.role NOT IN ('driver', 'accountant')
          AND (fs.counter_id IS NULL OR fs.counter_id = route_origin_counter_id(p_route_id))
      ) recipients WHERE pu_id IS NOT NULL AND pu_id != v_portal_user_id;
    END IF;
  END IF;

  v_origin_counter_id := route_origin_counter_id(p_route_id);
  IF v_origin_counter_id IS NOT NULL AND NOT is_terminal_incharge_or_admin(v_origin_counter_id) THEN
    RAISE EXCEPTION 'Only this route''s origin terminal can start it — ask the terminal in charge to start the run.' USING ERRCODE = 'P0001';
  END IF;

  IF EXISTS (SELECT 1 FROM hourly_bookings WHERE vehicle_id = v_vehicle.id AND status = 'in_progress') THEN
    RAISE EXCEPTION 'This vehicle is currently out on an hourly rental — finish that trip before starting a scheduled run.' USING ERRCODE = 'P0001';
  END IF;
  IF EXISTS (SELECT 1 FROM rental_bookings WHERE vehicle_id = v_vehicle.id AND status = 'in_progress') THEN
    RAISE EXCEPTION 'This vehicle is currently out on a rental trip — finish that trip before starting a scheduled run.' USING ERRCODE = 'P0001';
  END IF;

  PERFORM charge_vehicle_ride_stake(v_route.vehicle_id, 'Route run started (' ||
    (CASE WHEN p_direction = 'return' THEN v_route.destination || ' → ' || v_route.origin ELSE v_route.origin || ' → ' || v_route.destination END) || ')',
    p_route_id::text || ':' || p_direction || ':' || v_today::text);

  INSERT INTO route_runs (route_id, direction) VALUES (p_route_id, p_direction) RETURNING id INTO v_id;

  INSERT INTO route_run_driver_shifts (route_run_id, driver_portal_user_id) VALUES (v_id, v_portal_user_id);

  INSERT INTO route_participants (route_id, portal_user_id, is_active, sharing_location)
  VALUES (p_route_id, v_portal_user_id, true, true)
  ON CONFLICT (route_id, portal_user_id) DO UPDATE SET sharing_location = true, is_active = true;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
  SELECT rp.portal_user_id, 'route_run_started', 'The bus is on its way', 'بس روانہ ہو گئی',
    (CASE WHEN p_direction = 'return' THEN v_route.destination || ' → ' || v_route.origin ELSE v_route.origin || ' → ' || v_route.destination END) || ' — live arrival times are now showing.',
    (CASE WHEN p_direction = 'return' THEN COALESCE(v_route.destination_ur, v_route.destination) || ' → ' || COALESCE(v_route.origin_ur, v_route.origin) ELSE COALESCE(v_route.origin_ur, v_route.origin) || ' → ' || COALESCE(v_route.destination_ur, v_route.destination) END) || ' — اب لائیو آمد کا وقت دکھایا جا رہا ہے۔',
    '/portal/marketplace/route/' || p_route_id
  FROM route_participants rp WHERE rp.route_id = p_route_id AND rp.is_active = true;

  RETURN v_id;
END;
$function$;
