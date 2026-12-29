-- Migration 1389: Round 7, item A4 — "New bus driver not saved: QA-
-- TEST-07 added with main driver Rawalpindi Three; bus page and
-- driver list show 'QA Fleet Owner One'."
--
-- Confirmed live the driver WAS saved correctly: vehicles.portal_user_id
-- for QA-TEST-07 is Rawalpindi Three's, and a direct join to
-- portal_users resolves his name correctly. Two separate read-side
-- bugs explain why neither page showed it:
--
-- 1. fleet_bus_detail (1182)'s driver field is
--    COALESCE(eff.driver_name, v.owner_name) -- eff comes from
--    effective_route_driver(v_route_id, today), which needs an
--    existing route to resolve anything. A brand-new bus has no
--    vehicle_routes row yet, so v_route_id is NULL, eff never runs,
--    and this falls straight to v.owner_name -- vehicles.owner_name,
--    which create_fleet_vehicle_direct (888/987/1310) always sets to
--    the FLEET OWNER'S own name (current_portal_user_id() at creation
--    time, confirmed live), never the assigned driver's, and no RPC
--    (creation or set_vehicle_primary_driver/1249) ever updates it
--    afterward. Added a fallback tier in between: the vehicle's own
--    static primary_driver (v.portal_user_id), before falling all
--    the way to owner_name. Once a route exists this was presumably
--    already masked for most buses -- the gap only shows for a bus
--    with no route yet, exactly this case.
--
-- 2. fleet_driver_roster (1359)'s own jsonb never had a driver_name
--    field at all -- despite fleet/drivers/page.tsx (its only
--    consumer) rendering `r.driver_name ?? r.owner_name` already, per
--    that file's own comment, expecting exactly this fallback shape.
--    With no driver_name ever present, every row fell through to the
--    same stale owner_name. Added, resolved from the same
--    v.portal_user_id the existing fs join already keys off of.

