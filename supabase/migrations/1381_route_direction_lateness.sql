-- Round 6 live check, item 3: "Return trip (واپسی) shows outbound
-- late time" -- confirmed live (QA-COA-03, Tuesday: outbound runs
-- today, return is Mon/Wed/Fri only, so there's no real return leg
-- today at all, yet the return tab showed the SAME "7 گھنٹے 45 منٹ کی
-- تاخیر" as the outbound tab and blocked starting it).
--
-- Root cause: drive/page.tsx's own routeLateness state comes from
-- fleet_vehicle_schedule (true-latest 1318), which is fundamentally
-- ONE ROW PER VEHICLE, not per leg -- its 'state'/'delay_minutes' are
-- computed from whichever direction's route_runs/route_day_delays row
-- is found (defaulting to 'outbound' until a 'return' run has already
-- started today), with no way to ask "how late is the OTHER leg."
-- fleet_vehicle_schedule backs several other screens (fleet overview,
-- departures, dispatch) that are not part of this fix and that this
-- migration intentionally leaves untouched to avoid widening the
-- blast radius of a Round 6 batch already touching a lot of surface.
--
-- This adds a narrow, inherently direction-scoped function for the
-- one screen that actually needs "is THIS leg late/not-run/not-
-- scheduled today" -- the driver's own start-trip gating -- covering
-- exactly the 4 fields drive/page.tsx's routeLateness state reads
-- (state, delay_minutes, not_run_reason, not_run_reason_ur), reusing
-- the same is_route_operator gate route_departure_chalan itself uses.
create or replace function route_direction_lateness(p_route_id uuid, p_direction varchar, p_date date default null)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
DECLARE
  v_date date := COALESCE(p_date, (now() AT TIME ZONE 'Asia/Karachi')::date);
  v_dow int := extract(dow FROM v_date)::int;
  v_route vehicle_routes%ROWTYPE;
  v_scheduled_today boolean;
  v_last_run_id uuid;
  v_delay route_day_delays%ROWTYPE;
  v_result jsonb;
BEGIN
  IF p_direction NOT IN ('outbound', 'return') THEN RAISE EXCEPTION 'Invalid direction.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT is_route_operator(p_route_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;

  v_scheduled_today := CASE
    WHEN p_direction = 'outbound' THEN v_dow = ANY(v_route.days_of_week)
    ELSE v_route.is_two_way AND v_dow = ANY(COALESCE(v_route.return_days_of_week, v_route.days_of_week))
  END;

  SELECT id INTO v_last_run_id FROM route_runs WHERE route_id = p_route_id AND direction = p_direction AND started_at::date = v_date ORDER BY started_at DESC LIMIT 1;
  SELECT * INTO v_delay FROM route_day_delays WHERE route_id = p_route_id AND travel_date = v_date AND direction = p_direction;

  SELECT jsonb_build_object(
    'state', CASE
      WHEN NOT v_route.is_active THEN 'closed'
      WHEN NOT v_scheduled_today THEN 'not_scheduled_today'
      WHEN COALESCE(v_delay.not_run, false) THEN 'not_run'
      WHEN v_last_run_id IS NULL AND COALESCE(v_delay.pre_departure, false) THEN 'ghost_delayed'
      ELSE 'ok'
    END,
    'delay_minutes', v_delay.delay_minutes, 'delay_note', v_delay.note,
    'not_run_reason', v_delay.not_run_reason, 'not_run_reason_ur', v_delay.not_run_reason_ur
  ) INTO v_result;
  RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.route_direction_lateness(uuid, varchar, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.route_direction_lateness(uuid, varchar, date) TO authenticated;
