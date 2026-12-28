-- Retest fix order, item 2.8: "admin attention list shows phone
-- number as name."
--
-- H9 (migration 1313, earlier this engagement) already fixed the
-- general case -- admin_routes_not_started_today now prefers the
-- fleet's name, then the assigned driver's name, before ever falling
-- back to vehicles.owner_name, and only shows a bare phone number as
-- a true last resort when nothing else exists at all. Confirmed live
-- that fallback is still reachable: vehicle TEST-002
-- (36d09b57-7365-4ad0-b174-40150b7442e0, owner_name = '03001234567',
-- no fleet_id, no portal_user_id) has an active, every-day route
-- (Dhab Pari -> Rawalpindi, departs 07:00) that still has nothing
-- better to name it by -- but this vehicle is also is_active = false
-- (blocked). A blocked vehicle can't actually run today regardless of
-- the time, so it has no business being on a "needs attention, hasn't
-- started yet" list in the first place -- the function's WHERE clause
-- filtered on the ROUTE's is_active, never the VEHICLE's, so a stale
-- route left active under an old, blocked test vehicle kept surfacing
-- here every single day with nothing but a phone number to show.
CREATE OR REPLACE FUNCTION public.admin_routes_not_started_today()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date; v_now time := (now() AT TIME ZONE 'Asia/Karachi')::time; v_todow int := extract(dow FROM (now() AT TIME ZONE 'Asia/Karachi'))::int;
BEGIN
  IF NOT COALESCE(current_admin_permission('manage_parties'), false) THEN RETURN '[]'::jsonb; END IF;
  RETURN (
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'route_id', r.id, 'vehicle_id', r.vehicle_id, 'origin', r.origin, 'destination', r.destination, 'departure_time', r.departure_time, 'date', v_today,
      'is_monthly_fixed', r.is_monthly_fixed,
      'owner_name', COALESCE(
        NULLIF(trim(f.name), ''),
        (SELECT pu.full_name FROM portal_users pu WHERE pu.id = v.portal_user_id),
        CASE WHEN v.owner_name !~ '^\+?[0-9][0-9\s\-]{6,}$' THEN NULLIF(trim(v.owner_name), '') ELSE NULL END,
        v.owner_name
      ),
      'delay_minutes', delay.delay_minutes, 'not_run', COALESCE(delay.not_run, false), 'not_run_reason', delay.not_run_reason,
      'rider_count', (
        (SELECT count(*) FROM ride_bookings rb WHERE rb.route_id = r.id AND rb.travel_date = v_today AND rb.status IN ('announced', 'confirmed'))
        + (SELECT count(*) FROM route_subscriptions rs WHERE rs.route_id = r.id AND rs.status IN ('active', 'pending_cancellation'))
      )
    ) ORDER BY r.departure_time), '[]'::jsonb)
    FROM vehicle_routes r JOIN vehicles v ON v.id = r.vehicle_id
    LEFT JOIN fleets f ON f.id = v.fleet_id
    LEFT JOIN route_day_delays delay ON delay.route_id = r.id AND delay.travel_date = v_today AND delay.direction = 'outbound'
    WHERE r.tenant_id = my_tenant_id() AND r.is_active AND v.is_active AND v_todow = ANY(r.days_of_week)
      AND r.departure_time IS NOT NULL AND r.departure_time < v_now
      AND NOT EXISTS (SELECT 1 FROM route_runs run WHERE run.route_id = r.id AND run.started_at::date = v_today)
  );
END;
$function$;

-- Read-only check after applying: should return one fewer row than
-- before (TEST-002's stale route no longer listed), with no other
-- change to the remaining rows' shape.
-- SELECT * FROM admin_routes_not_started_today();
