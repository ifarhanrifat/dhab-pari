-- Migration 1393: Round 7, item 10. "Rest-block message: English with
-- 'Peshawar → Karachi', wrong trip/window ('29 Dec 14:00-15:00'), no
-- owner override with reason."
--
-- Root causes, both in set_route_day_driver/set_route_day_co_driver's
-- shared RAISE EXCEPTION (true-latest: 1355):
-- 1) route_busy_window() already returns unbounded minutes-from-
--    midnight (fixed in 1163 specifically so a 24h+ route's busy span
--    wouldn't collapse) -- but the error message's own HH:MM
--    formatting re-wraps those minutes mod 24, throwing the fix away
--    for display purposes. QA-COA-03 is departure_time 14:00,
--    return_departure_time 15:00 *the next day* -- a ~25h busy window
--    that the message showed as "14:00-15:00" on a single date,
--    exactly the "wrong trip/window" reported. Now shows the actual
--    end date whenever the window crosses midnight.
-- 2) 1354 built a full generic override system (driver_rule_overrides,
--    driver_duty_rule_overridden, override_driver_duty_rule) and wired
--    it into the *start*/*sale* second-driver gate -- but this
--    same-route/cross-route rest-gap block never checked it at all.
--    Reused here under a new rule key 'rest_gap'. Both functions
--    govern a whole day (not one leg), so they're stored under
--    direction='outbound' by convention -- the column's CHECK
--    constraint already only allows ('outbound','return') and this
--    rule has no real per-direction meaning.
--
-- English stays the source of truth (dynamic route names/times can't
-- live in the static i18n dictionary); a new ADDA_PATTERNS regex in
-- errors.ts translates the corrected shape to Urdu at display time,
-- same convention this codebase already uses for every other
-- Postgres-interpolated RAISE EXCEPTION message.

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
  v_start_date date; v_end_date date; v_start_time text; v_end_time text; v_window_text text;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF v_route.id IS NULL THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_administer_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  SELECT fleet_id INTO v_fleet_id FROM vehicles WHERE id = v_route.vehicle_id;

  IF p_fleet_staff_id IS NOT NULL AND NOT driver_duty_rule_overridden(p_route_id, p_date, 'outbound', 'rest_gap') THEN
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
          v_start_date := p_date + floor(v_existing_start / 1440)::int;
          v_end_date := p_date + floor(v_existing_end / 1440)::int;
          v_start_time := lpad((((floor(v_existing_start / 60)::int % 24) + 24) % 24)::text, 2, '0') || ':' || lpad((((v_existing_start::int % 60) + 60) % 60)::text, 2, '0');
          v_end_time := lpad((((floor(v_existing_end / 60)::int % 24) + 24) % 24)::text, 2, '0') || ':' || lpad((((v_existing_end::int % 60) + 60) % 60)::text, 2, '0');
          v_window_text := CASE WHEN v_start_date = v_end_date
            THEN to_char(v_start_date, 'DD Mon') || ' (' || v_start_time || '–' || v_end_time || ')'
            ELSE to_char(v_start_date, 'DD Mon') || ' ' || v_start_time || ' to ' || to_char(v_end_date, 'DD Mon') || ' ' || v_end_time
          END;
          RAISE EXCEPTION 'This driver needs at least %h rest around % → %, % — pick a different driver, or override with a reason.',
            round(v_rest_min / 60, 1), r.origin, r.destination, v_window_text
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
  v_start_date date; v_end_date date; v_start_time text; v_end_time text; v_window_text text;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF v_route.id IS NULL THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_administer_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  SELECT fleet_id INTO v_fleet_id FROM vehicles WHERE id = v_route.vehicle_id;

  IF p_fleet_staff_id IS NOT NULL AND NOT driver_duty_rule_overridden(p_route_id, p_date, 'outbound', 'rest_gap') THEN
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
          v_start_date := p_date + floor(v_existing_start / 1440)::int;
          v_end_date := p_date + floor(v_existing_end / 1440)::int;
          v_start_time := lpad((((floor(v_existing_start / 60)::int % 24) + 24) % 24)::text, 2, '0') || ':' || lpad((((v_existing_start::int % 60) + 60) % 60)::text, 2, '0');
          v_end_time := lpad((((floor(v_existing_end / 60)::int % 24) + 24) % 24)::text, 2, '0') || ':' || lpad((((v_existing_end::int % 60) + 60) % 60)::text, 2, '0');
          v_window_text := CASE WHEN v_start_date = v_end_date
            THEN to_char(v_start_date, 'DD Mon') || ' (' || v_start_time || '–' || v_end_time || ')'
            ELSE to_char(v_start_date, 'DD Mon') || ' ' || v_start_time || ' to ' || to_char(v_end_date, 'DD Mon') || ' ' || v_end_time
          END;
          RAISE EXCEPTION 'This driver needs at least %h rest around % → %, % — pick a different driver, or override with a reason.',
            round(v_rest_min / 60, 1), r.origin, r.destination, v_window_text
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
