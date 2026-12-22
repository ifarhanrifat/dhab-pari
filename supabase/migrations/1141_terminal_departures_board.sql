-- Second fix-list, item 5: terminal departures board.
--
-- 1. fleet_terminal_schedule() only ever showed a route at a terminal
--    when someone had explicitly added a route_stops row linking that
--    route to that fleet_counters row. Confirmed live: of 3 active
--    Peshawar-Karachi routes (QA-COA-03/QA-BUS-01/QA-BUS-02), only
--    QA-COA-03 had that link -- the other two simply never had stops
--    added, so they were invisible to this RPC even though their own
--    vehicle_routes.origin/destination IS "Peshawar"/"Karachi" in
--    plain text. Widened to also match a route's own origin/
--    destination city text against a terminal, using the route's own
--    departure_time/return_departure_time (no route_stops row needed
--    for a route's own start/end point -- only a genuine via-stop needs
--    one), but only when that city name is unambiguous within the
--    fleet (exactly one terminal with that city), so two same-named
--    terminals don't produce a guess.
--
-- 2. fleet_counter_cash_positions() was owner-only (or platform-admin),
--    with no fleet_staff_role_has_permission check at all -- so an
--    accountant (who now has unconditional cash access per 1139) saw
--    an empty array and "No booking counters added yet" even with 8
--    real terminals, same bug class fleet_vehicle_cash_positions had
--    before 1136 fixed it. Same gate now.
--
-- 3. my_terminal_departures_board(): Terminal Staff's own landing
--    screen (Section 2 currently points them at the general Bookings
--    page as a placeholder) -- today's departures through THEIR OWN
--    terminal only (today both Karachi-counter and Peshawar-terminal
--    staff see every fleet trip, unrelated routes included), reusing
--    fleet_vehicle_schedule's already-correct state/delay logic rather
--    than recomputing it, plus a seats-booked/boarded count per route.

CREATE OR REPLACE FUNCTION public.fleet_terminal_schedule(p_fleet_id uuid)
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

  RETURN COALESCE((
    SELECT jsonb_agg(row ORDER BY terminal_city, terminal_name, sort_time) FROM (
      SELECT jsonb_build_object(
        'stop_id', rs.id, 'counter_id', rs.counter_id, 'terminal_city', fc.city, 'terminal_name', fc.name,
        'arrival_time', rs.arrival_time, 'departure_time', rs.departure_time, 'stop_order', rs.stop_order,
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'is_two_way', vr.is_two_way,
        'days_of_week', vr.days_of_week, 'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type
      ) AS row, fc.city AS terminal_city, fc.name AS terminal_name, COALESCE(rs.arrival_time, rs.departure_time, '00:00'::time) AS sort_time
      FROM route_stops rs
      JOIN fleet_counters fc ON fc.id = rs.counter_id
      JOIN vehicle_routes vr ON vr.id = rs.route_id
      JOIN vehicles v ON v.id = vr.vehicle_id
      WHERE v.fleet_id = p_fleet_id AND vr.is_active

      UNION ALL

      SELECT jsonb_build_object(
        'stop_id', 'origin-' || vr.id, 'counter_id', fc.id, 'terminal_city', fc.city, 'terminal_name', fc.name,
        'arrival_time', NULL, 'departure_time', vr.departure_time, 'stop_order', -1,
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'is_two_way', vr.is_two_way,
        'days_of_week', vr.days_of_week, 'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type
      ) AS row, fc.city AS terminal_city, fc.name AS terminal_name, COALESCE(vr.departure_time, '00:00'::time) AS sort_time
      FROM vehicle_routes vr
      JOIN vehicles v ON v.id = vr.vehicle_id
      JOIN fleet_counters fc ON fc.fleet_id = v.fleet_id AND lower(fc.city) = lower(vr.origin)
      WHERE v.fleet_id = p_fleet_id AND vr.is_active
        AND NOT EXISTS (SELECT 1 FROM route_stops rs2 WHERE rs2.route_id = vr.id AND rs2.counter_id = fc.id)
        AND (SELECT count(*) FROM fleet_counters fc3 WHERE fc3.fleet_id = v.fleet_id AND lower(fc3.city) = lower(vr.origin)) = 1

      UNION ALL

      SELECT jsonb_build_object(
        'stop_id', 'dest-' || vr.id, 'counter_id', fc.id, 'terminal_city', fc.city, 'terminal_name', fc.name,
        'arrival_time', CASE WHEN NOT vr.is_two_way THEN vr.departure_time ELSE NULL END,
        'departure_time', CASE WHEN vr.is_two_way THEN vr.return_departure_time ELSE NULL END, 'stop_order', 1000001,
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'is_two_way', vr.is_two_way,
        'days_of_week', vr.days_of_week, 'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type
      ) AS row, fc.city AS terminal_city, fc.name AS terminal_name, COALESCE(vr.return_departure_time, vr.departure_time, '00:00'::time) AS sort_time
      FROM vehicle_routes vr
      JOIN vehicles v ON v.id = vr.vehicle_id
      JOIN fleet_counters fc ON fc.fleet_id = v.fleet_id AND lower(fc.city) = lower(vr.destination)
      WHERE v.fleet_id = p_fleet_id AND vr.is_active
        AND NOT EXISTS (SELECT 1 FROM route_stops rs2 WHERE rs2.route_id = vr.id AND rs2.counter_id = fc.id)
        AND (SELECT count(*) FROM fleet_counters fc3 WHERE fc3.fleet_id = v.fleet_id AND lower(fc3.city) = lower(vr.destination)) = 1
    ) sub
  ), '[]'::jsonb);
