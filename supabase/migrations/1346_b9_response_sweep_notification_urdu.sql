-- B9, Dec 29 fix order: "English items left ('The driver didn't
-- confirm your seat within 10 minutes...')" -- confirmed via a
-- read-only query against qatestrider's own notifications:
-- ride_booking_expired rows from this exact sweep have title_ur/
-- body_ur both NULL, while every sibling booking-lifecycle
-- notification (ride_booking_held_unpaid etc.) and even the sibling
-- stale-booking sweep (run_stale_booking_sweep, fixed for Urdu at
-- 1248, "D4") already carry both. This is the one sweep 1248's own
-- header comment missed -- a different function
-- (run_ride_booking_response_sweep, the 20-minute "driver never
-- responded" cancel, not the "travel date passed" one 1248 already
-- covers at its own ride_bookings loop).
create or replace function public.run_ride_booking_response_sweep()
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_minutes int; r record;
BEGIN
  SELECT COALESCE(value::int, 20) INTO v_minutes FROM site_settings WHERE key = 'ride_booking_response_minutes' LIMIT 1;

  FOR r IN SELECT id, portal_user_id, route_id FROM ride_bookings
    WHERE status = 'announced' AND seat_accepted_at IS NULL AND NOT is_mid_route_catch
      AND announced_proof_url IS NULL AND payment_hold_expires_at IS NULL
      AND created_at < now() - (v_minutes || ' minutes')::interval
  LOOP
    UPDATE ride_bookings SET status = 'cancelled', rejected_reason = 'Expired — the driver did not respond in time.' WHERE id = r.id;
    DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = r.id;
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (r.portal_user_id, 'ride_booking_expired', 'No response — booking cancelled', 'کوئی جواب نہیں — بکنگ منسوخ',
      'The driver didn''t confirm your seat within ' || v_minutes || ' minutes, so it was automatically cancelled. You weren''t charged through the app — search again to find another ride.',
      'ڈرائیور نے ' || v_minutes || ' منٹ کے اندر آپ کی نشست کنفرم نہیں کی، اس لیے یہ خودکار طور پر منسوخ کر دی گئی۔ ایپ کے ذریعے آپ سے کوئی چارج نہیں لیا گیا — دوسری سواری تلاش کریں۔',
      CASE WHEN r.route_id IS NOT NULL THEN '/portal/marketplace/travel' ELSE '/portal/marketplace' END);
  END LOOP;
END;
$function$;

-- Read-only check: run after applying.
-- select title, title_ur, body, body_ur from portal_notifications
--   where event_type = 'ride_booking_expired' order by created_at desc limit 1;
-- (won't show the new row until the sweep fires again naturally, but
-- confirms the function body is live via \df+ or pg_get_functiondef)
