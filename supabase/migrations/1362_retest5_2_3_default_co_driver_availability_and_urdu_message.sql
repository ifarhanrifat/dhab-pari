-- Dec 29 second live retest, items 2 and 3.
--
-- Item 2: 1355 gave the two-driver gate a real day-specific co-driver
-- resolver (effective_route_co_driver), but its "default" tier still
-- just returns the route's static co_driver_portal_user_id
-- unconditionally -- it never checks whether that person is actually
-- free that day. Confirmed live: QA Driver Bus One is the static
-- default co-driver on QA-COA-03's every run while also driving
-- QA-BUS-01 at the same time; QA Driver Rawalpindi One is the default
-- co-driver on QA-BUS-02 9 PM while driving QA-BUS-03 8 AM daily --
-- both routes still sell/start today as "covered".
--
-- Fix is deliberately NOT inside effective_route_co_driver itself:
-- route_day_has_rest_violation (1356) already calls
-- effective_route_co_driver internally (to find conflicts against
-- OTHER routes), so making effective_route_co_driver call back into
-- route_day_has_rest_violation would be a direct two-function cycle --
-- resolving a 'default' co-driver for route A would recurse into
-- checking route B, which (if B also resolves its co-driver via
-- 'default') recurses back into checking route A, forever. A
-- roster_override assignment can never carry this risk -- set_route_
-- day_co_driver already rejects a conflicting write at save time, so
-- by the time a row exists it is already rest-compliant -- which is
-- exactly why this only needs to gate the 'default' tier.
--
-- So the fix sits one level up, at the two gate call sites
-- (enforce_fleet_company_profile_before_booking, start_route_run),
-- exactly where 1355 already made the same kind of change: resolve
-- via effective_route_co_driver as before, but now also treat a
-- 'default'-tier result as unavailable when route_day_has_rest_
-- violation (1356, pure read-only, no write-time coupling to this
-- gate) reports a conflict for that specific date. The call graph
-- stays acyclic: gate -> route_day_has_rest_violation ->
-- {effective_route_driver, effective_route_co_driver}, and neither of
-- those two resolvers calls back into the gate or into route_day_has_
-- rest_violation.
--
-- Item 3: the two-driver message was still half-English
-- ("this route needs a second driver before it can be sold/start
-- (over 365 km, or more than 8 hours of duty)") despite the retest
-- note asking for it fully Urdu. Both call sites' message replaced;
-- the 365 km / 8h thresholds match route_requires_second_driver
-- (1354) exactly.
--
-- Neither function's signature changes, so plain CREATE OR REPLACE is
-- safe -- no DROP needed.
--
-- Real-call check, once applied (both must now raise P0001, not sell/
-- start clean -- test as the QA fleet owner/driver, then verify the
-- unrelated QA-BUS-01 route, which has no default co-driver at all,
-- is untouched and still blocks the same way it did before):
--   -- as an authenticated QA account, attempt a booking on QA-COA-03
--   -- (6ffbb14e-ff87-4087-b9ad-d97928c3a8a4) or QA-BUS-02
--   -- (1a209a7e-81d3-41f9-922f-431decbac141) for a date where the
--   -- default co-driver is confirmed busy on their own primary route.

CREATE OR REPLACE FUNCTION public.enforce_fleet_company_profile_before_booking()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE v_fleet_id uuid; v_co record;
BEGIN
  SELECT v.fleet_id INTO v_fleet_id FROM vehicle_routes vr JOIN vehicles v ON v.id = vr.vehicle_id WHERE vr.id = NEW.route_id;
  IF v_fleet_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM fleet_help_numbers WHERE fleet_id = v_fleet_id AND is_main AND confirmed) THEN
    RAISE EXCEPTION 'کمپنی کی تصدیق ابھی مکمل نہیں ہوئی — بکنگ دستیاب نہیں — This operator has not finished setting up their company profile yet, booking is not available.' USING ERRCODE = 'P0001';
  END IF;

  IF route_requires_second_driver(NEW.route_id) AND NOT driver_duty_rule_overridden(NEW.route_id, NEW.travel_date, NEW.direction, 'two_driver_required') THEN
    SELECT * INTO v_co FROM effective_route_co_driver(NEW.route_id, NEW.travel_date);
    IF v_co.fleet_staff_id IS NULL
        OR (v_co.via = 'default' AND route_day_has_rest_violation(NEW.route_id, NEW.travel_date, v_co.fleet_staff_id)) THEN
      RAISE EXCEPTION 'دوسرا ڈرائیور چاہیے — یہ روٹ 365 کلومیٹر سے زیادہ یا 8 گھنٹے سے زیادہ ڈیوٹی پر مشتمل ہے، اس لیے فروخت سے پہلے دوسرا ڈرائیور درکار ہے۔' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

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
  v_co record;
BEGIN
  IF NOT (is_route_administrator(p_route_id) OR is_route_operator(p_route_id)) THEN RAISE EXCEPTION 'You can only start your own route.' USING ERRCODE = 'P0001'; END IF;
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

  IF route_requires_second_driver(p_route_id) AND NOT driver_duty_rule_overridden(p_route_id, v_today, p_direction, 'two_driver_required') THEN
    SELECT * INTO v_co FROM effective_route_co_driver(p_route_id, v_today);
    IF v_co.fleet_staff_id IS NULL
        OR (v_co.via = 'default' AND route_day_has_rest_violation(p_route_id, v_today, v_co.fleet_staff_id)) THEN
      RAISE EXCEPTION 'دوسرا ڈرائیور چاہیے — یہ روٹ 365 کلومیٹر سے زیادہ یا 8 گھنٹے سے زیادہ ڈیوٹی پر مشتمل ہے، اس لیے شروع کرنے سے پہلے دوسرا ڈرائیور درکار ہے۔' USING ERRCODE = 'P0001';
    END IF;
  END IF;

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