END;
$function$;

CREATE OR REPLACE FUNCTION public.fleet_counter_cash_positions(p_fleet_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE v_result jsonb;
BEGIN
  IF NOT (
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
    OR fleet_staff_role_has_permission(p_fleet_id, (SELECT fs.role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id()), 'cash')
    OR current_admin_permission('manage_parties')
  ) THEN
    RAISE EXCEPTION 'You do not have cash access on this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'counter_id', c.id, 'city', c.city, 'name', c.name,
    'total_collected_pkr', COALESCE(collected.amt, 0), 'total_remitted_pkr', COALESCE(remitted.amt, 0),
    'cash_in_hand_pkr', COALESCE(collected.amt, 0) - COALESCE(remitted.amt, 0)
  ) ORDER BY c.city), '[]'::jsonb) INTO v_result
  FROM fleet_counters c
  LEFT JOIN LATERAL (
    SELECT SUM(mb.total_amount_pkr) AS amt FROM manual_ride_bookings mb
    WHERE mb.counter_id = c.id AND mb.payment_method = 'cash' AND mb.status = 'confirmed'
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r.amount_pkr) AS amt FROM fleet_counter_remittances r WHERE r.counter_id = c.id) remitted ON true
  WHERE c.fleet_id = p_fleet_id;
  RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.my_terminal_departures_board(p_date date DEFAULT NULL::date)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_fleet_id uuid;
  v_counter_id uuid;
  v_counter_city varchar;
  v_counter_name varchar;
  v_today date := COALESCE(p_date, (now() AT TIME ZONE 'Asia/Karachi')::date);
  v_departures jsonb;
BEGIN
  SELECT fs.fleet_id, fs.counter_id INTO v_fleet_id, v_counter_id
  FROM fleet_staff fs WHERE fs.portal_user_id = current_portal_user_id() AND fs.counter_id IS NOT NULL
  LIMIT 1;

  IF v_counter_id IS NULL THEN
    RETURN jsonb_build_object('counter_id', NULL, 'counter_city', NULL, 'counter_name', NULL, 'departures', '[]'::jsonb);
  END IF;

  SELECT city, name INTO v_counter_city, v_counter_name FROM fleet_counters WHERE id = v_counter_id;

  SELECT COALESCE(jsonb_agg(
    s || jsonb_build_object(
      'seats_booked_count', COALESCE(seatinfo.seats_booked, 0),
      'boarded_count', COALESCE(seatinfo.boarded, 0)
    )
    ORDER BY COALESCE(s->>'departure_time', s->>'return_departure_time', '')
  ), '[]'::jsonb) INTO v_departures
  FROM jsonb_array_elements(fleet_vehicle_schedule(v_fleet_id, v_today)) AS s
  LEFT JOIN LATERAL (
    SELECT
      COALESCE((SELECT SUM(seats) FROM ride_bookings WHERE route_id = (s->>'route_id')::uuid AND travel_date = v_today AND status = 'confirmed'), 0)
      + COALESCE((SELECT SUM(seats) FROM manual_ride_bookings WHERE route_id = (s->>'route_id')::uuid AND travel_date = v_today AND status = 'confirmed'), 0)
      AS seats_booked,
      COALESCE((SELECT COUNT(*) FROM ride_bookings WHERE route_id = (s->>'route_id')::uuid AND travel_date = v_today AND status = 'confirmed' AND boarded_at IS NOT NULL), 0)
      + COALESCE((SELECT COUNT(*) FROM manual_ride_bookings WHERE route_id = (s->>'route_id')::uuid AND travel_date = v_today AND status = 'confirmed' AND boarded_at IS NOT NULL), 0)
      AS boarded
  ) seatinfo ON true
  WHERE lower(s->>'origin') = lower(v_counter_city) OR lower(s->>'destination') = lower(v_counter_city)
    OR EXISTS (SELECT 1 FROM route_stops rs WHERE rs.route_id = (s->>'route_id')::uuid AND rs.counter_id = v_counter_id);

  RETURN jsonb_build_object('counter_id', v_counter_id, 'counter_city', v_counter_city, 'counter_name', v_counter_name, 'departures', v_departures);
