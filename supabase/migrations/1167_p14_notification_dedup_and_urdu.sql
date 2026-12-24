-- P14, 2026-12-24: two real bugs found in the live notification-emitting
-- functions, confirmed via pg_get_functiondef against the linked database
-- (not against migration-file archaeology, since several of these have been
-- edited in place across many migrations since):
--
-- 1. set_route_day_delay() -- the staff "mark delayed" RPC -- inserted a
--    brand new portal_notifications row for every rider on every single
--    call, with no dedup. Staff nudging the same delay (or re-saving the
--    same number to add a note) fired a fresh, identically-worded alert
--    each time -- this is the "~25 copies of the same text" complaint.
--    Fixed by updating an existing *unread* 'route_delayed' notification
--    for the same route/date/direction/rider in place (bumping created_at
--    so it resurfaces as new) instead of inserting a duplicate, and only
--    inserting fresh rows for riders with no such unread notification.
--
-- 2. run_ghost_departure_sweep()'s 'route_ghost_departure' alert (the
--    owner/staff-facing "no driver activity" dispatch-board notice) had no
--    title_ur/body_ur at all, unlike every other notification this
--    function emits. Added Urdu text matching this file's own existing
--    style for the function's other alerts (relative delay in minutes,
--    no absolute clock time spelled out, since none of this function's
--    other Urdu bodies do that either).
--
-- No parameter list changed on either function, so no DROP FUNCTION is
-- needed before these CREATE OR REPLACE statements.

CREATE OR REPLACE FUNCTION public.set_route_day_delay(p_route_id uuid, p_travel_date date, p_direction character varying DEFAULT 'outbound'::character varying, p_delay_minutes integer DEFAULT NULL::integer, p_note character varying DEFAULT NULL::character varying)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_vehicle_id uuid; v_route vehicle_routes%ROWTYPE; v_was_delayed boolean;
  v_origin_ur varchar; v_destination_ur varchar;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_administer_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'Only a fleet manager or the owner can mark a delay.' USING ERRCODE = 'P0001'; END IF;
  v_origin_ur := COALESCE(v_route.origin_ur, v_route.origin);
  v_destination_ur := COALESCE(v_route.destination_ur, v_route.destination);

  v_was_delayed := EXISTS (SELECT 1 FROM route_day_delays WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction);

  IF p_delay_minutes IS NULL OR p_delay_minutes <= 0 THEN
    DELETE FROM route_day_delays WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction;
    IF v_was_delayed THEN
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
      SELECT DISTINCT rb.portal_user_id, 'route_delay_cleared', 'Back on time', 'وقت پر واپس آ گئی',
        v_route.origin || ' → ' || v_route.destination || ' is running on time again.',
        v_origin_ur || ' سے ' || v_destination_ur || ' کا سفر دوبارہ وقت پر چل رہا ہے۔',
        '/portal/marketplace/route/' || p_route_id
      FROM ride_bookings rb WHERE rb.route_id = p_route_id AND rb.travel_date = p_travel_date AND rb.direction = p_direction
        AND rb.status IN ('announced', 'confirmed');
    END IF;
  ELSE
    INSERT INTO route_day_delays (route_id, travel_date, direction, delay_minutes, note, marked_by, auto_detected)
    VALUES (p_route_id, p_travel_date, p_direction, p_delay_minutes, nullif(trim(coalesce(p_note, '')), ''), current_portal_user_id(), false)
    ON CONFLICT (route_id, travel_date, direction) DO UPDATE SET
      delay_minutes = p_delay_minutes, note = nullif(trim(coalesce(p_note, '')), ''), marked_by = current_portal_user_id(), marked_at = now(), auto_detected = false;

    -- Dedup: refresh an existing unread 'route_delayed' alert for this
    -- route/date/direction/rider instead of piling on a new one.
    WITH recipients AS (
      SELECT DISTINCT rb.portal_user_id FROM ride_bookings rb
      WHERE rb.route_id = p_route_id AND rb.travel_date = p_travel_date AND rb.direction = p_direction
        AND rb.status IN ('announced', 'confirmed')
    ),
    refreshed AS (
      UPDATE portal_notifications pn SET
        title = 'Running late', title_ur = 'تاخیر سے چل رہی ہے',
        body = v_route.origin || ' → ' || v_route.destination || ' is running about ' || p_delay_minutes || ' minutes late.'
          || CASE WHEN p_note IS NOT NULL AND trim(p_note) != '' THEN ' ' || p_note ELSE '' END,
        body_ur = v_origin_ur || ' سے ' || v_destination_ur || ' کا سفر تقریباً ' || p_delay_minutes || ' منٹ تاخیر سے چل رہا ہے۔'
          || CASE WHEN p_note IS NOT NULL AND trim(p_note) != '' THEN ' ' || p_note ELSE '' END,
        is_read = false, created_at = now()
      FROM recipients r
      WHERE pn.portal_user_id = r.portal_user_id AND pn.event_type = 'route_delayed'
        AND pn.link = '/portal/marketplace/route/' || p_route_id AND pn.is_read = false
      RETURNING pn.portal_user_id
    )
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    SELECT r.portal_user_id, 'route_delayed', 'Running late', 'تاخیر سے چل رہی ہے',
      v_route.origin || ' → ' || v_route.destination || ' is running about ' || p_delay_minutes || ' minutes late.'
        || CASE WHEN p_note IS NOT NULL AND trim(p_note) != '' THEN ' ' || p_note ELSE '' END,
      v_origin_ur || ' سے ' || v_destination_ur || ' کا سفر تقریباً ' || p_delay_minutes || ' منٹ تاخیر سے چل رہا ہے۔'
        || CASE WHEN p_note IS NOT NULL AND trim(p_note) != '' THEN ' ' || p_note ELSE '' END,
      '/portal/marketplace/route/' || p_route_id
    FROM recipients r
    WHERE r.portal_user_id NOT IN (SELECT portal_user_id FROM refreshed);
  END IF;
END;
$function$;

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
    SELECT vr.id AS route_id, vr.vehicle_id, vr.origin, vr.destination, vr.origin_ur, vr.destination_ur, vr.departure_time, vr.tenant_id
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

      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
      SELECT DISTINCT pu_id, 'route_ghost_departure', 'Route has not started', 'سفر ابھی شروع نہیں ہوا',
        r.origin || ' → ' || r.destination || ' was due to depart at ' || to_char(r.departure_time, 'HH12:MI AM')
          || ' and still has no driver activity (' || round(v_minutes_overdue)::int || ' min overdue). Reassign the bus from the Dispatch board if it cannot make it.',
        COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کا سفر ابھی تک شروع نہیں ہوا، مقررہ وقت سے '
          || round(v_minutes_overdue)::int || ' منٹ تاخیر ہو چکی ہے اور ڈرائیور کی کوئی سرگرمی موجود نہیں۔ اگر یہ روانہ نہیں ہو سکتی تو ڈسپیچ بورڈ سے بس تبدیل کریں۔',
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
