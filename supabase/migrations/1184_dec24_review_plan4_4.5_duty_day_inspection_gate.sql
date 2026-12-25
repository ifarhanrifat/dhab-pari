-- Dec 24 review, Plan 4, item 4.5: "The driver's duty day." Almost
-- every step already existed and works -- GPS check-in (driver_check_in,
-- already distance-gated to the home terminal), vehicle check
-- (submit_vehicle_inspection, already alerts every owner/fleet staff
-- member on a failed item via its own portal_notifications insert),
-- start/end trip, boarding, cash handover (submit_route_driver_handover),
-- check-out. The one real gap (D3): the vehicle check never gated
-- anything -- a driver could submit a failing check, or none at all,
-- and start_route_run didn't care. It still doesn't require a check to
-- exist at all (that would silently lock out every fleet that's never
-- used this screen) -- but a check that WAS submitted today, with a
-- failed item, now actually blocks the run.

CREATE OR REPLACE FUNCTION public.start_route_run(p_route_id uuid, p_direction character varying DEFAULT 'outbound'::character varying)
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
  v_stale_run route_runs%ROWTYPE;
  v_todays_check vehicle_inspections%ROWTYPE;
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
  IF FOUND AND NOT (v_todays_check.tyres_ok AND v_todays_check.lights_ok AND v_todays_check.brakes_ok AND v_todays_check.mirrors_ok AND v_todays_check.documents_ok) THEN
    RAISE EXCEPTION 'Today''s vehicle check has a failed item — fix it and submit a passing check before starting.' USING ERRCODE = 'P0001';
  END IF;

  IF v_route.one_off_date IS NOT NULL THEN
    IF v_route.one_off_date != v_today THEN
      RAISE EXCEPTION 'This route only runs once, on %.', to_char(v_route.one_off_date, 'DD Mon YYYY') USING ERRCODE = 'P0001';
    END IF;
  ELSIF NOT (v_todow = ANY(v_route.days_of_week)) THEN
    RAISE EXCEPTION 'This route is not scheduled to run today.' USING ERRCODE = 'P0001';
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

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  SELECT rp.portal_user_id, 'route_run_started', 'The van is on its way',
    (CASE WHEN p_direction = 'return' THEN v_route.destination || ' → ' || v_route.origin ELSE v_route.origin || ' → ' || v_route.destination END) || ' — live arrival times are now showing.',
    '/portal/marketplace/route/' || p_route_id
  FROM route_participants rp WHERE rp.route_id = p_route_id AND rp.is_active = true;

  RETURN v_id;
END;
$function$;
