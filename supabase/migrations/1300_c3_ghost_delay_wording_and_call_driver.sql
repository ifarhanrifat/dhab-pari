-- C3 (Dec 27 fix order, part of docs/overnight-order-dec28.md): owner
-- overview noise for a trip that never started.
--
-- Two real gaps, both confirmed by reading run_ghost_departure_sweep
-- (1170) and fleet_vehicle_schedule's own consumers (fleet/page.tsx,
-- drive/page.tsx):
--   1. not_run_reason is a single plain-English sentence
--      ("No driver activity within 6.0 hours of the scheduled
--      departure.") with no Urdu counterpart, unlike every other
--      sweep-generated string in this function (title/title_ur,
--      body/body_ur pairs) -- it was rendered raw, in English, glued
--      onto the Urdu "سفر نہیں ہوا" label.
--   2. fleet_vehicle_schedule never returned a driver phone number, so
--      a never-started trip had no "call driver" action available --
--      only a GPS/live-distance estimate, which reads as if the
--      vehicle is already moving when it demonstrably is not.

ALTER TABLE route_day_delays ADD COLUMN IF NOT EXISTS not_run_reason_ur text;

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
  v_not_run_reason text;
  v_not_run_reason_ur text;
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
    IF v_existing_found AND v_existing.not_run THEN CONTINUE; END IF;
    IF v_existing_found AND NOT v_existing.auto_detected THEN CONTINUE; END IF;

    IF v_minutes_overdue >= v_stale_ceiling_min THEN
      v_not_run_reason := 'No driver activity within ' || round(v_stale_ceiling_min / 60.0, 1) || ' hours of the scheduled departure.';
      v_not_run_reason_ur := 'مقررہ روانگی کے ' || round(v_stale_ceiling_min / 60.0, 1) || ' گھنٹے بعد بھی ڈرائیور کی کوئی سرگرمی موجود نہیں۔';
      IF v_existing_found THEN
        UPDATE route_day_delays SET not_run = true, not_run_reason = v_not_run_reason, not_run_reason_ur = v_not_run_reason_ur, delay_minutes = round(v_minutes_overdue)::int
          WHERE route_id = r.route_id AND travel_date = v_today AND direction = 'outbound';
      ELSE
        INSERT INTO route_day_delays (route_id, travel_date, direction, delay_minutes, note, marked_by, auto_detected, pre_departure, not_run, not_run_reason, not_run_reason_ur)
        VALUES (r.route_id, v_today, 'outbound', round(v_minutes_overdue)::int, 'The route has not started yet.', v_owner_portal_user_id, true, true, true, v_not_run_reason, v_not_run_reason_ur);
      END IF;

      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
      SELECT DISTINCT rb.portal_user_id, 'route_not_run', 'Trip did not run', 'سفر نہیں ہوا',
        r.origin || ' → ' || r.destination || ' on ' || to_char(v_today, 'DD Mon') || ' did not run. You can cancel this booking without any late-cancellation penalty from your ticket.',
        COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کا ' || to_char(v_today, 'DD Mon')
          || ' کا سفر نہیں ہوا۔ آپ اپنے ٹکٹ سے بغیر کسی تاخیری جرمانے کے یہ بکنگ منسوخ کر سکتے ہیں۔',
        '/portal/marketplace/route/' || r.route_id, r.tenant_id
      FROM ride_bookings rb WHERE rb.route_id = r.route_id AND rb.travel_date = v_today AND rb.direction = 'outbound'
        AND rb.status IN ('announced', 'confirmed');
      CONTINUE;
    END IF;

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

-- fleet_vehicle_schedule: add not_run_reason_ur and a driver phone
-- (the established coalesce(pu.mobile, v.owner_mobile) pattern already
-- used by 1182/1196/1206/1216's bus-detail driver block) so the
-- frontend can show a "call driver" action instead of a GPS estimate
-- once a trip is confirmed overdue with no driver activity.
CREATE OR REPLACE FUNCTION public.fleet_vehicle_schedule(p_fleet_id uuid, p_date date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  DECLARE
    v_today date := COALESCE(p_date, (now() AT TIME ZONE 'Asia/Karachi')::date);
    v_dow int := extract(dow FROM v_today)::int;
    v_result jsonb;
  BEGIN
    IF NOT (EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
        OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id())) THEN
      RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
    END IF;

    SELECT COALESCE(jsonb_agg(row ORDER BY row->>'origin'), '[]'::jsonb) INTO v_result FROM (
      SELECT jsonb_build_object(
        'vehicle_id', v.id, 'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type, 'vehicle_number', v.vehicle_number,
        'total_seats', v.total_seats,
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'service_code', vr.service_code,
        'origin_ur', vr.origin_ur, 'destination_ur', vr.destination_ur,
        'is_active', vr.is_active, 'departure_time', vr.departure_time, 'return_departure_time', vr.return_departure_time,
        'return_wait_minutes', vr.return_wait_minutes, 'is_two_way', vr.is_two_way, 'days_of_week', vr.days_of_week,
        'return_days_of_week', vr.return_days_of_week,
        'runs_today', v_dow = ANY(vr.days_of_week),
        'state', CASE
          WHEN NOT vr.is_active THEN 'closed'
          WHEN NOT (v_dow = ANY(vr.days_of_week)) THEN 'not_scheduled_today'
          WHEN COALESCE(delay.not_run, false) THEN 'not_run'
          WHEN last_run.id IS NULL AND COALESCE(delay.pre_departure, false) THEN 'ghost_delayed'
          WHEN last_run.id IS NULL THEN 'not_started'
          WHEN last_run.direction = 'outbound' AND last_run.ended_at IS NULL THEN 'outbound_in_progress'
          WHEN last_run.direction = 'outbound' AND last_run.ended_at IS NOT NULL THEN 'waiting_at_destination'
          WHEN last_run.direction = 'return' AND last_run.ended_at IS NULL THEN 'return_in_progress'
          ELSE 'completed_today'
        END,
        'current_driver_name', COALESCE(eff.driver_name, v.owner_name),
        'current_driver_phone', COALESCE(pu.mobile, v.owner_mobile),
        'covered_by_substitute', COALESCE(eff.via IN ('same_day_substitute', 'roster_override'), false),
        'last_run_started_at', last_run.started_at, 'last_run_outbound_arrived_at', last_run.outbound_arrived_at,
        'delay_minutes', delay.delay_minutes, 'delay_note', delay.note, 'delay_auto_detected', COALESCE(delay.auto_detected, false),
        'not_run_reason', delay.not_run_reason, 'not_run_reason_ur', delay.not_run_reason_ur,
        'driver_home_terminal_city', ht.city, 'driver_home_terminal_name', ht.name,
        'driver_checked_in', att.check_in_at IS NOT NULL,
        'driver_check_in_at', att.check_in_at,
        'driver_on_leave', eff.fleet_staff_id IS NOT NULL AND EXISTS (SELECT 1 FROM driver_leave dl WHERE dl.fleet_staff_id = eff.fleet_staff_id AND dl.leave_date = v_today),
        'driver_live_distance_km', CASE WHEN rll.lat IS NOT NULL AND COALESCE(vr.origin_lat, ht.lat) IS NOT NULL
          THEN round(haversine_km(rll.lat::numeric, rll.lng::numeric, COALESCE(vr.origin_lat, ht.lat::numeric), COALESCE(vr.origin_lng, ht.lng::numeric)), 1)
          ELSE NULL END,
        'driver_live_updated_at', rll.updated_at
      ) AS row
      FROM vehicles v
      JOIN LATERAL (
        SELECT * FROM vehicle_routes vr2 WHERE vr2.vehicle_id = v.id
        ORDER BY vr2.is_active DESC, vr2.created_at DESC NULLS LAST LIMIT 1
      ) vr ON true
      LEFT JOIN LATERAL (
        SELECT id, direction, started_at, ended_at, outbound_arrived_at
        FROM route_runs WHERE route_id = vr.id AND started_at::date = v_today
        ORDER BY started_at DESC LIMIT 1
      ) last_run ON true
      LEFT JOIN route_day_delays delay ON delay.route_id = vr.id AND delay.travel_date = v_today
        AND delay.direction = CASE WHEN last_run.direction = 'return' THEN 'return' ELSE 'outbound' END
      LEFT JOIN LATERAL effective_route_driver(vr.id, v_today) eff ON true
      LEFT JOIN portal_users pu ON pu.id = eff.portal_user_id
      LEFT JOIN fleet_counters ht ON ht.id = (SELECT home_terminal_id FROM fleet_staff WHERE id = eff.fleet_staff_id)
      LEFT JOIN LATERAL (
        SELECT dal.check_in_at FROM driver_attendance_log dal
        WHERE dal.fleet_staff_id = eff.fleet_staff_id AND dal.check_in_at::date = v_today AND dal.check_out_at IS NULL
        ORDER BY dal.check_in_at DESC LIMIT 1
      ) att ON true
      LEFT JOIN route_live_locations rll ON rll.route_id = vr.id AND rll.portal_user_id = eff.portal_user_id
      WHERE v.fleet_id = p_fleet_id AND v.is_active
    ) rows;
    RETURN v_result;
  END;
  $function$;
