-- Dec 29 fix order, A7 (partial -- see morning report for what's
-- deliberately NOT done here): "Roster breaks driver rules and allows
-- impossible duties."
--
-- Reproduced exactly as reported, reading set_route_day_driver's own
-- logic (1173, the current live body, confirmed via grep -- no later
-- redefinition exists): its rest-before-next-duty check (added 1173,
-- "2.7 driver rest time") only ever compares the route being assigned
-- against OTHER routes on the same fleet (`WHERE ... AND vr2.id !=
-- p_route_id`) -- a route's own next/previous scheduled occurrence
-- was deliberately excluded, on the reasoning (1173's own comment)
-- that "it's the route's existing recurring cadence, already running
-- today under exactly this driver by default." That reasoning holds
-- for an ordinary same-day round trip, but breaks down exactly when a
-- single day's duty is itself very long (QA Driver Bus One's
-- Peshawar->Karachi, reported as a 48h duty): the SAME route assigned
-- to the SAME driver two calendar days later (Dec 29 7 AM, then Dec
-- 31 7 AM) is really a second, genuinely separate occurrence with
-- zero rest in between, not "the same recurring cadence" -- and
-- because it's the same route_id, the existing check skipped it
-- entirely. The Coaster Three case (Dec 30/31, "overlapping duties
-- the double-booking fix from 1163 doesn't catch") is the same gap:
-- outbound and return legs of one bidirectional route share one
-- route_id, so consecutive-day duties on it were never compared
-- either.
--
-- Fix: still skip comparing the exact (route, date) pair being
-- written right now against itself (meaningless), but no longer
-- exclude the route's OWN other occurrences the way every other
-- route always was. Widened the day_offset scan from [-1,0,1] to
-- [-3..3] so a multi-day duty (up to ~4 days busy-window) compares
-- correctly in both directions -- still not unbounded; see note
-- below.
--
-- Also bumped the rest-hour default from 8 to 10, per Part C rule 2
-- (Rizwan's main chat, docs/fix-order-dec29.md): "Rest before the
-- next duty: 10 hours at least." Only affects a fleet that never set
-- its own site_settings 'driver_min_rest_hours' row -- any fleet that
-- already configured a real value keeps it unchanged.
--
-- Deliberately NOT done in this migration -- flagged in the morning
-- report as a separate, larger undertaking needing its own session:
-- the two-driver requirement for routes over 365km/8h (Part C rule 1,
-- needs a real driver_2 column + "block sale/Start until set" wired
-- into place_ride_booking/record_manual_booking/route start, not just
-- roster assignment), the co-driver "moving-bus time is a break, not
-- rest" distinction (rule 3, needs the co-driver concept to exist
-- first), typed-override-with-audit-log (rule 4 -- today this
-- function has no override path at all, it's a hard block), the
-- route-has-no-return-leg / can't-be-back-in-time warnings, and every
-- warning-tier rule (5h stint, 8h/day-48h/week driving, 24h weekly
-- rest, positioning, document-expiry, the availability board,
-- overtime at 2x). A day_offset range beyond roughly +/-4 days (a
-- duty longer than that) still wouldn't be caught by this version
-- either -- a real fix for arbitrarily long duties needs true interval
-- math across however many days the duty spans, not a fixed scan
-- window; this migration only widens the window enough to cover the
-- two concretely reported cases.
--
-- Check (read-only, after applying): reproduce case 1 exactly --
--   select set_route_day_driver(<QA Driver Bus One's Peshawar->Karachi route_id>, '2026-12-29', <his fleet_staff_id>);
--   select set_route_day_driver(<same route_id>, '2026-12-31', <same fleet_staff_id>);
-- the second call should now raise the rest-hours exception naming
-- the Dec 29 duty, instead of succeeding silently.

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

    SELECT COALESCE((SELECT value::numeric FROM site_settings WHERE key = 'driver_min_rest_hours' LIMIT 1), 10) * 60 INTO v_rest_min;

    SELECT * INTO v_new_start, v_new_end FROM route_busy_window(v_route.departure_time, v_route.return_departure_time, v_route.route_duration_min);
    FOR r IN
      SELECT vr2.id, vr2.origin, vr2.destination, vr2.departure_time, vr2.return_departure_time, vr2.route_duration_min, d.day_offset, (p_date + d.day_offset) AS r_date
      FROM vehicle_routes vr2 JOIN vehicles v2 ON v2.id = vr2.vehicle_id
      CROSS JOIN (VALUES (-3), (-2), (-1), (0), (1), (2), (3)) AS d(day_offset)
      WHERE v2.fleet_id = v_fleet_id AND vr2.is_active AND vr2.departure_time IS NOT NULL
        AND (vr2.id != p_route_id OR (p_date + d.day_offset) != p_date)
        AND extract(dow FROM (p_date + d.day_offset))::int = ANY(vr2.days_of_week)
    LOOP
      SELECT eff.fleet_staff_id INTO v_other_staff FROM effective_route_driver(r.id, r.r_date) eff;
      IF v_other_staff = p_fleet_staff_id THEN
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
