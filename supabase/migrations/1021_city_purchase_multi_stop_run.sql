-- Migration 1021: a real multi-stop delivery run for City Purchase,
-- 2026-12-09.
--
-- Real ask: "if a biker picks a call of purchase while a villager set
-- hours after 2/3/4, how can one biker collect multiple purchase calls,
-- deliver to multiple addresses one by one, mark them done one by one
-- and receive cash one by one?" Confirmed live before building anything:
-- accept_city_purchase_request already lets one vehicle hold several
-- same-urgency-tier jobs at once (its own existing
-- vehicle_committed_urgency_tier guard only blocks MIXING tiers, not
-- holding more than one of the same tier) -- each request already has
-- its own fully independent buy/upload-bill/deliver/confirm lifecycle
-- keyed by its own id, so stops never interfere with each other. What
-- was actually missing: no cap (a driver could stack unlimited jobs),
-- and no single screen showing every active stop together in a
-- sensible order.
--
-- 1. A real, configurable cap -- same site_settings convention the fee
--    knobs already use, so the committee can raise/lower it later
--    without a code change.
CREATE OR REPLACE FUNCTION accept_city_purchase_request(p_request_id uuid, p_vehicle_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  v vehicles%ROWTYPE; r city_purchase_requests%ROWTYPE; q jsonb; v_committed_tier varchar; v_hours numeric; v_deadline timestamptz;
  v_active_count int; v_max_concurrent int;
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

  v_committed_tier := vehicle_committed_urgency_tier(p_vehicle_id);
  IF v_committed_tier IS NOT NULL AND v_committed_tier <> r.urgency THEN
    RAISE EXCEPTION 'You are committed to % deliveries right now — finish those before accepting a different urgency tier.', v_committed_tier USING ERRCODE = 'P0001';
  END IF;

  SELECT count(*) INTO v_active_count FROM city_purchase_requests
    WHERE accepted_vehicle_id = p_vehicle_id AND status NOT IN ('delivered', 'completed', 'cancelled', 'no_answer');
  v_max_concurrent := city_purchase_setting(COALESCE(r.tenant_id, v.tenant_id), 'city_purchase_max_concurrent_jobs', 3);
  IF v_active_count >= v_max_concurrent THEN
    RAISE EXCEPTION 'You already have % active deliveries — finish or deliver one before accepting another.', v_active_count USING ERRCODE = 'P0001';
  END IF;

  q := city_purchase_price(p_request_id, p_vehicle_id, NULL);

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

-- 2. One real screen's worth of data: every stop this driver currently
-- has open, together, ordered by whichever is due soonest -- so "which
-- one do I do first" has an actual answer instead of a pile of
-- unordered rows in the generic Jobs list.
CREATE OR REPLACE FUNCTION my_current_delivery_run() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', r.id, 'item', r.item, 'status', r.status, 'urgency', r.urgency,
    'total_fare_pkr', r.total_fare_pkr, 'goods_budget_pkr', r.goods_budget_pkr, 'actual_goods_cost_pkr', r.actual_goods_cost_pkr,
    'delivery_label', r.delivery_label, 'deliver_by', r.deliver_by,
    'city_name', ci.name, 'city_name_ur', ci.name_ur, 'has_bill_attachment', r.bill_attachment_path IS NOT NULL
  ) ORDER BY r.deliver_by ASC NULLS LAST, r.created_at ASC), '[]'::jsonb)
  FROM city_purchase_requests r
  JOIN cities ci ON ci.id = r.city_id
  WHERE r.accepted_vehicle_id IN (SELECT id FROM vehicles WHERE portal_user_id = current_portal_user_id())
    AND r.status NOT IN ('delivered', 'completed', 'cancelled', 'no_answer');
$$;
REVOKE ALL ON FUNCTION my_current_delivery_run() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION my_current_delivery_run() TO authenticated;
