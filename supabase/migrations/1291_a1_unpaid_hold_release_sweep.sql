-- A1 fix, Dec 27 retest, final piece: a reserved_unpaid hold (1288/
-- 1289) must not sit on a seat forever if nobody ever pays. Release it
-- automatically 30 minutes before departure (freeing the seat for
-- someone who'll actually pay), with a rider warning at 60 minutes.
-- Dedup column mirrors 1129's departure_reminder_sent_at pattern but is
-- kept separate since that one is a general confirmed-booking reminder,
-- unrelated to this unpaid-hold-specific warning.

ALTER TABLE ride_bookings ADD COLUMN IF NOT EXISTS unpaid_hold_reminder_sent_at timestamptz;

CREATE OR REPLACE FUNCTION public.run_unpaid_hold_release_sweep()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE r record;
BEGIN
  -- 60-minute warning, once per booking.
  FOR r IN
    SELECT b.id, b.ticket_no, b.portal_user_id,
      (CASE WHEN b.direction = 'return' THEN (b.travel_date + vr.return_departure_time) ELSE (b.travel_date + vr.departure_time) END) AT TIME ZONE 'Asia/Karachi' AS departure_ts
    FROM ride_bookings b JOIN vehicle_routes vr ON vr.id = b.route_id
    WHERE b.status = 'reserved_unpaid' AND b.unpaid_hold_reminder_sent_at IS NULL
  LOOP
    IF r.departure_ts IS NOT NULL AND now() >= r.departure_ts - interval '60 minutes' AND now() < r.departure_ts - interval '30 minutes' THEN
      UPDATE ride_bookings SET unpaid_hold_reminder_sent_at = now() WHERE id = r.id;
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
      VALUES (r.portal_user_id, 'ride_booking_unpaid_hold_expiring',
        'Pay now — your seat hold expires soon', 'ابھی ادائیگی کریں — آپ کی نشست کی مہلت جلد ختم ہو رہی ہے',
        'Ticket ' || r.ticket_no || ': this seat releases in 30 minutes unless you pay at boarding or the driver marks it collected.',
        'ٹکٹ ' || r.ticket_no || ': اگر سوار ہوتے وقت ادائیگی نہ ہوئی یا ڈرائیور نے وصولی کا نشان نہ لگایا تو یہ نشست 30 منٹ میں خالی ہو جائے گی۔',
        '/portal/marketplace/trips');
    END IF;
  END LOOP;

  -- Release at 30 minutes before departure.
  FOR r IN
    SELECT b.id, b.ticket_no, b.portal_user_id, b.route_id, b.seats, vr.tenant_id, vr.origin, vr.destination,
      (CASE WHEN b.direction = 'return' THEN (b.travel_date + vr.return_departure_time) ELSE (b.travel_date + vr.departure_time) END) AT TIME ZONE 'Asia/Karachi' AS departure_ts
    FROM ride_bookings b JOIN vehicle_routes vr ON vr.id = b.route_id
    WHERE b.status = 'reserved_unpaid'
  LOOP
    IF r.departure_ts IS NOT NULL AND now() >= r.departure_ts - interval '30 minutes' THEN
      UPDATE ride_bookings SET status = 'cancelled', cancelled_at = now(), cancellation_reason = 'Unpaid pay-at-boarding hold auto-released 30 minutes before departure'
      WHERE id = r.id;
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
      VALUES (r.portal_user_id, 'ride_booking_unpaid_hold_released',
        'Unpaid seat hold released', 'غیر ادا شدہ نشست خالی کر دی گئی',
        'Ticket ' || r.ticket_no || ' on ' || r.origin || ' → ' || r.destination || ' was released because it was never paid.',
        'ٹکٹ ' || r.ticket_no || ' (' || r.origin || ' → ' || r.destination || ') خالی کر دیا گیا کیونکہ ادائیگی نہیں ہوئی۔',
        '/portal/marketplace/trips');
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
      SELECT rec.portal_user_id, 'route_unpaid_hold_released', 'Unpaid hold released', 'غیر ادا شدہ نشست خالی',
        r.seats || ' seat(s), ticket ' || r.ticket_no || ', released unpaid 30 minutes before departure.',
        r.seats || ' نشست(یں)، ٹکٹ ' || r.ticket_no || '، ادائیگی نہ ہونے پر روانگی سے 30 منٹ پہلے خالی کر دی گئیں۔',
        '/portal/fleet/bookings?route=' || r.route_id, r.tenant_id
      FROM fleet_ops_recipients(r.route_id) rec;
    END IF;
  END LOOP;
END;
$function$;
REVOKE ALL ON FUNCTION public.run_unpaid_hold_release_sweep() FROM PUBLIC, anon, authenticated;
SELECT cron.schedule('unpaid-hold-release-sweep', '*/5 * * * *', $$SELECT run_unpaid_hold_release_sweep()$$);