END;
$function$;

REVOKE ALL ON FUNCTION public.my_terminal_departures_board(date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_terminal_departures_board(date) TO authenticated;

-- 4. run_ghost_departure_sweep() kept updating route_day_delays.
--    delay_minutes to the live elapsed-overdue count on every sweep,
--    forever, for a route that simply never started -- a stale test
--    route scheduled daily with nobody ever running it accumulates an
--    ever-growing, meaningless number (real complaint: "1010 minutes
--    late"). Once a route is this far overdue it's abandoned for the
--    day, not "running very late" -- past a ceiling (default 6 hours,
--    configurable the same way grace/escalation already are) the
--    stored value is capped there and the sweep stops touching that
--    route again for the rest of the day: no further growth, no
--    further escalation notifications. Does not auto-close the route
--    itself -- that's still the owner's call from Dispatch.
CREATE OR REPLACE FUNCTION public.run_ghost_departure_sweep()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_grace_min numeric; v_escalation_min numeric; v_stale_ceiling_min numeric;
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_todow int := extract(dow FROM (now() AT TIME ZONE 'Asia/Karachi'))::int;
  r record;
  v_owner_portal_user_id uuid;
  v_minutes_overdue numeric;
  v_existing route_day_delays%ROWTYPE;
  v_existing_found boolean;
BEGIN
  SELECT COALESCE(value::numeric, 15) INTO v_grace_min FROM site_settings WHERE key = 'ghost_departure_grace_minutes' LIMIT 1;
  SELECT COALESCE(value::numeric, 45) INTO v_escalation_min FROM site_settings WHERE key = 'ghost_departure_escalation_minutes' LIMIT 1;
  SELECT COALESCE(value::numeric, 360) INTO v_stale_ceiling_min FROM site_settings WHERE key = 'ghost_departure_stale_ceiling_minutes' LIMIT 1;

  FOR r IN
    SELECT vr.id AS route_id, vr.vehicle_id, vr.origin, vr.destination, vr.departure_time, vr.tenant_id
    FROM vehicle_routes vr
    WHERE vr.is_active AND vr.departure_time IS NOT NULL
      AND (
        (vr.one_off_date IS NOT NULL AND vr.one_off_date = v_today)
        OR (vr.one_off_date IS NULL AND v_todow = ANY(vr.days_of_week))
      )
      AND NOT EXISTS (SELECT 1 FROM route_runs run WHERE run.route_id = vr.id AND run.started_at::date = v_today)
  LOOP
    v_minutes_overdue := extract(epoch FROM (now() - ((v_today + r.departure_time) AT TIME ZONE 'Asia/Karachi'))) / 60;
    IF v_minutes_overdue < v_grace_min THEN CONTINUE; END IF;

    SELECT v.portal_user_id INTO v_owner_portal_user_id FROM vehicles v WHERE v.id = r.vehicle_id;
    IF v_owner_portal_user_id IS NULL THEN CONTINUE; END IF;

    SELECT * INTO v_existing FROM route_day_delays WHERE route_id = r.route_id AND travel_date = v_today AND direction = 'outbound';
    v_existing_found := FOUND;
    IF v_existing_found AND NOT v_existing.auto_detected THEN CONTINUE; END IF;

    -- Already capped and recorded earlier today -- this route is
    -- abandoned for the day, not newly late. Leave it alone.
    IF v_existing_found AND v_existing.delay_minutes >= v_stale_ceiling_min THEN CONTINUE; END IF;
    v_minutes_overdue := LEAST(v_minutes_overdue, v_stale_ceiling_min);

    IF NOT v_existing_found THEN
      INSERT INTO route_day_delays (route_id, travel_date, direction, delay_minutes, note, marked_by, auto_detected, pre_departure)
      VALUES (r.route_id, v_today, 'outbound', round(v_minutes_overdue)::int, 'The route has not started yet.', v_owner_portal_user_id, true, true);

      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
      SELECT DISTINCT rb.portal_user_id, 'route_delayed', 'Running late', 'تاخیر سے چل رہی ہے',
        r.origin || ' → ' || r.destination || ' has not started yet — about ' || round(v_minutes_overdue)::int || ' minutes past its scheduled departure.',
        r.origin || ' سے ' || r.destination || ' کا سفر ابھی شروع نہیں ہوا — مقررہ وقت سے تقریباً ' || round(v_minutes_overdue)::int || ' منٹ تاخیر ہو چکی ہے۔',
        '/portal/marketplace/route/' || r.route_id, r.tenant_id
      FROM ride_bookings rb WHERE rb.route_id = r.route_id AND rb.travel_date = v_today AND rb.direction = 'outbound'
        AND rb.status IN ('announced', 'confirmed');

      INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
      SELECT DISTINCT pu_id, 'route_ghost_departure', 'Route has not started',
        r.origin || ' → ' || r.destination || ' was due to depart at ' || to_char(r.departure_time, 'HH12:MI AM')
          || ' and still has no driver activity (' || round(v_minutes_overdue)::int || ' min overdue). Reassign the bus from the Dispatch board if it cannot make it.',
        '/portal/fleet/dispatch', r.tenant_id
      FROM (
        SELECT v_owner_portal_user_id AS pu_id
        UNION
        SELECT fs.portal_user_id FROM fleet_staff fs
        WHERE fs.fleet_id = (SELECT fleet_id FROM vehicles WHERE id = r.vehicle_id)
          AND fs.role NOT IN ('driver', 'accountant')
          AND (fs.counter_id IS NULL OR fs.counter_id = route_origin_counter_id(r.route_id))
      ) recipients;
    ELSIF round(v_minutes_overdue)::int != v_existing.delay_minutes THEN
      UPDATE route_day_delays SET delay_minutes = round(v_minutes_overdue)::int
        WHERE route_id = r.route_id AND travel_date = v_today AND direction = 'outbound';

      IF v_minutes_overdue >= v_escalation_min AND v_existing.escalated_notified_at IS NULL THEN
        UPDATE route_day_delays SET escalated_notified_at = now()
          WHERE route_id = r.route_id AND travel_date = v_today AND direction = 'outbound';

        INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
        SELECT DISTINCT rb.portal_user_id, 'route_ghost_departure_escalated', 'Your bus may not be running', 'آپ کی بس شاید نہیں چل رہی',
          r.origin || ' → ' || r.destination || ' still has not started, ' || round(v_minutes_overdue)::int || ' minutes past departure. You can cancel this booking without any late-cancellation penalty from your ticket.',
          r.origin || ' سے ' || r.destination || ' کا سفر اب تک شروع نہیں ہوا، مقررہ وقت سے ' || round(v_minutes_overdue)::int || ' منٹ تاخیر ہو چکی ہے۔ آپ اپنے ٹکٹ سے بغیر کسی تاخیری جرمانے کے یہ بکنگ منسوخ کر سکتے ہیں۔',
          '/portal/marketplace/route/' || r.route_id, r.tenant_id
        FROM ride_bookings rb WHERE rb.route_id = r.route_id AND rb.travel_date = v_today AND rb.direction = 'outbound'
          AND rb.status IN ('announced', 'confirmed');
      END IF;
    END IF;
  END LOOP;
END;
$function$;
