-- Dec 29 live finding: the floating booking/driving button shows
-- route labels ("Peshawar → Karachi") in English even in Urdu mode.
-- FloatingBookingsHub.tsx's own nm(en, ur) helper already picks the Ur
-- variant when given one, but both call sites for this RPC's rows
-- (route_ongoing/route_action/route_idle) hardcode `nm(item.origin,
-- null)` -- there was never an origin_ur/destination_ur field on
-- these rows to pass. vehicle_routes.origin_ur/destination_ur already
-- exist and are populated (confirmed live, 1311). Same signature, no
-- grant regression risk.

CREATE OR REPLACE FUNCTION my_driven_routes_live_status() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date; v_todow int := extract(dow FROM (now() AT TIME ZONE 'Asia/Karachi'))::int; v_uid uuid := current_portal_user_id();
BEGIN
  IF v_uid IS NULL THEN RETURN '[]'::jsonb; END IF;
  RETURN (
    SELECT COALESCE(jsonb_agg(merged.row), '[]'::jsonb) FROM (
      SELECT jsonb_build_object(
        'kind', CASE WHEN run.id IS NOT NULL THEN 'route_ongoing' WHEN pending.cnt > 0 THEN 'route_action' ELSE 'route_idle' END,
        'route_id', r.id, 'origin', r.origin, 'destination', r.destination,
        'origin_ur', r.origin_ur, 'destination_ur', r.destination_ur,
        'started_at', run.started_at, 'pending_count', coalesce(pending.cnt, 0),
        'departure_at_today', CASE WHEN r.departure_time IS NOT NULL THEN (v_today + r.departure_time) AT TIME ZONE 'Asia/Karachi' ELSE NULL END,
        'today_run_finished', EXISTS (
          SELECT 1 FROM route_runs rr WHERE rr.route_id = r.id AND rr.ended_at IS NOT NULL
            AND (rr.started_at AT TIME ZONE 'Asia/Karachi')::date = v_today
        )
      ) AS row
      FROM vehicle_routes r
      LEFT JOIN LATERAL (SELECT id, started_at FROM route_runs WHERE route_id = r.id AND ended_at IS NULL ORDER BY started_at DESC LIMIT 1) run ON true
      LEFT JOIN LATERAL (SELECT
        (SELECT count(*) FROM ride_bookings rb WHERE rb.route_id = r.id AND rb.travel_date = v_today AND rb.status IN ('announced', 'confirmed') AND rb.boarded_at IS NULL)
        + (SELECT count(*) FROM route_subscriptions rs WHERE rs.route_id = r.id AND rs.status IN ('active', 'pending_cancellation')) AS cnt
      ) pending ON true
      WHERE r.is_active
        AND NOT EXISTS (SELECT 1 FROM vehicles ov WHERE ov.id = r.vehicle_id AND ov.portal_user_id = v_uid)
        AND (
          r.co_driver_portal_user_id = v_uid
          OR (run.id IS NOT NULL AND EXISTS (SELECT 1 FROM route_run_driver_shifts sh WHERE sh.route_run_id = run.id AND sh.ended_at IS NULL AND sh.driver_portal_user_id = v_uid))
        )
        AND (v_todow = ANY(r.days_of_week) OR run.id IS NOT NULL)
    ) merged
  );
END;
$$;
GRANT EXECUTE ON FUNCTION my_driven_routes_live_status() TO authenticated;

-- Same gap, same fix, vehicle_route_adda_live_status (final body: 954)
-- -- this is the one that actually feeds the OWN-vehicle route_ongoing/
-- route_action/route_idle rows driverRouteAddaLive.data renders
-- (FloatingBookingsHub.tsx ~line 440); my_driven_routes_live_status
-- above only covers the co-driver/active-shift branch (~line 507).
CREATE OR REPLACE FUNCTION vehicle_route_adda_live_status(p_vehicle_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date; v_todow int := extract(dow FROM (now() AT TIME ZONE 'Asia/Karachi'))::int;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM vehicles WHERE id = p_vehicle_id AND portal_user_id = current_portal_user_id()) THEN
    RETURN '[]'::jsonb;
  END IF;

  RETURN (
    SELECT COALESCE(jsonb_agg(merged.row), '[]'::jsonb) FROM (
      SELECT jsonb_build_object(
        'kind', CASE WHEN run.id IS NOT NULL THEN 'route_ongoing' WHEN pending.cnt > 0 THEN 'route_action' ELSE 'route_idle' END,
        'route_id', r.id, 'origin', r.origin, 'destination', r.destination,
        'origin_ur', r.origin_ur, 'destination_ur', r.destination_ur,
        'started_at', run.started_at, 'pending_count', coalesce(pending.cnt, 0),
        'departure_at_today', CASE WHEN r.departure_time IS NOT NULL THEN (v_today + r.departure_time) AT TIME ZONE 'Asia/Karachi' ELSE NULL END,
        'today_run_finished', EXISTS (
          SELECT 1 FROM route_runs rr WHERE rr.route_id = r.id AND rr.ended_at IS NOT NULL
            AND (rr.started_at AT TIME ZONE 'Asia/Karachi')::date = v_today
        )
      ) AS row
      FROM vehicle_routes r
      LEFT JOIN LATERAL (SELECT id, started_at FROM route_runs WHERE route_id = r.id AND ended_at IS NULL ORDER BY started_at DESC LIMIT 1) run ON true
      LEFT JOIN LATERAL (SELECT
        (SELECT count(*) FROM ride_bookings rb WHERE rb.route_id = r.id AND rb.travel_date = v_today AND rb.status IN ('announced', 'confirmed') AND rb.boarded_at IS NULL)
        + (SELECT count(*) FROM route_subscriptions rs WHERE rs.route_id = r.id AND rs.status IN ('active', 'pending_cancellation')) AS cnt
      ) pending ON true
      WHERE r.is_active
        AND (r.vehicle_id = p_vehicle_id OR EXISTS (SELECT 1 FROM route_run_substitutions s WHERE s.route_id = r.id AND s.substitute_vehicle_id = p_vehicle_id AND s.run_date = v_today AND s.status = 'active'))
        AND (v_todow = ANY(r.days_of_week) OR run.id IS NOT NULL)

      UNION ALL

      SELECT jsonb_build_object('kind', 'adda_ongoing', 'entry_id', e.id, 'adda_name', a.name, 'adda_name_ur', a.name_ur) AS row
      FROM adda_queue_entries e JOIN addas a ON a.id = e.adda_id
      WHERE e.vehicle_id = p_vehicle_id AND e.queue_date = v_today AND e.status = 'departed'
        AND EXISTS (SELECT 1 FROM ride_bookings rb WHERE rb.adda_queue_entry_id = e.id AND rb.boarded_at IS NOT NULL AND rb.dropped_off_at IS NULL)

      UNION ALL

      SELECT jsonb_build_object('kind', 'adda_action', 'entry_id', e.id, 'adda_name', a.name, 'adda_name_ur', a.name_ur,
        'pending_count', (SELECT count(*) FROM ride_bookings rb WHERE rb.adda_queue_entry_id = e.id AND rb.status IN ('announced', 'confirmed') AND rb.boarded_at IS NULL)) AS row
      FROM adda_queue_entries e JOIN addas a ON a.id = e.adda_id
      WHERE e.vehicle_id = p_vehicle_id AND e.queue_date = v_today AND e.status IN ('waiting', 'current')
    ) merged
  );
END;
$$;
GRANT EXECUTE ON FUNCTION vehicle_route_adda_live_status(uuid) TO authenticated;
