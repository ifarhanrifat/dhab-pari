-- Real ask, 2026-12-05: "what professionals apps use todo if a request
-- made and no driver ever replies" — a seat booking (place_ride_booking,
-- non-catch) had no timeout shorter than "the whole calendar day of
-- travel_date passes" (run_stale_booking_sweep, 826/847/959), which
-- itself only runs once a day at 3am UTC / 8am Karachi. A rider whose
-- driver never responds could sit on a dead 'announced' booking for
-- most of a day with zero feedback — confirmed live against a real
-- account's booking history (kaka_hadi: 8 of 9 ride_bookings ever made
-- ended 'cancelled', several via this exact slow path).
--
-- Adds a second, much faster sweep scoped to ordinary seat requests
-- only (mid-route catches already have their own 2-minute window via
-- catch_request_expires_at, 935 — untouched here). Runs every 5
-- minutes; cancels any 'announced', unaccepted, non-catch seat booking
-- once it's sat unanswered past a configurable minutes threshold
-- (default 20 — short enough to actually feel responsive, long enough
-- that a driver mid-drive or briefly offline isn't punished for a
-- normal delay). The existing once-a-day sweep is left exactly as-is as
-- a backup for anything this one ever misses (e.g. a missed cron tick)
-- — both conditions are compatible, no conflict.

INSERT INTO site_settings (key, value, description) VALUES
  ('ride_booking_response_minutes', '20', 'How long a driver has to respond to an ordinary (non-catch) seat booking request before it auto-cancels and the rider is notified')
ON CONFLICT (tenant_id, key) DO NOTHING;

CREATE OR REPLACE FUNCTION run_ride_booking_response_sweep() RETURNS void AS $$
DECLARE v_minutes int; r record;
BEGIN
  SELECT COALESCE(value::int, 20) INTO v_minutes FROM site_settings WHERE key = 'ride_booking_response_minutes' LIMIT 1;

  FOR r IN SELECT id, portal_user_id, route_id FROM ride_bookings
    WHERE status = 'announced' AND seat_accepted_at IS NULL AND NOT is_mid_route_catch
      AND created_at < now() - (v_minutes || ' minutes')::interval
  LOOP
    UPDATE ride_bookings SET status = 'cancelled', rejected_reason = 'Expired — the driver did not respond in time.' WHERE id = r.id;
    DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = r.id;
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (r.portal_user_id, 'ride_booking_expired', 'No response — booking cancelled',
      'The driver didn''t confirm your seat within ' || v_minutes || ' minutes, so it was automatically cancelled. You weren''t charged through the app — search again to find another ride.',
      CASE WHEN r.route_id IS NOT NULL THEN '/portal/marketplace/travel' ELSE '/portal/marketplace' END);
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION run_ride_booking_response_sweep() FROM PUBLIC, anon;

SELECT cron.schedule('ride-booking-fast-response-sweep', '*/5 * * * *', $$SELECT run_ride_booking_response_sweep()$$);
