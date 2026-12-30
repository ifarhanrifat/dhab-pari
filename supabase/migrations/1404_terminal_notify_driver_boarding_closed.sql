-- Part E Stage E2 (Dec 30 order), D4.4: "'بس روانہ کریں' (confirm
-- sheet listing unboarded passengers)."
--
-- Deliberately NOT a force-start of the trip. start_route_run
-- (true-latest: 1362) gates on is_route_administrator(p_route_id) OR
-- is_route_operator(p_route_id) -- owner/manager, or the actual
-- driver/co-driver/current-shift-driver -- never terminal_staff, and
-- it runs real driver-safety checks along the way (today's vehicle
-- inspection, the two-driver/rest-hour rule, a stale-run auto-close).
-- Wiring a plain terminal clerk into that exact RPC would mean either
-- bypassing those checks for a staff caller or letting staff silently
-- skip them for the driver -- a real safety-process change this
-- session isn't making on its own judgement. The actual authority to
-- depart stays with the driver, same as it already works today.
--
-- What this gives the terminal desk instead: a way to tell the
-- driver "boarding's closed on this end" and list who's still not on
-- board when they say so -- the real, safe half of "بس روانہ کریں"
-- that's actually staff's job. The listing itself needs no new query
-- at all (route_departure_chalan, already loaded by this screen,
-- already carries boarded_at per passenger); this is just the
-- notify-the-driver action once the (frontend-side) confirm sheet is
-- dismissed.
CREATE OR REPLACE FUNCTION public.notify_driver_boarding_closed(p_route_id uuid, p_direction character varying DEFAULT 'outbound', p_unboarded_count integer DEFAULT 0)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_driver record; v_co_driver record;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  IF NOT (is_route_administrator(p_route_id) OR is_route_operator(p_route_id) OR is_terminal_incharge_or_admin(route_origin_counter_id(p_route_id))) THEN
    RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_driver FROM effective_route_driver(p_route_id, v_today);
  SELECT * INTO v_co_driver FROM effective_route_co_driver(p_route_id, v_today);

  IF v_driver.portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_driver.portal_user_id, 'terminal_boarding_closed', 'Terminal says boarding is closed', 'ٹرمینل نے بورڈنگ بند کر دی',
      v_route.origin || ' → ' || v_route.destination || ': boarding is closed at the terminal.' ||
        CASE WHEN p_unboarded_count > 0 THEN ' ' || p_unboarded_count || ' passenger(s) have not boarded yet.' ELSE '' END,
      COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' — ٹرمینل پر بورڈنگ بند ہو گئی ہے۔' ||
        CASE WHEN p_unboarded_count > 0 THEN ' ' || p_unboarded_count || ' مسافر ابھی سوار نہیں ہوئے۔' ELSE '' END,
      '/portal/drive');
  END IF;

  IF v_co_driver.portal_user_id IS NOT NULL AND v_co_driver.portal_user_id IS DISTINCT FROM v_driver.portal_user_id THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_co_driver.portal_user_id, 'terminal_boarding_closed', 'Terminal says boarding is closed', 'ٹرمینل نے بورڈنگ بند کر دی',
      v_route.origin || ' → ' || v_route.destination || ': boarding is closed at the terminal.' ||
        CASE WHEN p_unboarded_count > 0 THEN ' ' || p_unboarded_count || ' passenger(s) have not boarded yet.' ELSE '' END,
      COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' — ٹرمینل پر بورڈنگ بند ہو گئی ہے۔' ||
        CASE WHEN p_unboarded_count > 0 THEN ' ' || p_unboarded_count || ' مسافر ابھی سوار نہیں ہوئے۔' ELSE '' END,
      '/portal/drive');
  END IF;

  PERFORM log_fleet_action(v_vehicle.fleet_id, 'terminal_boarding_closed_notified', jsonb_build_object('route_id', p_route_id, 'direction', p_direction, 'unboarded_count', p_unboarded_count));
END;
$$;
REVOKE ALL ON FUNCTION public.notify_driver_boarding_closed(uuid, character varying, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.notify_driver_boarding_closed(uuid, character varying, integer) TO authenticated;
