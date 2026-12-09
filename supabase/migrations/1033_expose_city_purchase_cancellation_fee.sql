-- Real bug, investigated deeply per direct report: "I cancelled an
-- order the rider already purchased... it says you'll pay Rs 600...
-- neither that money showing in the rider account, how will it work
-- for the driver end?"
--
-- Root cause confirmed by reading the actual code, not guessed: City
-- Purchase (like every other peer-to-peer mobility/marketplace payment
-- in this app -- shadi balances, hourly/rental overage, equipment fees)
-- was never built with an in-app wallet at all -- cancel_city_purchase_
-- request (772) computes cancellation_fee_pkr and writes it straight to
-- the row with an explicit "settle in person" note. That's consistent,
-- deliberate design across this whole app, not a gap on its own.
--
-- The REAL gap: cancellation_fee_pkr was written to the database but
-- NEVER read back by anything -- not city_purchase_request_detail()
-- (the single-request page both rider and driver open), not my_city_
-- purchase_requests() (the list/jobs RPC). It only ever reached either
-- party as a push notification that scrolls away -- nothing durable for
-- either side to point back to, or for a dispute. Exposing it from both
-- read paths so it becomes a persistent, visible fact on the request
-- itself, not something that only ever existed for a moment in a
-- notification.

CREATE OR REPLACE FUNCTION city_purchase_request_detail(p_request_id uuid) RETURNS jsonb AS $$
  SELECT jsonb_build_object(
    'request', jsonb_build_object(
      'id', r.id, 'item', r.item, 'has_item_attachment', (r.item_attachment_path IS NOT NULL), 'pickup_label', r.pickup_label,
      'pickup_lat', r.pickup_lat, 'pickup_lng', r.pickup_lng, 'goods_budget_pkr', r.goods_budget_pkr, 'status', r.status,
      'urgency', r.urgency,
      'distance_fare_pkr', r.distance_fare_pkr, 'addon_fee_pkr', r.addon_fee_pkr, 'detour_fuel_pkr', r.detour_fuel_pkr, 'total_fare_pkr', r.total_fare_pkr,
      'tip_pkr', r.tip_pkr, 'area', r.area, 'ride_type', r.ride_type, 'estimated_fee_pkr', r.estimated_fee_pkr,
      'actual_goods_cost_pkr', r.actual_goods_cost_pkr, 'has_bill_attachment', (r.bill_attachment_path IS NOT NULL),
      'cancellation_fee_pkr', r.cancellation_fee_pkr, 'cancelled_at', r.cancelled_at,
      'city_name', ci.name, 'city_name_ur', ci.name_ur, 'city_km', ci.distance_km,
      'accepted_vehicle_id', av.id, 'accepted_owner_name', av.owner_name, 'accepted_owner_mobile', av.owner_mobile, 'accepted_vehicle_type', av.vehicle_type,
      'initiator_portal_user_id', r.initiator_portal_user_id,
      'created_at', r.created_at
    ),
    'invitations', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'vehicle_id', v.id, 'owner_name', v.owner_name, 'source', i.source, 'reference_destination', i.reference_destination,
        'status', i.status, 'invited_at', i.invited_at, 'responded_at', i.responded_at
      ) ORDER BY i.invited_at)
      FROM city_purchase_invitations i JOIN vehicles v ON v.id = i.vehicle_id WHERE i.request_id = r.id
    ), '[]'::jsonb)
  )
  FROM city_purchase_requests r
  JOIN cities ci ON ci.id = r.city_id
  LEFT JOIN vehicles av ON av.id = r.accepted_vehicle_id
  WHERE r.id = p_request_id AND is_party_to_city_purchase(r.id);
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION my_city_purchase_requests() RETURNS jsonb AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', r.id, 'item', r.item, 'status', r.status, 'urgency', r.urgency, 'total_fare_pkr', r.total_fare_pkr, 'estimated_fee_pkr', r.estimated_fee_pkr, 'created_at', r.created_at,
    'city_name', ci.name, 'city_name_ur', ci.name_ur,
    'pickup_label', r.pickup_label, 'pickup_lat', r.pickup_lat, 'pickup_lng', r.pickup_lng,
    'delivery_label', r.delivery_label, 'delivery_lat', r.delivery_lat, 'delivery_lng', r.delivery_lng,
    'area', r.area, 'ride_type', r.ride_type, 'scheduled_date', r.scheduled_date, 'scheduled_time', r.scheduled_time,
    'tip_pkr', r.tip_pkr, 'payment_method', r.payment_method, 'goods_budget_pkr', r.goods_budget_pkr,
    'cancellation_fee_pkr', r.cancellation_fee_pkr,
    'as_role', CASE WHEN EXISTS (SELECT 1 FROM vehicles v WHERE v.id = r.accepted_vehicle_id AND v.portal_user_id = current_portal_user_id()) THEN 'driver' ELSE 'user' END
  ) ORDER BY r.created_at DESC), '[]'::jsonb)
  FROM city_purchase_requests r JOIN cities ci ON ci.id = r.city_id
  WHERE r.initiator_portal_user_id = current_portal_user_id()
     OR EXISTS (SELECT 1 FROM vehicles v WHERE v.id = r.accepted_vehicle_id AND v.portal_user_id = current_portal_user_id());
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;
