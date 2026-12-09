-- Migration 1019: make the City Purchase distance fare deterministic
-- too, 2026-12-09.
--
-- Real bug reported live: "when I as a villager sent the request...
-- the one way price was showing 110... and when the request arrived to
-- driver the one way price was showing 150." Root cause: the rider's
-- own posting-time estimate (city_purchase_fee_estimate) already used
-- a fixed, category-based typical per-km rate (bike Rs12/km, car
-- Rs20/km) -- but the REAL charge computed once a specific vehicle
-- accepts (city_purchase_price) used THAT vehicle's own individually
-- registered per_km_pkr instead (this tenant's real cars are set at
-- 14/35/15, none of which match the Rs20 typical default) -- so the
-- number a rider commits to and the number actually charged were never
-- guaranteed to match. Also explains "bike and car patrol price seems
-- to be same": zero bikes are currently registered in this fleet, so
-- in practice every request is filled by a car regardless of which
-- category the rider picked.
--
-- Same fix already applied to the service fee floor (migration 1016):
-- one deterministic number, known before anyone accepts, not dependent
-- on which specific vehicle ends up taking the job -- same model
-- ride-hailing apps use (a category fare, not each individual driver's
-- real operating cost).
CREATE OR REPLACE FUNCTION city_purchase_price(p_request_id uuid, p_vehicle_id uuid, p_fee_pkr numeric)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  r city_purchase_requests%ROWTYPE; v vehicles%ROWTYPE; ci cities%ROWTYPE; i city_purchase_invitations%ROWTYPE;
  v_mode varchar; v_leg numeric; v_distance numeric; v_detour_km numeric; v_free numeric; v_detour numeric := 0;
  v_tenant uuid; v_floor numeric; v_max numeric; v_fee numeric; v_car numeric; v_bike numeric; v_per_km numeric;
BEGIN
  SELECT * INTO r FROM city_purchase_requests WHERE id = p_request_id;
  SELECT * INTO v FROM vehicles WHERE id = p_vehicle_id;
  SELECT * INTO ci FROM cities WHERE id = r.city_id;
  SELECT * INTO i FROM city_purchase_invitations WHERE request_id = p_request_id AND vehicle_id = p_vehicle_id;
  v_tenant := COALESCE(r.tenant_id, v.tenant_id);

  v_mode := CASE WHEN i.source IN ('presence', 'trip_offer', 'route') THEN 'carry_back' ELSE 'dedicated' END;

  v_car := city_purchase_setting(v_tenant, 'city_purchase_typical_per_km_car_pkr', 20);
  v_bike := LEAST(city_purchase_setting(v_tenant, 'city_purchase_typical_per_km_bike_pkr', 12), v_car);
  v_per_km := CASE WHEN r.ride_type = 'car' THEN v_car ELSE v_bike END;

  v_leg := round_to_10(COALESCE(ci.distance_km, 0) * v_per_km);
  v_distance := CASE WHEN v_mode = 'carry_back' THEN v_leg ELSE v_leg * 2 END;

  v_detour_km := COALESCE(i.reference_distance_km,
    CASE WHEN r.pickup_lat IS NOT NULL AND ci.lat IS NOT NULL THEN round(haversine_km(r.pickup_lat, r.pickup_lng, ci.lat, ci.lng), 1) END);
  v_free := city_purchase_setting(v_tenant, 'city_purchase_detour_free_km', 2);
  IF v_detour_km IS NOT NULL AND v_detour_km > v_free THEN
    v_detour := round_to_10(v_detour_km * 2 * v_per_km);
  END IF;

  v_floor := COALESCE(r.service_fee_floor_pkr, city_purchase_fee_floor(v_tenant, r.area, r.urgency));
  v_max := GREATEST(v_floor, city_purchase_setting(v_tenant, 'city_purchase_fee_max_pkr', 5000));
  v_fee := GREATEST(COALESCE(p_fee_pkr, v_floor), v_floor);

  RETURN jsonb_build_object(
    'trip_mode', v_mode, 'source', i.source, 'reference_destination', i.reference_destination, 'area', r.area,
    'leg_pkr', v_leg, 'distance_fare_pkr', v_distance,
    'detour_km', v_detour_km, 'detour_free_km', v_free, 'on_route', v_detour_km IS NULL OR v_detour_km <= v_free, 'detour_fuel_pkr', v_detour,
    'fee_floor_pkr', v_floor, 'fee_max_pkr', v_max, 'addon_fee_pkr', v_fee, 'tip_pkr', COALESCE(r.tip_pkr, 0),
    'total_fare_pkr', v_distance + v_detour + v_fee + COALESCE(r.tip_pkr, 0),
    'deliver_within_hours', city_purchase_deliver_hours(r.area, r.urgency),
    'scheduled_date', r.scheduled_date,
    -- kept for older screens
    'addon_min_pkr', v_floor, 'addon_max_pkr', v_max, 'urgency_premium_pkr', 0, 'urgency_premium_pct', 0
  );
