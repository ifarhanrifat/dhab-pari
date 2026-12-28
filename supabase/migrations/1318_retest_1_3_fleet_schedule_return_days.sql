-- Retest fix order, item 1.3 continued: fleet_vehicle_schedule has the
-- exact same single-direction day bug start_route_run had (1317) --
-- 'not_scheduled_today' only ever checked vr.days_of_week (outbound),
-- never return_days_of_week, so a two-way route on a return-only day
-- (QA-COA-03 today, Monday -- days_of_week [0,2,4,6], return_days_of_week
-- [1,3,5]) was never flagged as "not today" for its outbound leg, and
-- the driver home screen (drive/page.tsx) has no idea which direction
-- is actually scheduled today -- it only ever defaults its direction
-- state to 'outbound' on load, so the card shows today's 2 PM
-- (unscheduled) departure instead of the 3 PM return that's the one
-- real trip running today, with a confirmed live booking on it ("B2
-- Test"). fleet_vehicle_schedule backs /portal/fleet, departures and
-- dispatch too (routeRunState.ts) so this is the one place to fix it
-- for all of them, same as start_route_run was the one place for
-- starting a run.
--
-- Adds scheduled_direction_today: null when both directions run today
-- (or neither does -- 'not_scheduled_today' already covers that), else
-- the one direction that does, so the driver home screen can default
-- to the right leg instead of always 'outbound'.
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
        'runs_today', v_dow = ANY(vr.days_of_week) OR (vr.is_two_way AND v_dow = ANY(COALESCE(vr.return_days_of_week, vr.days_of_week))),
        'scheduled_direction_today', CASE
          WHEN (v_dow = ANY(vr.days_of_week)) AND (vr.is_two_way AND v_dow = ANY(COALESCE(vr.return_days_of_week, vr.days_of_week))) THEN NULL
          WHEN v_dow = ANY(vr.days_of_week) THEN 'outbound'
          WHEN vr.is_two_way AND v_dow = ANY(COALESCE(vr.return_days_of_week, vr.days_of_week)) THEN 'return'
          ELSE NULL
        END,
        'state', CASE
          WHEN NOT vr.is_active THEN 'closed'
          WHEN NOT (v_dow = ANY(vr.days_of_week) OR (vr.is_two_way AND v_dow = ANY(COALESCE(vr.return_days_of_week, vr.days_of_week)))) THEN 'not_scheduled_today'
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
