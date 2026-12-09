-- Migration 1016: collapse City Purchase's driver-quote / rider-approve /
-- driver-lock dance into one plain accept, 2026-12-09.
--
-- Real ask, confirmed after tracing the live RPCs: today a driver must
-- TYPE IN their own fee within a committee floor/max range to accept a
-- request (accept_city_purchase_request's p_addon_fee_pkr) -- this
-- doesn't finalize anything, it only moves the request to 'priced'.
-- The RIDER then has to separately open the request, tick a box and
-- tap "Approve Price" (approve_city_purchase_price) before the DRIVER
-- can tap a third button, "Lock Deal" (confirm_city_purchase_deal),
-- before they're even allowed to start shopping. Four human steps
-- before any purchasing starts, for a fee the rider already saw a real
-- computed estimate of before even posting the request. This is
-- exactly the "offering extra"/garbage flagged live, and the
-- ChatGPT review's "driver sets their own service fee... don't ask
-- drivers to accept without showing their actual payout" critique
-- (which doesn't actually apply any more to the rider-facing fee
-- estimate -- city_purchase_fee_estimate already computes a real
-- formula-based number -- it's specifically the acceptance-side
-- negotiation that needed removing).
--
-- Fix: the fee the rider already saw (the committee floor for this
-- area/urgency/distance -- city_purchase_price's own p_fee_pkr already
-- defaults to that floor when passed NULL, so no new pricing logic is
-- needed) becomes the final number. Accepting now folds in exactly what
-- approve_city_purchase_price + confirm_city_purchase_deal used to do
-- across two more human steps: sets status straight to 'approved',
-- stamps driver_confirmed_at immediately, and computes the real
-- delivery deadline right away -- so a driver's one tap lands them
-- directly on the purchase screen (upload bill, mark purchased), and a
-- rider never sees a "please review this price" screen at all.
DROP FUNCTION IF EXISTS accept_city_purchase_request(uuid, uuid, numeric);
DROP FUNCTION IF EXISTS approve_city_purchase_price(uuid);
DROP FUNCTION IF EXISTS confirm_city_purchase_deal(uuid);

CREATE FUNCTION accept_city_purchase_request(p_request_id uuid, p_vehicle_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  v vehicles%ROWTYPE; r city_purchase_requests%ROWTYPE; q jsonb; v_committed_tier varchar; v_hours numeric; v_deadline timestamptz;
BEGIN
  SELECT * INTO v FROM vehicles WHERE id = p_vehicle_id;
  IF NOT FOUND OR v.portal_user_id IS DISTINCT FROM current_portal_user_id() THEN
    RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001';
  END IF;
  IF v.per_km_pkr IS NULL THEN
    RAISE EXCEPTION 'Your per-km rate has not been set yet — ask the committee to set it before accepting jobs.' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO r FROM city_purchase_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request not found.' USING ERRCODE = 'P0001'; END IF;
  IF r.status <> 'ringing' THEN RAISE EXCEPTION 'This request is no longer open.' USING ERRCODE = 'P0001'; END IF;
  IF r.initiator_portal_user_id = current_portal_user_id() THEN
    RAISE EXCEPTION 'You cannot accept your own request.' USING ERRCODE = 'P0001';
  END IF;

  -- No driver-quoted fee any more -- city_purchase_price's p_fee_pkr
  -- already resolves to the committee floor when passed NULL.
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

  -- Same deadline math confirm_city_purchase_deal used to compute at its
  -- own separate step -- now happens the instant the request is accepted.
  v_hours := city_purchase_deliver_hours(r.area, r.urgency);
  v_deadline := CASE WHEN v_hours IS NOT NULL THEN now() + make_interval(mins => (v_hours * 60)::int)
    ELSE ((GREATEST(COALESCE(r.scheduled_date, (now() AT TIME ZONE 'Asia/Karachi')::date), (now() AT TIME ZONE 'Asia/Karachi')::date) + time '23:59') AT TIME ZONE 'Asia/Karachi') END;

  UPDATE city_purchase_requests SET
    status = 'approved', accepted_vehicle_id = p_vehicle_id, trip_mode = q->>'trip_mode',
    distance_fare_pkr = (q->>'distance_fare_pkr')::numeric, detour_km = (q->>'detour_km')::numeric, detour_fuel_pkr = (q->>'detour_fuel_pkr')::numeric,
    addon_fee_pkr = (q->>'addon_fee_pkr')::numeric, total_fare_pkr = (q->>'total_fare_pkr')::numeric,
    approved_at = now(), driver_confirmed_at = now(), deliver_by = v_deadline
  WHERE id = p_request_id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (r.initiator_portal_user_id, 'city_purchase_accepted', 'Your city purchase request was accepted',
    v.owner_name || ' — Rs ' || round((q->>'total_fare_pkr')::numeric) || CASE WHEN q->>'trip_mode' = 'carry_back' THEN ' (one way)' ELSE ' (two way)' END,
    '/portal/marketplace/city-purchase/' || p_request_id);

  RETURN city_purchase_request_detail(p_request_id);
END;
$function$;

REVOKE ALL ON FUNCTION accept_city_purchase_request(uuid, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION accept_city_purchase_request(uuid, uuid) TO authenticated, service_role;
