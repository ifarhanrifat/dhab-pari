-- F9 (Dec 27 fix order, Part 4 features), departure-reminder half:
-- "Departure reminder (evening before, 2 hours before)". Mirrors the
-- existing sweep-job pattern (run_ghost_departure_sweep,
-- run_ride_booking_response_sweep etc.) -- a single function run every
-- 15 minutes, dedup'd per booking via a unique link so a booking can
-- only ever get each reminder once, same technique
-- training_session_reminders already uses.
CREATE OR REPLACE FUNCTION public.run_ride_booking_departure_reminders()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_now timestamptz := now();
  v_today date := (v_now AT TIME ZONE 'Asia/Karachi')::date;
  v_hour int := extract(hour FROM (v_now AT TIME ZONE 'Asia/Karachi'))::int;
  v_sent_evening int := 0;
  v_sent_2h int := 0;
  r record;
BEGIN
  -- Evening before: any time from 18:00 PKT onward the day before travel.
  IF v_hour >= 18 THEN
    FOR r IN
      SELECT rb.id, rb.portal_user_id, rb.route_id, rb.travel_date,
             CASE WHEN rb.direction = 'return' THEN vr.return_departure_time ELSE vr.departure_time END AS dep_time,
             vr.origin, vr.destination, vr.origin_ur, vr.destination_ur
        FROM ride_bookings rb
        JOIN vehicle_routes vr ON vr.id = rb.route_id
       WHERE rb.status = 'confirmed' AND rb.travel_date = v_today + 1
         AND NOT EXISTS (
           SELECT 1 FROM portal_notifications pn
           WHERE pn.event_type = 'ride_booking_departure_reminder_evening'
             AND pn.link = '/portal/marketplace/route/' || rb.route_id || '?booking=' || rb.id
         )
    LOOP
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
      VALUES (r.portal_user_id, 'ride_booking_departure_reminder_evening', 'Travel tomorrow', 'کل سفر ہے',
        'Your ' || r.origin || ' → ' || r.destination || ' trip is tomorrow (' || to_char(r.travel_date, 'DD Mon YYYY') || ')'
          || COALESCE(' at ' || to_char(r.dep_time, 'HH12:MI AM'), '') || '.',
        'آپ کا ' || COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کا سفر کل (' || to_char(r.travel_date, 'DD Mon YYYY') || ')'
          || COALESCE(' بوقت ' || to_char(r.dep_time, 'HH12:MI AM'), '') || ' ہے۔',
        '/portal/marketplace/route/' || r.route_id || '?booking=' || r.id);
      v_sent_evening := v_sent_evening + 1;
    END LOOP;
  END IF;

  -- 2 hours before: a 15-minute catch window (105-120 min out) matching
  -- this function's own cron cadence, so it fires exactly once per
  -- booking without needing a tighter clock.
  FOR r IN
    SELECT rb.id, rb.portal_user_id, rb.route_id, rb.travel_date,
           CASE WHEN rb.direction = 'return' THEN vr.return_departure_time ELSE vr.departure_time END AS dep_time,
           vr.origin, vr.destination, vr.origin_ur, vr.destination_ur
      FROM ride_bookings rb
      JOIN vehicle_routes vr ON vr.id = rb.route_id
     WHERE rb.status = 'confirmed'
       AND (CASE WHEN rb.direction = 'return' THEN vr.return_departure_time ELSE vr.departure_time END) IS NOT NULL
       AND extract(epoch FROM (
             ((rb.travel_date + (CASE WHEN rb.direction = 'return' THEN vr.return_departure_time ELSE vr.departure_time END)) AT TIME ZONE 'Asia/Karachi') - v_now
           )) / 60 BETWEEN 105 AND 120
       AND NOT EXISTS (
         SELECT 1 FROM portal_notifications pn
         WHERE pn.event_type = 'ride_booking_departure_reminder_2h'
           AND pn.link = '/portal/marketplace/route/' || rb.route_id || '?booking=' || rb.id
       )
  LOOP
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (r.portal_user_id, 'ride_booking_departure_reminder_2h', 'Departing soon', 'جلد روانگی',
      'Your ' || r.origin || ' → ' || r.destination || ' trip departs at ' || to_char(r.dep_time, 'HH12:MI AM') || ' today — about 2 hours from now.',
      'آپ کا ' || COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کا سفر آج بوقت ' || to_char(r.dep_time, 'HH12:MI AM') || ' روانہ ہو گا — تقریباً 2 گھنٹے بعد۔',
      '/portal/marketplace/route/' || r.route_id || '?booking=' || r.id);
    v_sent_2h := v_sent_2h + 1;
  END LOOP;

  RETURN jsonb_build_object('evening_reminders_sent', v_sent_evening, 'two_hour_reminders_sent', v_sent_2h);
END;
$function$;

SELECT cron.schedule('ride-booking-departure-reminders', '*/15 * * * *', $$SELECT run_ride_booking_departure_reminders()$$);
