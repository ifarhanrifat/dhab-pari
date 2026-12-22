-- Real gap found live, 2026-12-22: a confirmed seat booking never got
-- any "your bus leaves soon" reminder -- push infra for bookings
-- already exists and works (portal_notifications + its push-dispatch
-- trigger), nothing ever inserted a row for this case. One new column
-- to dedupe (can't key off portal_notifications, which has no booking
-- reference column) and one cron-driven sweep, same shape as the
-- existing committee-water-dues-reminder/shadi-advance-sweep cron jobs.
ALTER TABLE ride_bookings ADD COLUMN IF NOT EXISTS departure_reminder_sent_at timestamptz;

CREATE OR REPLACE FUNCTION public.send_ride_departure_reminders() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r RECORD; v_count int := 0; v_departure timestamptz;
BEGIN
  FOR r IN
    SELECT rb.id, rb.portal_user_id, rb.direction, rb.travel_date, rb.tenant_id,
      vr.origin, vr.destination, vr.departure_time, vr.return_departure_time
    FROM ride_bookings rb
    JOIN vehicle_routes vr ON vr.id = rb.route_id
    WHERE rb.status = 'confirmed' AND rb.departure_reminder_sent_at IS NULL
      AND rb.boarded_at IS NULL AND rb.dropped_off_at IS NULL
    FOR UPDATE OF rb SKIP LOCKED
  LOOP
    v_departure := (r.travel_date + COALESCE(CASE WHEN r.direction = 'return' THEN r.return_departure_time ELSE r.departure_time END, '00:00'::time)) AT TIME ZONE 'Asia/Karachi';
    CONTINUE WHEN v_departure IS NULL OR v_departure - now() NOT BETWEEN interval '90 minutes' AND interval '150 minutes';

    UPDATE ride_bookings SET departure_reminder_sent_at = now() WHERE id = r.id;
    IF r.portal_user_id IS NOT NULL THEN
      INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
      VALUES (r.portal_user_id, 'ride_booking_departure_reminder', 'Your bus leaves soon',
        'Your seat for ' || r.origin || ' → ' || r.destination || ' departs around ' || to_char(v_departure AT TIME ZONE 'Asia/Karachi', 'HH12:MI AM') || ' today.',
        '/accounts', r.tenant_id);
    END IF;
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END;
$$;

REVOKE ALL ON FUNCTION public.send_ride_departure_reminders() FROM PUBLIC, anon, authenticated;

SELECT cron.schedule('ride-booking-departure-reminder', '*/15 * * * *', $$SELECT send_ride_departure_reminders()$$);
