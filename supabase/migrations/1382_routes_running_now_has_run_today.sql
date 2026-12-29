-- Round 6 live check, item 4 (Round 5 item B not fully fixed):
-- "Departed vs late still disagree" -- the departures board, owner
-- overview and driver page all correctly distinguish a real started
-- run from a scheduled time that simply passed with nothing started
-- (ghost_delayed/not_started, Round 5's own fix). The rider bus list
-- and counter booking desk never got the same distinction for their
-- own "روانہ ہو چکی" (departed) badge -- both derive it purely from
-- hasDepartedToday, a wall-clock "has the scheduled time passed"
-- check, with no awareness of whether a route_runs row actually
-- exists today. routes_running_now (true-latest 1370) only reports
-- has_active_run (an OPEN run today) -- a completed run and a never-
-- started one both read as has_active_run = false, so it can't tell
-- "really departed" from "just late" either.
--
-- Adds has_run_today: true if ANY route_runs row exists today for the
-- route (started or already ended), regardless of direction -- same
-- route-level granularity this function already has. True-latest
-- body reproduced verbatim with the one field added.
-- Adding a return column changes the function's row type, which
-- CREATE OR REPLACE can't do in place (42P13) -- DROP needed first.
DROP FUNCTION IF EXISTS public.routes_running_now(uuid[]);

CREATE OR REPLACE FUNCTION public.routes_running_now(p_route_ids uuid[])
RETURNS TABLE(route_id uuid, has_active_run boolean, minutes_since_departure numeric, seats_available integer, has_run_today boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT t.route_id,
    run.id IS NOT NULL,
    CASE WHEN run.id IS NOT NULL THEN round(extract(epoch FROM (now() - run.started_at)) / 60) ELSE NULL END,
    route_seats_available(t.route_id, (now() AT TIME ZONE 'Asia/Karachi')::date),
    EXISTS (
      SELECT 1 FROM route_runs rr2
      WHERE rr2.route_id = t.route_id AND (rr2.started_at AT TIME ZONE 'Asia/Karachi')::date = (now() AT TIME ZONE 'Asia/Karachi')::date
    )
  FROM unnest(p_route_ids) AS t(route_id)
  LEFT JOIN LATERAL (
    SELECT rr.id, rr.started_at FROM route_runs rr
    WHERE rr.route_id = t.route_id AND rr.ended_at IS NULL
      AND (rr.started_at AT TIME ZONE 'Asia/Karachi')::date = (now() AT TIME ZONE 'Asia/Karachi')::date
    ORDER BY rr.started_at DESC LIMIT 1
  ) run ON true;
$$;
GRANT EXECUTE ON FUNCTION public.routes_running_now(uuid[]) TO anon, authenticated;
