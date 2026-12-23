-- Fix-list item 7.3 (second half): a trip that's still running 6 hours
-- past its own scheduled arrival closes on its own and the owner gets
-- a notice. The existing overrun WARNING (drive/page.tsx, client-side,
-- run_started_at + route_duration_min*1.5) is untouched — this is a
-- separate, bigger-threshold hard close for a trip nobody ever ended.
-- Applied live and verified 2026-12-23.

ALTER TABLE route_runs ADD COLUMN IF NOT EXISTS auto_closed_at timestamptz;

CREATE OR REPLACE FUNCTION public.run_stale_trip_auto_close_sweep()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  v_overrun_min numeric; v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  r record; v_dropped_off_riders uuid[]; v_owner_portal_user_id uuid; v_hours_over int;
BEGIN
  SELECT COALESCE(value::numeric, 360) INTO v_overrun_min FROM site_settings WHERE key = 'trip_auto_close_overrun_minutes' LIMIT 1;
  FOR r IN
    SELECT run.id AS run_id, run.route_id, run.direction, run.started_at,
           vr.origin, vr.destination, vr.vehicle_id, vr.tenant_id, vr.route_duration_min
    FROM route_runs run JOIN vehicle_routes vr ON vr.id = run.route_id
    WHERE run.ended_at IS NULL AND run.started_at IS NOT NULL AND vr.route_duration_min IS NOT NULL
      AND now() > run.started_at + (vr.route_duration_min || ' minutes')::interval + (v_overrun_min || ' minutes')::interval
  LOOP
    v_hours_over := round(extract(epoch FROM (now() - (r.started_at + (r.route_duration_min || ' minutes')::interval))) / 3600)::int;
    UPDATE route_runs SET ended_at = now(), auto_closed_at = now() WHERE id = r.run_id;
    UPDATE route_run_driver_shifts SET ended_at = now() WHERE route_run_id = r.run_id AND ended_at IS NULL;
    WITH dropped AS (
      UPDATE ride_bookings SET dropped_off_at = now()
      WHERE route_id = r.route_id AND travel_date = v_today AND boarded_at IS NOT NULL AND dropped_off_at IS NULL
      RETURNING portal_user_id
    ) SELECT array_agg(portal_user_id) INTO v_dropped_off_riders FROM dropped;
    IF v_dropped_off_riders IS NOT NULL THEN
      UPDATE route_participants SET is_active = false, sharing_location = false
      WHERE route_id = r.route_id AND portal_user_id = ANY(v_dropped_off_riders);
    END IF;
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
    SELECT rp.portal_user_id, 'route_run_ended',
      CASE WHEN r.direction = 'return' THEN 'Back at ' || r.origin ELSE 'Trip finished' END,
      CASE WHEN r.direction = 'return' THEN 'The return trip from ' || r.destination || ' has finished.'
        ELSE r.origin || ' → ' || r.destination || ' has finished for today.' END,
      '/portal/marketplace/route/' || r.route_id, r.tenant_id
    FROM route_participants rp WHERE rp.route_id = r.route_id AND rp.is_active = true;
    SELECT v.portal_user_id INTO v_owner_portal_user_id FROM vehicles v WHERE v.id = r.vehicle_id;
    IF v_owner_portal_user_id IS NOT NULL THEN
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
      VALUES (v_owner_portal_user_id, 'route_run_auto_closed', 'Trip closed automatically', 'سفر خودکار طور پر بند کر دیا گیا',
        r.origin || ' → ' || r.destination || ' was still running ' || v_hours_over || ' hour(s) past its scheduled arrival, so it was closed automatically.',
        r.origin || ' سے ' || r.destination || ' کا سفر مقررہ وقت سے ' || v_hours_over || ' گھنٹے زیادہ چل رہا تھا، اس لیے اسے خودکار طور پر بند کر دیا گیا۔',
        '/portal/fleet/dispatch', r.tenant_id);
    END IF;
  END LOOP;
END;
$function$;
REVOKE ALL ON FUNCTION public.run_stale_trip_auto_close_sweep() FROM PUBLIC, anon, authenticated;
SELECT cron.schedule('trip-auto-close-sweep', '*/15 * * * *', $$SELECT run_stale_trip_auto_close_sweep()$$);
