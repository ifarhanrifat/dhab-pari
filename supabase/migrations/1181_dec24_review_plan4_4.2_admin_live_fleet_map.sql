-- Dec 24 review, Plan 4, item 4.2: "A live map that always shows the
-- fleet." admin_fleet_locations()/admin_fleet_locations_guarded()
-- only ever returned a GPS ping from the last 5 minutes -- with no
-- bus moving, the map on /admin/fleet-map was simply empty (and on
-- marketplace-overview, rendered with zero pins, defaulting to an
-- unhelpful world view near Iran/India).
--
-- fleet_vehicle_schedule (929/941) already solves this exact problem
-- for a single fleet owner: it joins route_live_locations WITHOUT any
-- staleness filter (the latest row ever recorded, how ever old) and
-- already has a rich state machine (closed/not_run/ghost_delayed/
-- not_started/in_progress/waiting_at_destination/completed_today) plus
-- route_day_delays for "late". admin_fleet_live_map is the same join
-- pattern, admin-gated and tenant-wide instead of one fleet, collapsed
-- to the 4 states this map actually draws (moving/late/at_terminal/
-- offline). vehicle_routes.origin_lat/origin_lng (already there) is
-- the fallback position for a vehicle that has never once transmitted
-- GPS -- "at its last known position" degrades to "at its route's
-- origin" rather than showing nothing.

CREATE OR REPLACE FUNCTION public.admin_fleet_live_map()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_result jsonb;
BEGIN
  IF NOT COALESCE(current_admin_permission('manage_parties'), false) THEN RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001'; END IF;

  SELECT COALESCE(jsonb_agg(row ORDER BY row->>'owner_name'), '[]'::jsonb) INTO v_result FROM (
    SELECT jsonb_build_object(
      'vehicle_id', v.id, 'owner_name', v.owner_name, 'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type,
      'fleet_id', v.fleet_id, 'fleet_name', f.name,
      'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination,
      'lat', COALESCE(rll.lat, vr.origin_lat), 'lng', COALESCE(rll.lng, vr.origin_lng),
      'last_seen_at', rll.updated_at,
      'delay_minutes', delay.delay_minutes,
      'state', CASE
        WHEN NOT vr.is_active THEN 'closed'
        WHEN rll.updated_at > now() - interval '5 minutes' THEN 'moving'
        WHEN COALESCE(delay.not_run, false) OR delay.delay_minutes IS NOT NULL THEN 'late'
        WHEN last_run.id IS NULL THEN 'at_terminal'
        ELSE 'offline'
      END
    ) AS row
    FROM vehicles v
    JOIN fleets f ON f.id = v.fleet_id
    JOIN LATERAL (
      SELECT * FROM vehicle_routes vr2 WHERE vr2.vehicle_id = v.id ORDER BY vr2.is_active DESC, vr2.created_at DESC NULLS LAST LIMIT 1
    ) vr ON true
    LEFT JOIN LATERAL (
      SELECT id FROM route_runs WHERE route_id = vr.id AND started_at::date = v_today ORDER BY started_at DESC LIMIT 1
    ) last_run ON true
    LEFT JOIN route_day_delays delay ON delay.route_id = vr.id AND delay.travel_date = v_today AND delay.direction = 'outbound'
    LEFT JOIN LATERAL (
      SELECT lat, lng, updated_at FROM route_live_locations WHERE route_id = vr.id ORDER BY updated_at DESC LIMIT 1
    ) rll ON true
    WHERE v.is_active AND v.tenant_id = my_tenant_id()
  ) rows;
  RETURN v_result;
END;
$$;
