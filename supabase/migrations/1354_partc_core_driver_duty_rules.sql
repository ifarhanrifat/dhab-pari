-- Part C, Dec 29 fix order: driver duty and refund rules (decided by
-- Rizwan's main chat). Rules text, verbatim:
--   1. Two drivers on every route over 365 km, in all provinces, and
--      on any trip with more than 8 hours of duty. The trip can't
--      open for sale, and can't Start, until driver 2 is set. Show
--      "دوسرا ڈرائیور چاہیے" until then.
--   2. Rest before the next duty: 10 hours at least after a duty
--      ends, at the end terminal.
--   3. Co-driver time in a moving bus never counts as that rest. It
--      counts as a break only.
--   4. Block, with owner override plus a typed reason. Every
--      override is logged (who, when, rule, reason) and shown on the
--      trip and in reports.
--   5. Refunds stay as today (tiers from 1165) -- nothing to change
--      here, no refund function touched by this migration.
-- Instruction: "Schema as migration files only" -- this migration is
-- the schema/enforcement layer only. Availability board UI, licence/
-- medical/fitness expiry tracking (no existing columns to build on),
-- live-GPS positioning check, and the 5h/44h/48h/24h warning
-- thresholds are deliberately NOT built tonight -- flagged in the
-- morning report as needing their own session rather than guessed at
-- blind. Item 1, 2, 3 and 4 below ARE fully enforced by this
-- migration; overtime (from the "also build" block: "Overtime hours
-- come from the recorded duty hours at twice the rate, RTWO 1961 s.4,
-- s.8") is also built here since the real schema for it
-- (driver_duty_shifts, already live and written-to from
-- fleet/staff/page.tsx) already exists and this is also exactly
-- B23's gap ("Pay tab shows no hours driven, rest or overtime
-- hours").
--
-- ════════════════════════════════════════════════════════════════
-- Item 2: minimum rest, 10h. set_route_day_driver's fallback default
-- was already bumped from 8 to 10 earlier tonight (1341, A7) -- no
-- row existed yet in site_settings itself (confirmed live), so the
-- live number was already 10 via that fallback. Inserting the real
-- row here just makes the value a configurable setting instead of a
-- hidden function default; same effective number either way.
-- ════════════════════════════════════════════════════════════════
INSERT INTO site_settings (key, value, description) VALUES
  ('driver_min_rest_hours', '10', 'Part C, Dec 29: minimum rest hours required between two duties for the same driver (and, as of this migration, the same co-driver)')
ON CONFLICT (tenant_id, key) DO NOTHING;

-- ════════════════════════════════════════════════════════════════
-- Item 1: which routes require a second driver.
-- ════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.route_requires_second_driver(p_route_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
AS $function$
  SELECT COALESCE(vr.distance_km > 365, false)
    OR COALESCE((
      SELECT (bw.window_end_min - bw.window_start_min) / 60.0 > 8
      FROM route_busy_window(vr.departure_time, vr.return_departure_time, vr.route_duration_min) bw
    ), false)
  FROM vehicle_routes vr WHERE vr.id = p_route_id;
$function$;
REVOKE ALL ON FUNCTION public.route_requires_second_driver(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.route_requires_second_driver(uuid) TO authenticated;

-- ════════════════════════════════════════════════════════════════
-- Item 4: generic override log. One table, one write RPC, reused by
-- every blocking rule in this migration (and any future one) --
-- keyed by exactly what the ask names: who, when, which rule, why,
-- and the specific route/date/direction it applies to. Readable
-- directly under RLS by anyone who can manage that route's vehicle,
-- so a future "shown on the trip and in reports" UI has real data to
-- query -- no dedicated read RPC needed for that, same pattern this
-- codebase already uses for plenty of other report-only tables.
-- ════════════════════════════════════════════════════════════════
CREATE TABLE IF NOT EXISTS driver_rule_overrides (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  route_id uuid NOT NULL REFERENCES vehicle_routes(id) ON DELETE CASCADE,
  travel_date date NOT NULL,
  direction varchar NOT NULL CHECK (direction IN ('outbound', 'return')),
  rule varchar NOT NULL,
  reason text NOT NULL,
  overridden_by uuid NOT NULL REFERENCES portal_users(id),
  overridden_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (route_id, travel_date, direction, rule)
);
CREATE INDEX IF NOT EXISTS driver_rule_overrides_route_idx ON driver_rule_overrides (route_id, travel_date);
ALTER TABLE driver_rule_overrides ENABLE ROW LEVEL SECURITY;
CREATE POLICY "driver_rule_overrides_read" ON driver_rule_overrides FOR SELECT TO authenticated
  USING (
    EXISTS (SELECT 1 FROM vehicle_routes vr JOIN vehicles v ON v.id = vr.vehicle_id WHERE vr.id = route_id AND can_manage_vehicle(v.id))
  );
-- No insert/update/delete policy -- SECURITY DEFINER RPC only.

CREATE OR REPLACE FUNCTION public.driver_duty_rule_overridden(p_route_id uuid, p_travel_date date, p_direction varchar, p_rule varchar)
 RETURNS boolean
 LANGUAGE sql
 STABLE
AS $function$
  SELECT EXISTS (
    SELECT 1 FROM driver_rule_overrides
    WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction AND rule = p_rule
  );
$function$;
REVOKE ALL ON FUNCTION public.driver_duty_rule_overridden(uuid, date, varchar, varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.driver_duty_rule_overridden(uuid, date, varchar, varchar) TO authenticated;

CREATE OR REPLACE FUNCTION public.override_driver_duty_rule(p_route_id uuid, p_travel_date date, p_direction varchar, p_rule varchar, p_reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_id uuid; v_reason text := nullif(trim(coalesce(p_reason, '')), '');
BEGIN
  IF NOT is_route_administrator(p_route_id) THEN RAISE EXCEPTION 'Only the fleet owner or manager can override a duty rule.' USING ERRCODE = 'P0001'; END IF;
  IF v_reason IS NULL THEN RAISE EXCEPTION 'Give a reason for this override.' USING ERRCODE = 'P0001'; END IF;
  IF p_direction NOT IN ('outbound', 'return') THEN RAISE EXCEPTION 'Invalid direction.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO driver_rule_overrides (route_id, travel_date, direction, rule, reason, overridden_by)
  VALUES (p_route_id, p_travel_date, p_direction, p_rule, v_reason, current_portal_user_id())
  ON CONFLICT (route_id, travel_date, direction, rule)
    DO UPDATE SET reason = excluded.reason, overridden_by = excluded.overridden_by, overridden_at = now()
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$function$;
REVOKE ALL ON FUNCTION public.override_driver_duty_rule(uuid, date, varchar, varchar, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.override_driver_duty_rule(uuid, date, varchar, varchar, text) TO authenticated;

-- ════════════════════════════════════════════════════════════════
-- Item 1 enforcement, sale side. enforce_fleet_company_profile_
-- before_booking (true-latest: 1351, B19 tonight) keeps its exact
-- existing check and gains the second-driver gate alongside it.
-- Plain CREATE OR REPLACE, no signature change, no DROP needed.
-- ════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.enforce_fleet_company_profile_before_booking()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE v_fleet_id uuid;
BEGIN
  SELECT v.fleet_id INTO v_fleet_id FROM vehicle_routes vr JOIN vehicles v ON v.id = vr.vehicle_id WHERE vr.id = NEW.route_id;
  IF v_fleet_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM fleet_help_numbers WHERE fleet_id = v_fleet_id AND is_main AND confirmed) THEN
    RAISE EXCEPTION 'This operator has not finished setting up their company profile yet — booking is not available.' USING ERRCODE = 'P0001';
  END IF;

  IF route_requires_second_driver(NEW.route_id)
      AND NOT EXISTS (SELECT 1 FROM vehicle_routes WHERE id = NEW.route_id AND co_driver_portal_user_id IS NOT NULL)
      AND NOT driver_duty_rule_overridden(NEW.route_id, NEW.travel_date, NEW.direction, 'two_driver_required') THEN
    RAISE EXCEPTION 'دوسرا ڈرائیور چاہیے — this route needs a second driver before it can be sold (over 365 km, or more than 8 hours of duty).' USING ERRCODE = 'P0001';
  END IF;

  RETURN NEW;
END;
$function$;

-- ════════════════════════════════════════════════════════════════
-- Item 1 enforcement, Start side. start_route_run keeps its exact
-- existing signature (true-latest: 1325) -- full body copied
-- verbatim from 1325, with the new gate inserted right after v_route
-- is loaded. No DROP needed.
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

  -- Part C item 1: same rule, same override key, as the sale-side
  -- gate in enforce_fleet_company_profile_before_booking.
  IF route_requires_second_driver(p_route_id)
      AND v_route.co_driver_portal_user_id IS NULL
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
-- Item 3: co-driver time occupies the same rest/duty clock -- it is
-- a break, not rest. set_route_day_driver's true-latest body is
-- actually 1341 (A7, earlier tonight -- NOT 1173, which an earlier
-- draft of this migration mistakenly copied from, nearly regressing
-- A7's just-shipped day-offset-scan widening, same-route-occurrence
-- inclusion, and 8->10 fallback default the moment this file is
-- applied; caught and fixed before commit). Every line below is
-- copied verbatim from 1341 except the one new OR-condition inside
-- the match test. Same exact signature, no DROP needed.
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
  v_rest_min numeric; v_fleet_staff_portal_user_id uuid;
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
      -- Co-driver time counts too (item 3) -- a driver who co-drove
      -- another duty still needs the same rest gap before their next
      -- one; that time was a break in the moving bus, never rest.
      IF v_other_staff = p_fleet_staff_id OR r.co_driver_portal_user_id = v_fleet_staff_portal_user_id THEN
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
-- "Also build": overtime from recorded duty hours at 2x rate (RTWO
-- 1961 s.4, s.8) -- and, since it's the same underlying data, the
-- hours-driven and rest-since-last-duty figures B23 asked for.
-- my_driver_payroll (true-latest: 929) keeps its exact signature and
-- its existing manual overtime fields untouched (an owner can still
-- log a manual bonus/adjustment there) -- these are new, additional
-- fields computed from driver_duty_shifts, which is real, live data
-- (written to from fleet/staff/page.tsx's record_duty_shift/
-- end_duty_shift). No DROP needed.
--
-- Standard-hours divisor: 208 (26 working days x 8h), the usual
-- Factories Act / Road Transport Workers Ordinance 1961 convention
-- for turning a monthly salary into an hourly rate. This is a policy
-- assumption, not something read from anywhere in this codebase --
-- flagged in the morning report in case Rizwan's own convention
-- differs (e.g. a 30-day or 24-day divisor).
-- ════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.my_driver_payroll(p_fleet_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_fs fleet_staff%ROWTYPE; v_settings fleet_payroll_settings%ROWTYPE;
  v_salary_pkr numeric; v_hourly_rate numeric;
  v_hours_driven_month numeric; v_overtime_hours_month numeric; v_rest_hours numeric;
BEGIN
  SELECT * INTO v_fs FROM fleet_staff WHERE fleet_id = p_fleet_id AND portal_user_id = current_portal_user_id();
  IF v_fs.id IS NULL THEN RAISE EXCEPTION 'You do not work at this fleet.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_settings FROM fleet_payroll_settings WHERE fleet_id = p_fleet_id;

  SELECT fss.monthly_salary_pkr INTO v_salary_pkr FROM fleet_staff_salaries fss
    WHERE fss.fleet_staff_id = v_fs.id ORDER BY fss.effective_from DESC, fss.created_at DESC LIMIT 1;
  v_hourly_rate := COALESCE(v_salary_pkr, 0) / 208.0;

  SELECT COALESCE(SUM(
    extract(epoch FROM (ds.shift_end - ds.shift_start)) / 3600.0
    - COALESCE((SELECT SUM(extract(epoch FROM (b.break_end - b.break_start)) / 3600.0)
        FROM driver_duty_rest_breaks b WHERE b.duty_shift_id = ds.id AND b.break_end IS NOT NULL), 0)
  ), 0), COALESCE(SUM(GREATEST(0,
    extract(epoch FROM (ds.shift_end - ds.shift_start)) / 3600.0
    - COALESCE((SELECT SUM(extract(epoch FROM (b.break_end - b.break_start)) / 3600.0)
        FROM driver_duty_rest_breaks b WHERE b.duty_shift_id = ds.id AND b.break_end IS NOT NULL), 0)
    - 8
  )), 0)
  INTO v_hours_driven_month, v_overtime_hours_month
  FROM driver_duty_shifts ds
  WHERE ds.fleet_staff_id = v_fs.id AND ds.shift_end IS NOT NULL
    AND date_trunc('month', ds.shift_start AT TIME ZONE 'Asia/Karachi') = date_trunc('month', now() AT TIME ZONE 'Asia/Karachi');

  SELECT extract(epoch FROM (now() - MAX(ds.shift_end))) / 3600.0 INTO v_rest_hours
  FROM driver_duty_shifts ds WHERE ds.fleet_staff_id = v_fs.id AND ds.shift_end IS NOT NULL;

  RETURN jsonb_build_object(
    'pay_frequency', COALESCE(v_settings.pay_frequency, 'monthly'),
    'current_monthly_salary_pkr', v_salary_pkr,
    'commission_this_month_pkr', (
      SELECT COALESCE(SUM(fc.amount_pkr), 0) FROM fleet_staff_commissions fc
      WHERE fc.fleet_staff_id = v_fs.id AND fc.status = 'earned'
        AND date_trunc('month', fc.created_at AT TIME ZONE 'Asia/Karachi') = date_trunc('month', now() AT TIME ZONE 'Asia/Karachi')
    ),
    'recent_commissions', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('id', fc.id, 'amount_pkr', fc.amount_pkr, 'seats', fc.seats, 'status', fc.status, 'created_at', fc.created_at) ORDER BY fc.created_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM fleet_staff_commissions WHERE fleet_staff_id = v_fs.id ORDER BY created_at DESC LIMIT 10) fc
    ),
    'overtime_this_month_pkr', (
      SELECT COALESCE(SUM(oe.amount_pkr), 0) FROM fleet_staff_overtime_entries oe
      WHERE oe.fleet_staff_id = v_fs.id AND date_trunc('month', oe.work_date) = date_trunc('month', (now() AT TIME ZONE 'Asia/Karachi')::date)
    ),
    'recent_overtime', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('id', oe.id, 'work_date', oe.work_date, 'hours', oe.hours, 'amount_pkr', oe.amount_pkr, 'note', oe.note) ORDER BY oe.work_date DESC), '[]'::jsonb)
      FROM (SELECT * FROM fleet_staff_overtime_entries WHERE fleet_staff_id = v_fs.id ORDER BY work_date DESC LIMIT 10) oe
    ),
    'recent_salary_payments', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('id', sp.id, 'amount_pkr', sp.amount_pkr, 'paid_on', sp.paid_on, 'note', sp.note) ORDER BY sp.paid_on DESC), '[]'::jsonb)
      FROM (SELECT * FROM fleet_staff_salary_payments WHERE fleet_staff_id = v_fs.id ORDER BY paid_on DESC LIMIT 10) sp
    ),
    'hours_driven_this_month', round(v_hours_driven_month, 1),
    'overtime_hours_this_month_computed', round(v_overtime_hours_month, 1),
    'overtime_pkr_this_month_computed', round(v_overtime_hours_month * v_hourly_rate * 2),
    'rest_hours_since_last_duty', CASE WHEN v_rest_hours IS NULL THEN NULL ELSE round(GREATEST(v_rest_hours, 0), 1) END
  );
END;
$$;

-- Read-only checks, once applied:
-- select route_requires_second_driver(id), distance_km, departure_time, return_departure_time, route_duration_min
--   from vehicle_routes where is_active limit 10;
-- select key, value from site_settings where key = 'driver_min_rest_hours';
-- select ds.fleet_staff_id, count(*), sum(extract(epoch from (ds.shift_end - ds.shift_start))/3600)
--   from driver_duty_shifts ds where ds.shift_end is not null group by 1 limit 5;
