-- H9, overnight order Dec 28: admin_routes_not_started_today showed
-- vehicles.owner_name verbatim -- confirmed live, one real vehicle
-- has owner_name = '03001234567' (a phone number literally stored as
-- the name, no fleet_id/portal_user_id either), so this admin alert
-- read "Peshawar → Karachi (03001234567) hasn't started yet" instead
-- of a real name. Prefer the fleet's own name, then the vehicle's
-- currently assigned driver's name, before falling back to owner_name
-- itself (only when it doesn't look like a bare phone number) -- the
-- phone number is still shown as the very last resort when nothing
-- else exists, same as this specific vehicle, which has no fleet and
-- no linked driver account to name it by.
-- Also adding 'date' (always today, same v_today this function
-- already scopes everything to) so the alert text can say which day
-- it's for rather than just a bare time, in case this list is ever
-- viewed later in the day or cached.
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
    WHERE r.tenant_id = my_tenant_id() AND r.is_active AND v_todow = ANY(r.days_of_week)
      AND r.departure_time IS NOT NULL AND r.departure_time < v_now
      AND NOT EXISTS (SELECT 1 FROM route_runs run WHERE run.route_id = r.id AND run.started_at::date = v_today)
  );
END;
$function$;
