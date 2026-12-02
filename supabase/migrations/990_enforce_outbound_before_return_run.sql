-- Migration 991: real bug reported live, with real data, 2026-12-03 —
-- "I have just now started a wapsi route while bus has not started the
-- departure route." Root-caused: start_route_run's only concurrency
-- guard is "does this route already have ANY open run, any direction" —
-- it never checked that today's OUTBOUND run had even started, let
-- alone finished, before allowing 'return' to be started. A driver on
-- /portal/drive can freely tap the Return (Wapsi) tab and start a run
-- with zero outbound run for today at all.
--
-- The second half of the same report — "when I added a passenger from
-- the wapsi route the same passenger is now showing on the departure
-- route of the same bus" — is a separate, frontend-only bug: the
-- driver app's walk-up passenger form (recordWalkup, src/app/portal/
-- drive/page.tsx) always called record_manual_booking regardless of
-- which direction tab was selected. record_manual_booking has no
-- direction parameter at all — manual_ride_bookings.direction defaults
-- to 'outbound' (918) — so every walk-up sale landed as an outbound
-- booking even while the driver had Return selected, which is exactly
-- why a passenger sold on the wapsi leg showed up on the departure
-- manifest instead. Fixed in the same commit as this migration by
-- branching recordWalkup() to call record_manual_return_booking when
-- direction === 'return' (the fleet/bookings counter-sale screen
-- already did this correctly — only the driver app's own walk-up form
-- had the gap).
--
-- start_route_run (final body: 975) — true-replace, same signature,
-- same every other guard. Only change: when starting a 'return' run,
-- require that today's 'outbound' run for this route actually exists
-- AND has ended_at set (i.e. the bus completed its departure leg)
-- before allowing it — "first it will complete the departure then it
-- will start the wapsi," enforced server-side so no client bug or
-- impatient tap can ever bypass it again.
CREATE OR REPLACE FUNCTION start_route_run(p_route_id uuid, p_direction varchar DEFAULT 'outbound') RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_id uuid; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE; v_portal_user_id uuid := current_portal_user_id();
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_todow int := extract(dow FROM (now() AT TIME ZONE 'Asia/Karachi'))::int;
  v_origin_counter_id uuid;
  v_minutes_to_departure numeric;
  v_stale_run route_runs%ROWTYPE;
BEGIN
  IF NOT is_route_owner(p_route_id) THEN RAISE EXCEPTION 'You can only start your own route.' USING ERRCODE = 'P0001'; END IF;
  IF p_direction NOT IN ('outbound', 'return') THEN RAISE EXCEPTION 'Invalid direction.' USING ERRCODE = 'P0001'; END IF;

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

  -- Rule 2a: this route must actually be scheduled today.
  IF v_route.one_off_date IS NOT NULL THEN
    IF v_route.one_off_date != v_today THEN
      RAISE EXCEPTION 'This route only runs once, on %.', to_char(v_route.one_off_date, 'DD Mon YYYY') USING ERRCODE = 'P0001';
    END IF;
  ELSIF NOT (v_todow = ANY(v_route.days_of_week)) THEN
    RAISE EXCEPTION 'This route is not scheduled to run today.' USING ERRCODE = 'P0001';
  END IF;

  -- Rule 2c (new): a return/wapsi run can only start once today's
  -- outbound run has actually completed. Scoped to is_two_way routes
  -- only — a route with no return leg at all never calls this with
  -- p_direction='return' in practice, but the check is harmless either
  -- way since such a route would also have no completed outbound run
  -- to point to.
  IF p_direction = 'return' AND NOT EXISTS (
    SELECT 1 FROM route_runs
    WHERE route_id = p_route_id AND direction = 'outbound' AND ended_at IS NOT NULL
      AND (started_at AT TIME ZONE 'Asia/Karachi')::date = v_today
  ) THEN
    RAISE EXCEPTION 'Start and finish today''s departure run before starting the return (wapsi) run.' USING ERRCODE = 'P0001';
  END IF;

  -- Rule 2b: can't start an outbound run too far ahead of its own
  -- scheduled departure. Return has no fixed clock time to check
  -- against (it's triggered by arrival + wait window instead), and a
  -- route with no departure_time at all (pure on-demand) has nothing
  -- to bound against either.
  IF p_direction = 'outbound' AND v_route.departure_time IS NOT NULL THEN
    v_minutes_to_departure := extract(epoch FROM (((v_today + v_route.departure_time) AT TIME ZONE 'Asia/Karachi') - now())) / 60;
    IF v_minutes_to_departure > 120 THEN
      RAISE EXCEPTION 'Too early to start — % departs at %, up to 2 hours before is allowed.',
        v_route.origin, to_char(v_route.departure_time, 'HH12:MI AM') USING ERRCODE = 'P0001';
    END IF;
  END IF;

  -- Rule 1 / 3: when this route's origin has a real terminal, only
  -- that terminal's own in-charge (or the fleet owner/admin) can start
  -- the run — a plain driver no longer can, on their own. A route with
  -- no terminal at its origin keeps today's behavior unchanged.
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
    (CASE WHEN p_direction = 'return' THEN v_route.destination || ' → ' || v_route.origin ELSE v_route.origin || ' → ' || v_route.destination END) || ')');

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
$$;
REVOKE ALL ON FUNCTION start_route_run(uuid, varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION start_route_run(uuid, varchar) TO authenticated;