END;
$function$;

-- The per_km_pkr "ready to accept jobs" gate in accept_city_purchase_
-- request no longer means anything now that pricing never reads this
-- vehicle's own rate -- removing it so a driver (bike or car) can't be
-- wrongly blocked by a field that no longer affects anything here.
CREATE OR REPLACE FUNCTION accept_city_purchase_request(p_request_id uuid, p_vehicle_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  v vehicles%ROWTYPE; r city_purchase_requests%ROWTYPE; q jsonb; v_committed_tier varchar; v_hours numeric; v_deadline timestamptz;
BEGIN
  SELECT * INTO v FROM vehicles WHERE id = p_vehicle_id;
  IF NOT FOUND OR v.portal_user_id IS DISTINCT FROM current_portal_user_id() THEN
    RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO r FROM city_purchase_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request not found.' USING ERRCODE = 'P0001'; END IF;
  IF r.status <> 'ringing' THEN RAISE EXCEPTION 'This request is no longer open.' USING ERRCODE = 'P0001'; END IF;
  IF r.initiator_portal_user_id = current_portal_user_id() THEN
    RAISE EXCEPTION 'You cannot accept your own request.' USING ERRCODE = 'P0001';
  END IF;

  q := city_purchase_price(p_request_id, p_vehicle_id, NULL);

  v_committed_tier := vehicle_committed_urgency_tier(p_vehicle_id);
  IF v_committed_tier IS NOT NULL AND v_committed_tier <> r.urgency THEN
    RAISE EXCEPTION 'You are committed to % deliveries right now — finish those before accepting a different urgency tier.', v_committed_tier USING ERRCODE = 'P0001';
  END IF;

  UPDATE city_purchase_invitations SET status = 'accepted', responded_at = now()
    WHERE request_id = p_request_id AND vehicle_id = p_vehicle_id AND status = 'ringing';
  IF NOT FOUND THEN RAISE EXCEPTION 'You were not invited to this request, or someone else already accepted it.' USING ERRCODE = 'P0001'; END IF;
  UPDATE city_purchase_invitations SET status = 'expired', responded_at = now()
    WHERE request_id = p_request_id AND vehicle_id <> p_vehicle_id AND status = 'ringing';

  v_hours := city_purchase_deliver_hours(r.area, r.urgency);
  v_deadline := CASE WHEN v_hours IS NOT NULL THEN now() + make_interval(mins => (v_hours * 60)::int)
    ELSE ((GREATEST(COALESCE(r.scheduled_date, (now() AT TIME ZONE 'Asia/Karachi')::date), (now() AT TIME ZONE 'Asia/Karachi')::date) + time '23:59') AT TIME ZONE 'Asia/Karachi') END;

  UPDATE city_purchase_requests SET
    status = 'approved', accepted_vehicle_id = p_vehicle_id, trip_mode = q->>'trip_mode',
    distance_fare_pkr = (q->>'distance_fare_pkr')::numeric, detour_km = (q->>'detour_km')::numeric, detour_fuel_pkr = (q->>'detour_fuel_pkr')::numeric,
    addon_fee_pkr = (q->>'addon_fee_pkr')::numeric, total_fare_pkr = (q->>'total_fare_pkr')::numeric,
    approved_at = now(), driver_confirmed_at = now(), deliver_by = v_deadline
  WHERE id = p_request_id;

  PERFORM ensure_city_purchase_thread(p_request_id, p_vehicle_id, r.initiator_portal_user_id, r.item);

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (r.initiator_portal_user_id, 'city_purchase_accepted', 'Your city purchase request was accepted',
    v.owner_name || ' — Rs ' || round((q->>'total_fare_pkr')::numeric) || CASE WHEN q->>'trip_mode' = 'carry_back' THEN ' (one way)' ELSE ' (two way)' END,
    '/portal/marketplace/city-purchase/' || p_request_id);

  RETURN city_purchase_request_detail(p_request_id);
END;
$function$;
