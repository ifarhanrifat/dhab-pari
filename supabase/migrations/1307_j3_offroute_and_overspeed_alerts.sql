-- Migration 1307, Part J item 3 (overnight order Dec 28, "New features"
-- list): "owner alerts for late start, off-route, overspeed, GPS offline".
--
-- Late start and GPS offline already existed (956's auto_check_route_
-- delay / run_ghost_departure_sweep, and 1171's run_route_proximity_
-- alerts respectively) — both confirmed live and unchanged. Off-route
-- and overspeed did not exist at all. ping_route_location (true-latest
-- body: 956) is the one place every driver GPS ping already lands,
-- with the vehicle/run context already resolved right there — adding
-- both checks here needed no new write path.
--
-- Off-route: no road-network/polyline data exists anywhere in this
-- schema, only each route's own stops (route_stops, lat/lng). A naive
-- "distance to the single nearest stop" reads as off-route for any
-- point roughly midway between two real stops on a sparse long-haul
-- route (e.g. a 2-stop fixed/flex route spanning a whole city pair) --
-- a real false-positive risk that would make this alert noise, not
-- signal. route_corridor_distance_km instead measures distance to the
-- nearest STOP-TO-STOP SEGMENT (a point-to-line-segment projection,
-- planar-approximated in local km — fine at route-corridor scale, this
-- is a deliberately coarse, alerting-only check, not a liability-grade
-- geofence), so a bus genuinely between two stops reads as on-route.
--
-- Overspeed: route_run_path_points (873) already records every GPS
-- ping for the active run with a timestamp — the previous point (read
-- before this ping's own insert) plus haversine distance and elapsed
-- time gives a plain average speed between two pings. A very short
-- elapsed time is skipped (GPS jitter at this granularity would
-- otherwise read as an impossible speed).
--
-- Both thresholds follow the exact "missing row defeats COALESCE" fix
-- already documented in 956/1171 — read via a scalar subquery, not the
-- `FROM site_settings WHERE key = ... LIMIT 1` shape, since neither key
-- has ever been seeded.
--
-- Dedup follows route_gps_offline's own pattern (1171): one unread
-- alert per run per kind, re-armed only once the existing one is read.

CREATE OR REPLACE FUNCTION route_corridor_distance_km(p_route_id uuid, p_lat numeric, p_lng numeric) RETURNS numeric
LANGUAGE plpgsql STABLE SET search_path = public AS $$
DECLARE
  stop_rec record;
  v_prev_lat double precision; v_prev_lng double precision; v_has_prev boolean := false;
  v_min_km numeric;
  v_bx numeric; v_by numeric; v_px numeric; v_py numeric;
  v_t numeric; v_cx numeric; v_cy numeric; v_seg_km numeric;
  v_km_per_deg_lat CONSTANT numeric := 110.574;
  v_km_per_deg_lng numeric := 111.320 * cos(radians(p_lat::double precision));
BEGIN
  FOR stop_rec IN SELECT lat, lng FROM route_stops WHERE route_id = p_route_id ORDER BY stop_order ASC LOOP
    IF v_has_prev THEN
      v_bx := (stop_rec.lng - v_prev_lng) * v_km_per_deg_lng;
      v_by := (stop_rec.lat - v_prev_lat) * v_km_per_deg_lat;
      v_px := (p_lng::double precision - v_prev_lng) * v_km_per_deg_lng;
      v_py := (p_lat::double precision - v_prev_lat) * v_km_per_deg_lat;
      IF v_bx = 0 AND v_by = 0 THEN
        v_t := 0;
      ELSE
        v_t := GREATEST(0, LEAST(1, (v_px * v_bx + v_py * v_by) / (v_bx * v_bx + v_by * v_by)));
      END IF;
      v_cx := v_t * v_bx; v_cy := v_t * v_by;
      v_seg_km := sqrt((v_px - v_cx) ^ 2 + (v_py - v_cy) ^ 2);
      v_min_km := LEAST(COALESCE(v_min_km, v_seg_km), v_seg_km);
    END IF;
    v_prev_lat := stop_rec.lat; v_prev_lng := stop_rec.lng; v_has_prev := true;
  END LOOP;
  RETURN v_min_km;
END;
$$;
REVOKE ALL ON FUNCTION route_corridor_distance_km(uuid, numeric, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION route_corridor_distance_km(uuid, numeric, numeric) TO authenticated;

CREATE OR REPLACE FUNCTION ping_route_location(p_route_id uuid, p_lat numeric, p_lng numeric) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_portal_user_id uuid := current_portal_user_id(); v_sharing boolean; v_vehicle_id uuid; v_is_driver boolean; v_run_id uuid;
  v_route vehicle_routes%ROWTYPE;
  v_prev_lat double precision; v_prev_lng double precision; v_prev_at timestamptz;
  v_elapsed_sec numeric; v_dist_km numeric; v_speed_kmh numeric; v_overspeed_kmh numeric;
  v_corridor_dist_km numeric; v_offroute_km numeric;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  SELECT sharing_location INTO v_sharing FROM route_participants WHERE route_id = p_route_id AND portal_user_id = v_portal_user_id;
  IF v_sharing IS NOT TRUE THEN RETURN; END IF;

  INSERT INTO route_live_locations (route_id, portal_user_id, lat, lng, updated_at)
  VALUES (p_route_id, v_portal_user_id, p_lat, p_lng, now())
  ON CONFLICT (route_id, portal_user_id) DO UPDATE SET lat = p_lat, lng = p_lng, updated_at = now();

  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  v_vehicle_id := v_route.vehicle_id;
  SELECT id INTO v_run_id FROM route_runs WHERE route_id = p_route_id AND ended_at IS NULL ORDER BY started_at DESC LIMIT 1;

  IF v_run_id IS NOT NULL THEN
    SELECT EXISTS (
      SELECT 1 FROM vehicles v WHERE v.id = v_vehicle_id AND v.portal_user_id = v_portal_user_id
    ) OR EXISTS (
      SELECT 1 FROM route_run_driver_shifts sh WHERE sh.route_run_id = v_run_id AND sh.ended_at IS NULL AND sh.driver_portal_user_id = v_portal_user_id
    ) INTO v_is_driver;

    IF v_is_driver THEN
      SELECT lat, lng, recorded_at INTO v_prev_lat, v_prev_lng, v_prev_at
        FROM route_run_path_points WHERE route_run_id = v_run_id ORDER BY recorded_at DESC LIMIT 1;

      INSERT INTO route_run_path_points (route_run_id, lat, lng) VALUES (v_run_id, p_lat, p_lng);
      PERFORM auto_check_route_delay(p_route_id);

      -- Overspeed: needs a real prior point with enough elapsed time
      -- between pings to be a meaningful average (under ~5s, ordinary
      -- GPS jitter can read as an impossible speed).
      IF v_prev_lat IS NOT NULL THEN
        v_elapsed_sec := extract(epoch FROM (now() - v_prev_at));
        IF v_elapsed_sec >= 5 THEN
          v_dist_km := haversine_km(p_lat, p_lng, v_prev_lat, v_prev_lng);
          v_speed_kmh := v_dist_km / (v_elapsed_sec / 3600.0);
          SELECT COALESCE((SELECT value::numeric FROM site_settings WHERE key = 'route_overspeed_kmh' LIMIT 1), 100) INTO v_overspeed_kmh;
          IF v_speed_kmh > v_overspeed_kmh THEN
            IF NOT EXISTS (
              SELECT 1 FROM portal_notifications pn
              JOIN fleet_ops_recipients(p_route_id) rec ON rec.portal_user_id = pn.portal_user_id
              WHERE pn.event_type = 'route_overspeed' AND pn.link = '/portal/fleet/dispatch?route=' || p_route_id AND pn.is_read = false
            ) THEN
              INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
              SELECT rec.portal_user_id, 'route_overspeed', 'Bus is over the speed alert threshold', 'بس رفتار کی حد سے تجاوز کر رہی ہے',
                v_route.origin || ' → ' || v_route.destination || ' was just moving at about ' || round(v_speed_kmh) || ' km/h, above the ' || round(v_overspeed_kmh) || ' km/h alert threshold.',
                COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' ابھی تقریباً '
                  || round(v_speed_kmh) || ' کلومیٹر فی گھنٹہ کی رفتار سے چل رہی تھی، جو کہ ' || round(v_overspeed_kmh) || ' کلومیٹر فی گھنٹہ کی حد سے زیادہ ہے۔',
                '/portal/fleet/dispatch?route=' || p_route_id, v_route.tenant_id
              FROM fleet_ops_recipients(p_route_id) rec;
            END IF;
          END IF;
        END IF;
      END IF;

      v_corridor_dist_km := route_corridor_distance_km(p_route_id, p_lat, p_lng);
      IF v_corridor_dist_km IS NOT NULL THEN
        SELECT COALESCE((SELECT value::numeric FROM site_settings WHERE key = 'route_off_route_km' LIMIT 1), 5) INTO v_offroute_km;
        IF v_corridor_dist_km > v_offroute_km THEN
          IF NOT EXISTS (
            SELECT 1 FROM portal_notifications pn
            JOIN fleet_ops_recipients(p_route_id) rec ON rec.portal_user_id = pn.portal_user_id
            WHERE pn.event_type = 'route_off_route' AND pn.link = '/portal/fleet/dispatch?route=' || p_route_id AND pn.is_read = false
          ) THEN
            INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
            SELECT rec.portal_user_id, 'route_off_route', 'Bus appears off-route', 'بس روٹ سے ہٹتی نظر آ رہی ہے',
              v_route.origin || ' → ' || v_route.destination || ' is about ' || round(v_corridor_dist_km, 1) || ' km from its own stop-to-stop path — check the live map.',
              COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' اپنے روٹ کے راستے سے تقریباً '
                || round(v_corridor_dist_km, 1) || ' کلومیٹر دور ہے — براہ راست نقشہ دیکھیں۔',
              '/portal/fleet/dispatch?route=' || p_route_id, v_route.tenant_id
            FROM fleet_ops_recipients(p_route_id) rec;
          END IF;
        END IF;
      END IF;
    END IF;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION ping_route_location(uuid, numeric, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION ping_route_location(uuid, numeric, numeric) TO authenticated;

-- "ETA at the rider's stop" — run_route_proximity_alerts (true-latest
-- body: 1171) already pushes a one-time "your bus is approaching"
-- notification once the live GPS comes within route_proximity_alert_km
-- of a rider's own board/alight stop, with just the distance in km. No
-- live map exists anywhere on the rider side to show a running ETA
-- countdown against (checked RideTicketSheet and the public tracking
-- page — neither renders a map or live position at all; building one
-- from scratch is a much bigger, separate UI feature than this list
-- item asks for tonight). Adding a plain-language minutes estimate to
-- this EXISTING alert, derived from the route's own scheduled pace
-- (distance_km / route_duration_min — adapts per route instead of
-- assuming one constant speed for a highway route and a city one
-- alike), is the safer, already-shipped-mechanism way to cover this
-- ask without inventing new client-side map plumbing overnight. Falls
-- back to the plain distance-only wording (unchanged) when a route has
-- no distance_km/route_duration_min on file.
CREATE OR REPLACE FUNCTION public.run_route_proximity_alerts()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_threshold_km numeric; v_alight_threshold_km numeric; v_gps_offline_min numeric;
  r record; stop record;
  v_owner_portal_user_id uuid;
  v_driver_lat numeric; v_driver_lng numeric; v_driver_age_minutes numeric;
  v_dist numeric;
  v_pace_min_per_km numeric; v_eta_min int; v_eta_suffix text;
BEGIN
  SELECT COALESCE(value::numeric, 2) INTO v_threshold_km FROM site_settings WHERE key = 'route_proximity_alert_km' LIMIT 1;
  SELECT COALESCE(value::numeric, 2) INTO v_alight_threshold_km FROM site_settings WHERE key = 'route_alight_alert_km' LIMIT 1;
  SELECT COALESCE((SELECT value::numeric FROM site_settings WHERE key = 'gps_offline_alert_minutes' LIMIT 1), 15) INTO v_gps_offline_min;

  FOR r IN
    SELECT run.id AS run_id, vr.id AS route_id, vr.vehicle_id, vr.origin, vr.destination, vr.origin_ur, vr.destination_ur, vr.tenant_id,
      vr.distance_km, vr.route_duration_min
    FROM route_runs run JOIN vehicle_routes vr ON vr.id = run.route_id
    WHERE run.ended_at IS NULL
  LOOP
    SELECT v.portal_user_id INTO v_owner_portal_user_id FROM vehicles v WHERE v.id = r.vehicle_id;
    IF v_owner_portal_user_id IS NULL THEN CONTINUE; END IF;

    SELECT rl.lat, rl.lng, round(extract(epoch FROM (now() - rl.updated_at)) / 60, 1)
      INTO v_driver_lat, v_driver_lng, v_driver_age_minutes
      FROM route_live_locations rl WHERE rl.route_id = r.route_id AND rl.portal_user_id = v_owner_portal_user_id;

    IF v_driver_lat IS NULL OR v_driver_age_minutes IS NULL OR v_driver_age_minutes > v_gps_offline_min THEN
      IF NOT EXISTS (
        SELECT 1 FROM portal_notifications pn
        JOIN fleet_ops_recipients(r.route_id) rec ON rec.portal_user_id = pn.portal_user_id
        WHERE pn.event_type = 'route_gps_offline' AND pn.link = '/portal/fleet/dispatch?route=' || r.route_id AND pn.is_read = false
      ) THEN
        INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
        SELECT rec.portal_user_id, 'route_gps_offline', 'Live location lost', 'براہ راست لوکیشن بند ہو گئی',
          'The live GPS for ' || r.origin || ' → ' || r.destination || ' has not updated in over ' || v_gps_offline_min::int || ' minutes.',
          COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کی براہ راست GPS لوکیشن '
            || v_gps_offline_min::int || ' منٹ سے زیادہ وقت سے اپڈیٹ نہیں ہوئی۔',
          '/portal/fleet/dispatch?route=' || r.route_id, r.tenant_id
        FROM fleet_ops_recipients(r.route_id) rec;
      END IF;
      CONTINUE;
    END IF;

    v_pace_min_per_km := CASE WHEN r.distance_km IS NOT NULL AND r.distance_km > 0 AND r.route_duration_min IS NOT NULL
      THEN r.route_duration_min / r.distance_km ELSE NULL END;

    FOR stop IN SELECT s.id, s.label, s.lat::decimal AS lat, s.lng::decimal AS lng FROM route_stops s WHERE s.route_id = r.route_id AND s.stop_order > 0
    LOOP
      v_dist := haversine_km(v_driver_lat, v_driver_lng, stop.lat, stop.lng);
      v_eta_min := CASE WHEN v_pace_min_per_km IS NOT NULL THEN GREATEST(1, round(v_dist * v_pace_min_per_km)::int) ELSE NULL END;
      v_eta_suffix := CASE WHEN v_eta_min IS NOT NULL THEN ' — about ' || v_eta_min || ' min away' ELSE '' END;

      IF v_dist <= v_threshold_km AND NOT EXISTS (SELECT 1 FROM route_stop_proximity_alerts_sent a WHERE a.run_id = r.run_id AND a.stop_id = stop.id AND a.kind = 'board') THEN
        INSERT INTO route_stop_proximity_alerts_sent (run_id, stop_id, kind) VALUES (r.run_id, stop.id, 'board');

        INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
        SELECT rb.portal_user_id, 'route_bus_approaching', 'Your bus is approaching',
          'The vehicle for ' || r.origin || ' → ' || r.destination || ' is about ' || round(v_dist, 1) || ' km from ' || stop.label || v_eta_suffix || ' — be ready.',
          '/portal/marketplace/route/' || r.route_id, r.tenant_id
        FROM ride_bookings rb
        WHERE rb.route_id = r.route_id AND rb.board_stop_id = stop.id
          AND rb.travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date AND rb.status IN ('announced', 'confirmed');

        INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
        SELECT rs.portal_user_id, 'route_bus_approaching', 'Your bus is approaching',
          'The vehicle for ' || r.origin || ' → ' || r.destination || ' is about ' || round(v_dist, 1) || ' km from ' || stop.label || v_eta_suffix || ' — be ready.',
          '/portal/marketplace/route/' || r.route_id, r.tenant_id
        FROM route_subscriptions rs
        WHERE rs.route_id = r.route_id AND rs.board_stop_id = stop.id AND rs.status = 'active'
          AND NOT EXISTS (SELECT 1 FROM route_subscription_leave_days ld WHERE ld.subscription_id = rs.id AND ld.leave_date = (now() AT TIME ZONE 'Asia/Karachi')::date);
      END IF;

      IF v_dist <= v_alight_threshold_km AND NOT EXISTS (SELECT 1 FROM route_stop_proximity_alerts_sent a WHERE a.run_id = r.run_id AND a.stop_id = stop.id AND a.kind = 'alight') THEN
        INSERT INTO route_stop_proximity_alerts_sent (run_id, stop_id, kind) VALUES (r.run_id, stop.id, 'alight');

        INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
        SELECT rb.portal_user_id, 'route_alight_approaching', 'Get ready to get off',
          'Your stop, ' || stop.label || ', is about ' || round(v_dist, 1) || ' km away' || v_eta_suffix || '.',
          '/portal/marketplace/route/' || r.route_id, r.tenant_id
        FROM ride_bookings rb
        WHERE rb.route_id = r.route_id AND rb.alight_stop_id = stop.id
          AND rb.travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date AND rb.status IN ('announced', 'confirmed')
          AND rb.boarded_at IS NOT NULL AND rb.dropped_off_at IS NULL;
      END IF;
    END LOOP;
  END LOOP;
END;
$function$;
