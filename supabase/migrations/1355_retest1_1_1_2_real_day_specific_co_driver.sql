-- Dec 29 live retest, item 1.1 + 1.2: the two-driver sale/start gate
-- never actually fires in practice.
--
-- Root cause, confirmed live (read-only queries against production, no
-- writes): it is NOT what the retest note's own hypothesis guessed --
-- vehicle_routes.distance_km/route_duration_min are fully populated on
-- every QA route (1650 km / 1440 min each), so route_requires_second_
-- driver (1354) already correctly returns true for all three QA
-- routes under test.
--
-- The real bug: the gate's "has a second driver" check
-- (enforce_fleet_company_profile_before_booking / start_route_run,
-- both 1354) only tests vehicle_routes.co_driver_portal_user_id IS NOT
-- NULL -- a single, STATIC, route-level field with no day dimension at
-- all. QA-BUS-02 already had that field set (from earlier fixture
-- data, unrelated to today's retest), so the gate considered it
-- permanently "covered" regardless of whether anyone had actually
-- rostered a second driver for that specific date's run -- which is
-- exactly how the retest's online sale went through with no real
-- co-driver on duty. QA-BUS-01 has no static co_driver_portal_user_id
-- at all, so it correctly still blocks today -- confirming the gate
-- logic itself (route_requires_second_driver, the trigger, start_
-- route_run's check) is sound; only what it was checking was wrong.
--
-- This also explains 1.2's complaint directly: there has never been
-- any way to assign a day-specific co-driver at all -- route_day_
-- assignments (942) has exactly one driver slot, same as the roster
-- UI, so "the rules only run on new assignments" because there was no
-- real per-day co-driver assignment to run them against.
--
-- Fix: give route_day_assignments a real, settable, per-day co-driver
-- slot (mirroring its existing fleet_staff_id primary-driver slot
-- exactly), a matching effective_route_co_driver() resolver (mirroring
-- effective_route_driver's three-tier default/roster_override/
-- needs_cover shape), a new set_route_day_co_driver RPC to write it
-- (same permission/rest-gap checks as set_route_day_driver, so a
-- co-driver assignment can't itself violate the 10h rest rule or 1341/
-- 1354's same-route-occurrence/co-driver-is-a-break rules), and point
-- both gate call sites at the resolver instead of the static field.
-- The static vehicle_routes.co_driver_portal_user_id is kept as the
-- fallback "default" tier -- exactly the same relationship vehicles.
-- portal_user_id already has to the primary driver's roster override --
-- so every route that already relies on it (QA-BUS-02, QA-COA-03) is
-- unaffected unless a fleet owner/manager explicitly overrides a
-- specific day (including explicitly clearing it to "needs cover").
--
-- Read-only checks, once applied:
--   select effective_route_co_driver(id, current_date) from vehicle_routes where id = '1a209a7e-81d3-41f9-922f-431decbac141';
--   select co_driver_fleet_staff_id, co_driver_touched from route_day_assignments where route_id = 'e3a42546-0b37-4944-b200-ea798cf0267c' order by assignment_date desc limit 5;

ALTER TABLE route_day_assignments
  ADD COLUMN IF NOT EXISTS co_driver_fleet_staff_id uuid REFERENCES fleet_staff(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS co_driver_touched boolean NOT NULL DEFAULT false;
-- co_driver_touched distinguishes "this day's row was never touched
-- for the co-driver slot at all -- fall back to the route's default"
-- from "someone explicitly set/cleared the co-driver for this day" --
-- the exact same ambiguity effective_route_driver's own fleet_staff_id
-- IS NULL already resolves for the primary slot by the row's mere
-- existence (every write to the primary slot goes through set_route_
-- day_driver, which always upserts a row). The co-driver slot can be
-- written without a row existing yet for the primary slot (or vice
-- versa), so existence alone cannot carry that meaning here -- an
-- explicit flag is the only unambiguous way to tell "untouched" from
-- "explicitly cleared to NULL, no cover today" apart.

-- ════════════════════════════════════════════════════════════════
-- effective_route_co_driver: same three-tier shape as effective_route_
-- driver (942/1163) -- roster_override (today's row explicitly sets
-- one), needs_cover (today's row explicitly clears it), default (the
-- route's own static co_driver_portal_user_id, same relationship
-- vehicles.portal_user_id has to the primary driver), no_driver (none
-- of the above resolves to anyone). No same-day live-substitute tier
-- (route_run_substitutions, effective_route_driver's first branch) --
-- that mechanism swaps the whole vehicle for breakdowns, a materially
-- different situation from "who is today's second driver", and
-- nothing in the Dec 29 retest asks for it.
-- ════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.effective_route_co_driver(p_route_id uuid, p_date date)
 RETURNS TABLE(fleet_staff_id uuid, portal_user_id uuid, driver_name character varying, via character varying)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_vehicle_id uuid; v_fleet_id uuid; v_default_portal_user_id uuid;
  v_row route_day_assignments%ROWTYPE; v_has_row boolean;
BEGIN
  SELECT vr.vehicle_id, vr.co_driver_portal_user_id INTO v_vehicle_id, v_default_portal_user_id
  FROM vehicle_routes vr WHERE vr.id = p_route_id;
  SELECT v.fleet_id INTO v_fleet_id FROM vehicles v WHERE v.id = v_vehicle_id;

  SELECT * INTO v_row FROM route_day_assignments a WHERE a.route_id = p_route_id AND a.assignment_date = p_date;
  v_has_row := FOUND;

  IF v_has_row AND v_row.co_driver_touched THEN
    IF v_row.co_driver_fleet_staff_id IS NULL THEN
      RETURN QUERY SELECT NULL::uuid, NULL::uuid, NULL::varchar, 'needs_cover'::varchar;
    ELSE
      RETURN QUERY
        SELECT fs.id, fs.portal_user_id, pu.full_name, 'roster_override'::varchar
        FROM fleet_staff fs JOIN portal_users pu ON pu.id = fs.portal_user_id WHERE fs.id = v_row.co_driver_fleet_staff_id;
    END IF;
    RETURN;
  END IF;

  RETURN QUERY
    SELECT fs.id, fs.portal_user_id, pu.full_name, 'default'::varchar
    FROM fleet_staff fs JOIN portal_users pu ON pu.id = fs.portal_user_id
    WHERE fs.portal_user_id = v_default_portal_user_id AND fs.fleet_id = v_fleet_id
    LIMIT 1;
  IF NOT FOUND THEN
    RETURN QUERY SELECT NULL::uuid, NULL::uuid, NULL::varchar, 'no_driver'::varchar;
  END IF;
END;
$function$;
REVOKE ALL ON FUNCTION public.effective_route_co_driver(uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.effective_route_co_driver(uuid, date) TO authenticated;

-- ════════════════════════════════════════════════════════════════
-- Gate, sale side. enforce_fleet_company_profile_before_booking
-- (true-latest: 1354) keeps its exact signature -- only the second-
-- driver condition changes, from the static field to the resolver.
-- ════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.enforce_fleet_company_profile_before_booking()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE v_fleet_id uuid;
BEGIN
  SELECT v.fleet_id INTO v_fleet_id FROM vehicle_routes vr JOIN vehicles v ON v.id = vr.vehicle_id WHERE vr.id = NEW.route_id;
  IF v_fleet_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM fleet_help_numbers WHERE fleet_id = v_fleet_id AND is_main AND confirmed) THEN
    -- Dec 29 retest 2.1: was English-only (1198/1351/1354) -- same
    -- bilingual-in-one-string convention the two-driver message below
    -- already uses, Urdu first.
    RAISE EXCEPTION 'کمپنی کی تصدیق ابھی مکمل نہیں ہوئی — بکنگ دستیاب نہیں — This operator has not finished setting up their company profile yet, booking is not available.' USING ERRCODE = 'P0001';
  END IF;

  IF route_requires_second_driver(NEW.route_id)
      AND (SELECT fleet_staff_id FROM effective_route_co_driver(NEW.route_id, NEW.travel_date)) IS NULL
      AND NOT driver_duty_rule_overridden(NEW.route_id, NEW.travel_date, NEW.direction, 'two_driver_required') THEN
    RAISE EXCEPTION 'دوسرا ڈرائیور چاہیے — this route needs a second driver before it can be sold (over 365 km, or more than 8 hours of duty).' USING ERRCODE = 'P0001';
  END IF;

  RETURN NEW;
END;
$function$;

-- ════════════════════════════════════════════════════════════════
-- Gate, Start side. start_route_run (true-latest: 1354) keeps its
-- exact signature and every other check untouched -- only the
-- second-driver condition's source changes.
-- ════════════════════════════════════════════════════════════════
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

  -- Part C item 1, retest fix: effective_route_co_driver instead of
  -- the static field, same override key as the sale-side gate.
  IF route_requires_second_driver(p_route_id)
      AND (SELECT fleet_staff_id FROM effective_route_co_driver(p_route_id, v_today)) IS NULL
      AND NOT driver_duty_rule_overridden(p_route_id, v_today, p_direction, 'two_driver_required') THEN
    RAISE EXCEPTION 'دوسرا ڈرائیور چاہیے — this route needs a second driver before it can start (over 365 km, or more than 8 hours of duty).' USING ERRCODE = 'P0001';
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

-- ════════════════════════════════════════════════════════════════
-- set_route_day_driver: true-latest is 1354, itself copied verbatim
-- from 1341 plus the co-driver-is-a-break OR-condition. One addition
-- here -- the rest-gap scan across other routes must also catch a
-- candidate driver who is rostered as today's day-specific CO-driver
-- somewhere else (not just the static field 1354 already checked),
-- now that that's a real, independently settable thing. Every other
-- line copied verbatim from 1354.
-- ════════════════════════════════════════════════════════════════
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
  v_rest_min numeric; v_fleet_staff_portal_user_id uuid; v_other_co_driver_staff uuid;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF v_route.id IS NULL THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_administer_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  SELECT fleet_id INTO v_fleet_id FROM vehicles WHERE id = v_route.vehicle_id;

  IF p_fleet_staff_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM fleet_staff WHERE id = p_fleet_staff_id AND fleet_id = v_fleet_id AND role = 'driver') THEN
      RAISE EXCEPTION 'That staff member is not a driver on this fleet.' USING ERRCODE = 'P0001';
    END IF;
    SELECT portal_user_id INTO v_fleet_staff_portal_user_id FROM fleet_staff WHERE id = p_fleet_staff_id;

    SELECT COALESCE((SELECT value::numeric FROM site_settings WHERE key = 'driver_min_rest_hours' LIMIT 1), 10) * 60 INTO v_rest_min;

    SELECT * INTO v_new_start, v_new_end FROM route_busy_window(v_route.departure_time, v_route.return_departure_time, v_route.route_duration_min);
    FOR r IN
      SELECT vr2.id, vr2.origin, vr2.destination, vr2.departure_time, vr2.return_departure_time, vr2.route_duration_min, vr2.co_driver_portal_user_id, d.day_offset, (p_date + d.day_offset) AS r_date
      FROM vehicle_routes vr2 JOIN vehicles v2 ON v2.id = vr2.vehicle_id
      CROSS JOIN (VALUES (-3), (-2), (-1), (0), (1), (2), (3)) AS d(day_offset)
      WHERE v2.fleet_id = v_fleet_id AND vr2.is_active AND vr2.departure_time IS NOT NULL
        AND (vr2.id != p_route_id OR (p_date + d.day_offset) != p_date)
        AND extract(dow FROM (p_date + d.day_offset))::int = ANY(vr2.days_of_week)
    LOOP
      SELECT eff.fleet_staff_id INTO v_other_staff FROM effective_route_driver(r.id, r.r_date) eff;
      -- Retest fix: a candidate also conflicts if rostered as that
      -- other duty's day-specific CO-driver (effective_route_co_driver),
      -- not just the static vehicle_routes.co_driver_portal_user_id
      -- 1354 already checked -- same reasoning, a real per-day slot now.
      SELECT eff2.fleet_staff_id INTO v_other_co_driver_staff FROM effective_route_co_driver(r.id, r.r_date) eff2;
      IF v_other_staff = p_fleet_staff_id OR r.co_driver_portal_user_id = v_fleet_staff_portal_user_id OR v_other_co_driver_staff = p_fleet_staff_id THEN
        SELECT * INTO v_existing_start, v_existing_end FROM route_busy_window(r.departure_time, r.return_departure_time, r.route_duration_min);
        v_existing_start := v_existing_start + r.day_offset * 1440;
        v_existing_end := v_existing_end + r.day_offset * 1440;
        IF v_new_start < v_existing_end + v_rest_min AND v_existing_start < v_new_end + v_rest_min THEN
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

-- ════════════════════════════════════════════════════════════════
-- set_route_day_co_driver: new RPC, same shape as set_route_day_driver
-- (permission check, driver-on-this-fleet check, the same rest-gap
-- scan -- a co-driver needs the same 10h rest as a primary driver, and
-- conflicts against the same two sources: another duty's primary
-- driver, or another duty's day-specific/static co-driver). Safe
-- upsert: when no row exists yet for this route+date, seeds
-- fleet_staff_id from effective_route_driver's OWN current resolution
-- (not NULL) so creating a co-driver-only row can never be
-- misread by effective_route_driver as an explicit "needs cover" on
-- the PRIMARY slot it did not touch.
-- ════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.set_route_day_co_driver(p_route_id uuid, p_date date, p_fleet_staff_id uuid, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_route vehicle_routes%ROWTYPE; v_fleet_id uuid; v_driver_portal_user_id uuid;
  v_new_start numeric; v_new_end numeric; v_existing_start numeric; v_existing_end numeric;
  v_other_staff uuid; v_other_co_driver_staff uuid; r record;
  v_prev_fleet_staff_id uuid; v_prev_portal_user_id uuid;
  v_rest_min numeric; v_fleet_staff_portal_user_id uuid;
  v_seed_primary_fleet_staff_id uuid; v_row_exists boolean;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF v_route.id IS NULL THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_administer_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  SELECT fleet_id INTO v_fleet_id FROM vehicles WHERE id = v_route.vehicle_id;

  IF p_fleet_staff_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM fleet_staff WHERE id = p_fleet_staff_id AND fleet_id = v_fleet_id AND role = 'driver') THEN
      RAISE EXCEPTION 'That staff member is not a driver on this fleet.' USING ERRCODE = 'P0001';
    END IF;
    SELECT portal_user_id INTO v_fleet_staff_portal_user_id FROM fleet_staff WHERE id = p_fleet_staff_id;

    SELECT COALESCE((SELECT value::numeric FROM site_settings WHERE key = 'driver_min_rest_hours' LIMIT 1), 10) * 60 INTO v_rest_min;

    SELECT * INTO v_new_start, v_new_end FROM route_busy_window(v_route.departure_time, v_route.return_departure_time, v_route.route_duration_min);
    FOR r IN
      SELECT vr2.id, vr2.origin, vr2.destination, vr2.departure_time, vr2.return_departure_time, vr2.route_duration_min, vr2.co_driver_portal_user_id, d.day_offset, (p_date + d.day_offset) AS r_date
      FROM vehicle_routes vr2 JOIN vehicles v2 ON v2.id = vr2.vehicle_id
      CROSS JOIN (VALUES (-3), (-2), (-1), (0), (1), (2), (3)) AS d(day_offset)
      WHERE v2.fleet_id = v_fleet_id AND vr2.is_active AND vr2.departure_time IS NOT NULL
        AND (vr2.id != p_route_id OR (p_date + d.day_offset) != p_date)
        AND extract(dow FROM (p_date + d.day_offset))::int = ANY(vr2.days_of_week)
    LOOP
      SELECT eff.fleet_staff_id INTO v_other_staff FROM effective_route_driver(r.id, r.r_date) eff;
      SELECT eff2.fleet_staff_id INTO v_other_co_driver_staff FROM effective_route_co_driver(r.id, r.r_date) eff2;
      IF v_other_staff = p_fleet_staff_id OR r.co_driver_portal_user_id = v_fleet_staff_portal_user_id OR v_other_co_driver_staff = p_fleet_staff_id THEN
        SELECT * INTO v_existing_start, v_existing_end FROM route_busy_window(r.departure_time, r.return_departure_time, r.route_duration_min);
        v_existing_start := v_existing_start + r.day_offset * 1440;
        v_existing_end := v_existing_end + r.day_offset * 1440;
        IF v_new_start < v_existing_end + v_rest_min AND v_existing_start < v_new_end + v_rest_min THEN
          RAISE EXCEPTION 'This driver needs at least %h rest around % → % on % (%–%) — pick a different driver, or a route further from that window.',
            round(v_rest_min / 60, 1), r.origin, r.destination, to_char(r.r_date, 'DD Mon'),
            lpad((((floor(v_existing_start / 60)::int % 24) + 24) % 24)::text, 2, '0') || ':' || lpad((((v_existing_start::int % 60) + 60) % 60)::text, 2, '0'),
            lpad((((floor(v_existing_end / 60)::int % 24) + 24) % 24)::text, 2, '0') || ':' || lpad((((v_existing_end::int % 60) + 60) % 60)::text, 2, '0')
            USING ERRCODE = 'P0001';
        END IF;
      END IF;
    END LOOP;
  END IF;

  SELECT fleet_staff_id, portal_user_id INTO v_prev_fleet_staff_id, v_prev_portal_user_id
  FROM effective_route_co_driver(p_route_id, p_date);

  SELECT EXISTS (SELECT 1 FROM route_day_assignments a WHERE a.route_id = p_route_id AND a.assignment_date = p_date) INTO v_row_exists;
  IF NOT v_row_exists THEN
    SELECT eff.fleet_staff_id INTO v_seed_primary_fleet_staff_id FROM effective_route_driver(p_route_id, p_date) eff;
  END IF;

  INSERT INTO route_day_assignments (route_id, assignment_date, fleet_staff_id, co_driver_fleet_staff_id, co_driver_touched, created_by)
  VALUES (p_route_id, p_date, v_seed_primary_fleet_staff_id, p_fleet_staff_id, true, current_portal_user_id())
  ON CONFLICT (route_id, assignment_date) DO UPDATE SET co_driver_fleet_staff_id = excluded.co_driver_fleet_staff_id, co_driver_touched = true;

  IF v_prev_fleet_staff_id IS NOT NULL AND v_prev_fleet_staff_id IS DISTINCT FROM p_fleet_staff_id AND v_prev_portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_prev_portal_user_id, 'route_day_unassigned', 'Removed from a job (co-driver)',
      'آپ کو بطور دوسرا ڈرائیور ڈیوٹی سے ہٹا دیا گیا',
      v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(p_date, 'DD Mon') || ' no longer needs you as the second driver.',
      v_route.origin || ' → ' || v_route.destination || ' بتاریخ ' || to_char(p_date, 'DD Mon') || ' کے لیے اب آپ کو بطور دوسرا ڈرائیور ضرورت نہیں۔',
      '/portal/drive');
  END IF;

  IF p_fleet_staff_id IS NOT NULL THEN
    SELECT portal_user_id INTO v_driver_portal_user_id FROM fleet_staff WHERE id = p_fleet_staff_id;
    IF v_driver_portal_user_id IS NOT NULL THEN
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
      VALUES (v_driver_portal_user_id, 'route_day_assigned', 'New job on your calendar (co-driver)',
        'آپ کے کیلنڈر میں نئی ڈیوٹی (دوسرا ڈرائیور)',
        v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(p_date, 'DD Mon') || ' — second driver.',
        v_route.origin || ' → ' || v_route.destination || ' بتاریخ ' || to_char(p_date, 'DD Mon') || ' — بطور دوسرا ڈرائیور۔',
        '/portal/drive');
    END IF;
  END IF;
END;
$function$;
REVOKE ALL ON FUNCTION public.set_route_day_co_driver(uuid, date, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_route_day_co_driver(uuid, date, uuid, text) TO authenticated;
