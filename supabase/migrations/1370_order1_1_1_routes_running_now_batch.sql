-- Order 1 item 1.1: restoring "catch a running bus from a stop ahead"
-- (850/851/935/955) needs a live/seats-left signal per route on the
-- results list -- one call for the whole list, not route_today_run_
-- status called once per card. Same has_active_run/minutes_since_
-- departure/seats_available fields that function already returns for
-- a single route, batched over an array -- GPS-dependent fields
-- (already_passed) stay single-route, resolved once a rider actually
-- opens a specific trip in RouteDetailPanel.
CREATE OR REPLACE FUNCTION public.routes_running_now(p_route_ids uuid[])
RETURNS TABLE(route_id uuid, has_active_run boolean, minutes_since_departure numeric, seats_available integer)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT t.route_id,
    run.id IS NOT NULL,
    CASE WHEN run.id IS NOT NULL THEN round(extract(epoch FROM (now() - run.started_at)) / 60) ELSE NULL END,
    route_seats_available(t.route_id, (now() AT TIME ZONE 'Asia/Karachi')::date)
  FROM unnest(p_route_ids) AS t(route_id)
  LEFT JOIN LATERAL (
    SELECT rr.id, rr.started_at FROM route_runs rr
    WHERE rr.route_id = t.route_id AND rr.ended_at IS NULL
      AND (rr.started_at AT TIME ZONE 'Asia/Karachi')::date = (now() AT TIME ZONE 'Asia/Karachi')::date
    ORDER BY rr.started_at DESC LIMIT 1
  ) run ON true;
$$;
GRANT EXECUTE ON FUNCTION public.routes_running_now(uuid[]) TO anon, authenticated;

-- Read-only check, once applied: run with a few real active route ids
-- (e.g. QA-BUS-01/02/03) and confirm has_active_run matches whichever
-- ones currently have an open route_runs row.
-- select * from routes_running_now((select array_agg(id) from (select id from vehicle_routes where is_active limit 5) s));