CREATE OR REPLACE FUNCTION public.fleet_bus_detail(p_vehicle_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_route_id uuid;
  v_account_id uuid;
  v_result jsonb;
BEGIN
  IF NOT (can_manage_vehicle(p_vehicle_id) OR COALESCE(current_admin_permission('manage_parties'), false)) THEN
    RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001';
  END IF;

  SELECT vr.id INTO v_route_id FROM vehicle_routes vr WHERE vr.vehicle_id = p_vehicle_id
  ORDER BY vr.is_active DESC, vr.created_at DESC NULLS LAST LIMIT 1;
  SELECT a.id INTO v_account_id FROM accounts a WHERE a.vehicle_id = p_vehicle_id;

  SELECT jsonb_build_object(
    'vehicle', (SELECT jsonb_build_object(
      'id', v.id, 'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type, 'model', v.model, 'color', v.color,
      'total_seats', v.total_seats, 'has_ac', v.has_ac, 'is_sleeper', v.is_sleeper, 'is_electric', v.is_electric,
      'owner_name', v.owner_name, 'owner_mobile', v.owner_mobile, 'photo_urls', v.photo_urls,
      'fleet_id', v.fleet_id, 'fleet_name', f.name
    ) FROM vehicles v JOIN fleets f ON f.id = v.fleet_id WHERE v.id = p_vehicle_id),

    'route', (SELECT jsonb_build_object(
      'id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'departure_time', vr.departure_time, 'is_active', vr.is_active
    ) FROM vehicle_routes vr WHERE vr.id = v_route_id),

    'today', (SELECT jsonb_build_object(
      'delay_minutes', delay.delay_minutes, 'not_run', COALESCE(delay.not_run, false), 'not_run_reason', delay.not_run_reason,
      'state', CASE
        WHEN v_route_id IS NULL THEN 'no_route'
        WHEN last_run.id IS NULL THEN 'not_started'
        WHEN last_run.direction = 'outbound' AND last_run.ended_at IS NULL THEN 'outbound_in_progress'
        WHEN last_run.direction = 'outbound' AND last_run.ended_at IS NOT NULL THEN 'waiting_at_destination'
        WHEN last_run.direction = 'return' AND last_run.ended_at IS NULL THEN 'return_in_progress'
        ELSE 'completed_today' END,
      'started_at', last_run.started_at, 'ended_at', last_run.ended_at
    ) FROM (SELECT 1) one
      LEFT JOIN LATERAL (
        SELECT id, direction, started_at, ended_at FROM route_runs WHERE route_id = v_route_id AND started_at::date = v_today
        ORDER BY started_at DESC LIMIT 1
      ) last_run ON true
      LEFT JOIN route_day_delays delay ON delay.route_id = v_route_id AND delay.travel_date = v_today AND delay.direction = COALESCE(last_run.direction, 'outbound')
    ),

    'live_position', (SELECT jsonb_build_object('lat', rll.lat, 'lng', rll.lng, 'updated_at', rll.updated_at)
      FROM route_live_locations rll WHERE rll.route_id = v_route_id ORDER BY rll.updated_at DESC LIMIT 1),

    'driver', (SELECT jsonb_build_object('name', COALESCE(eff.driver_name, primary_pu.full_name, v.owner_name), 'mobile', COALESCE(pu.mobile, primary_pu.mobile, v.owner_mobile))
      FROM vehicles v
      LEFT JOIN LATERAL effective_route_driver(v_route_id, v_today) eff ON v_route_id IS NOT NULL
      LEFT JOIN portal_users pu ON pu.id = eff.portal_user_id
      LEFT JOIN portal_users primary_pu ON primary_pu.id = v.portal_user_id
      WHERE v.id = p_vehicle_id),

    'documents', COALESCE((SELECT jsonb_agg(jsonb_build_object(
      'document_type', vd.document_type, 'expiry_date', vd.expiry_date, 'file_url', vd.file_url,
      'days_remaining', (vd.expiry_date - v_today),
      'status', CASE
        WHEN vd.expiry_date < v_today THEN 'expired'
        WHEN vd.expiry_date <= v_today + 30 THEN 'expiring_soon'
        ELSE 'valid' END
    ) ORDER BY vd.expiry_date) FROM vehicle_documents vd WHERE vd.vehicle_id = p_vehicle_id), '[]'::jsonb),

    'trip_history', COALESCE((SELECT jsonb_agg(jsonb_build_object(
      'direction', r.direction, 'started_at', r.started_at, 'ended_at', r.ended_at
    ) ORDER BY r.started_at DESC) FROM (
      SELECT direction, started_at, ended_at FROM route_runs WHERE route_id = v_route_id ORDER BY started_at DESC LIMIT 10
    ) r), '[]'::jsonb),

    'fuel_log', COALESCE((SELECT jsonb_agg(jsonb_build_object(
      'odometer_km', fl.odometer_km, 'litres', fl.litres, 'rate_pkr', fl.rate_pkr, 'total_pkr', fl.total_pkr, 'created_at', fl.created_at
    ) ORDER BY fl.created_at DESC) FROM (
      SELECT * FROM vehicle_fuel_log WHERE vehicle_id = p_vehicle_id ORDER BY created_at DESC LIMIT 10
    ) fl), '[]'::jsonb),

    'repairs', COALESCE((SELECT jsonb_agg(jsonb_build_object(
      'amount_pkr', e.amount_pkr, 'note', e.note, 'expense_date', e.expense_date
    ) ORDER BY e.expense_date DESC) FROM (
      SELECT * FROM vehicle_expenses WHERE vehicle_id = p_vehicle_id AND category = 'maintenance' ORDER BY expense_date DESC LIMIT 10
    ) e), '[]'::jsonb),

    'income', jsonb_build_object(
      'wallet_balance_pkr', CASE WHEN v_account_id IS NULL THEN 0 ELSE seller_account_balance(v_account_id) END,
      'commission_owed_pkr', CASE WHEN v_account_id IS NULL THEN 0 ELSE GREATEST(0, -seller_account_balance(v_account_id)) END
    )
  ) INTO v_result;

  RETURN v_result;
END;
$$;

CREATE OR REPLACE FUNCTION public.fleet_driver_roster(p_fleet_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $function$
DECLARE v_result jsonb;
BEGIN
  IF NOT fleet_viewer_is_owner_or_fleet_manager(p_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or manager can view the driver roster.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(row ORDER BY row->>'vehicle_number'), '[]'::jsonb) INTO v_result FROM (
    SELECT jsonb_build_object(
      'vehicle_id', v.id, 'vehicle_number', v.vehicle_number, 'owner_name', v.owner_name, 'owner_mobile', v.owner_mobile, 'vehicle_type', v.vehicle_type,
      'fleet_staff_id', fs.id, 'driver_name', driver_pu.full_name,
      'status', CASE WHEN active.id IS NOT NULL THEN 'on_trip' ELSE 'free' END,
      'active_route', CASE WHEN active.id IS NOT NULL THEN jsonb_build_object('origin', avr.origin, 'destination', avr.destination, 'origin_ur', avr.origin_ur, 'destination_ur', avr.destination_ur, 'started_at', active.started_at) ELSE NULL END,
      'free_at_station', CASE WHEN active.id IS NULL THEN COALESCE(last_run.city, home.origin) ELSE NULL END
    ) AS row
    FROM vehicles v
    LEFT JOIN fleet_staff fs ON fs.portal_user_id = v.portal_user_id AND fs.fleet_id = p_fleet_id
    LEFT JOIN portal_users driver_pu ON driver_pu.id = v.portal_user_id
    LEFT JOIN LATERAL (
      SELECT rr.id, rr.started_at, rr.route_id FROM route_runs rr JOIN vehicle_routes vr2 ON vr2.id = rr.route_id
      WHERE vr2.vehicle_id = v.id AND rr.ended_at IS NULL ORDER BY rr.started_at DESC LIMIT 1
    ) active ON true
    LEFT JOIN vehicle_routes avr ON avr.id = active.route_id
    LEFT JOIN LATERAL (
      SELECT CASE WHEN rr.direction = 'outbound' THEN vr3.destination ELSE vr3.origin END AS city
      FROM route_runs rr JOIN vehicle_routes vr3 ON vr3.id = rr.route_id
      WHERE vr3.vehicle_id = v.id AND rr.ended_at IS NOT NULL ORDER BY rr.ended_at DESC LIMIT 1
    ) last_run ON true
    LEFT JOIN LATERAL (
      SELECT origin FROM vehicle_routes WHERE vehicle_id = v.id AND is_active ORDER BY created_at LIMIT 1
    ) home ON true
    WHERE v.fleet_id = p_fleet_id
  ) rows;
  RETURN v_result;
END;
$function$;
