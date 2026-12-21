-- Security review finding (Batch 1 item 3): advance_shop_order_
-- fulfillment's rank-based pipeline (pending -> accepted -> preparing
-- -> out_for_delivery -> delivered) is entirely separate from
-- shop_orders.status (announced -> confirmed/rejected, which is what
-- confirm_shop_order actually records commission against). Nothing
-- stopped a shop from walking fulfillment_status all the way to
-- 'delivered' while status stayed 'announced' -- completing the order
-- with no commission ever recorded, and no voucher at all for
-- monthly_lumpsum shops.
--
-- reject_shop_order already requires status = 'announced', so once
-- an order is confirmed it can't be rejected -- but a *delivered*
-- order whose status was still 'announced' (because fulfillment
-- never required confirmation first) could still be rejected after
-- the fact. Both gaps close together once 'delivered' requires
-- status = 'confirmed' first; the explicit fulfillment_status check
-- below is kept as a second, independent guard.
--
-- Verified against the LIVE function (not the stale migration 472
-- file, which is missing tenant_id scoping live already has --
-- flagged to the user separately, not touched here): copied verbatim
-- including `AND tenant_id = my_tenant_id()` and the tenant_id column
-- on every portal_notifications insert.

CREATE OR REPLACE FUNCTION public.advance_shop_order_fulfillment(p_order_id uuid, p_status character varying)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  o shop_orders%ROWTYPE; s shops%ROWTYPE; v_is_keeper boolean; item RECORD;
  v_rank_current int; v_rank_new int;
  v_ranks jsonb := '{"pending":0,"accepted":1,"preparing":2,"out_for_delivery":3,"delivered":4}'::jsonb;
BEGIN
  IF p_status NOT IN ('preparing', 'out_for_delivery', 'delivered', 'cancelled') THEN
    RAISE EXCEPTION 'Invalid status' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO o FROM shop_orders WHERE id = p_order_id AND tenant_id = my_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO s FROM shops WHERE id = o.shop_id;

  v_is_keeper := s.portal_user_id IS NOT NULL AND s.portal_user_id = current_portal_user_id() AND s.commission_mode = 'per_order';
  IF NOT (COALESCE(current_admin_permission('post_transactions'), false) OR v_is_keeper) THEN
    RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001';
  END IF;
  IF o.fulfillment_status IN ('delivered', 'cancelled') THEN
    RAISE EXCEPTION 'This order is already closed.' USING ERRCODE = 'P0001';
  END IF;

  IF p_status = 'cancelled' THEN
    IF o.status = 'confirmed' THEN
      RAISE EXCEPTION 'Payment for this order was already confirmed — reverse the voucher instead of cancelling here.' USING ERRCODE = 'P0001';
    END IF;
    FOR item IN SELECT product_id, quantity FROM shop_order_items WHERE order_id = p_order_id LOOP
      UPDATE shop_products SET quantity_on_hand = quantity_on_hand + item.quantity WHERE id = item.product_id;
    END LOOP;
    UPDATE shop_orders SET status = 'rejected', fulfillment_status = 'cancelled',
      rejected_reason = COALESCE(rejected_reason, 'Cancelled by shop') WHERE id = p_order_id;
    UPDATE shop_delivery_invitations SET status = 'expired', responded_at = now() WHERE order_id = p_order_id AND status = 'ringing';
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
    VALUES (o.portal_user_id, 'shop_order_cancelled', 'Order cancelled', 'Your order from ' || s.name || ' was cancelled.', '/portal/marketplace', o.tenant_id);
    RETURN;
  END IF;

  IF p_status = 'delivered' AND o.status <> 'confirmed' THEN
    RAISE EXCEPTION 'Confirm this order''s payment before marking it delivered.' USING ERRCODE = 'P0001';
  END IF;

  v_rank_current := (v_ranks->>o.fulfillment_status)::int;
  v_rank_new := (v_ranks->>p_status)::int;
  IF v_rank_new <> v_rank_current + 1 THEN
    RAISE EXCEPTION 'Orders must move through each step in order.' USING ERRCODE = 'P0001';
  END IF;

  UPDATE shop_orders SET
    fulfillment_status = p_status,
    out_for_delivery_at = CASE WHEN p_status = 'out_for_delivery' THEN now() ELSE out_for_delivery_at END,
    delivered_at = CASE WHEN p_status = 'delivered' THEN now() ELSE delivered_at END
  WHERE id = p_order_id;

  IF p_status = 'out_for_delivery' THEN
    IF o.fulfillment_mode = 'delivery' THEN
      PERFORM start_shop_delivery_ring(p_order_id);
      INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
      VALUES (o.portal_user_id, 'shop_order_out_for_delivery', 'Order out for delivery', 'Your order from ' || s.name || ' is on its way — looking for a rider now.', '/portal/marketplace', o.tenant_id);
    ELSE
      INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
      VALUES (o.portal_user_id, 'shop_order_out_for_delivery', 'Ready for pickup', 'Your order from ' || s.name || ' is ready — come collect it.', '/portal/marketplace', o.tenant_id);
    END IF;
  ELSIF p_status = 'delivered' THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
    VALUES (o.portal_user_id, 'shop_order_delivered', 'Order delivered',
      CASE WHEN o.fulfillment_mode = 'pickup' THEN 'Thanks for shopping at ' || s.name || '!'
        ELSE 'Your order from ' || s.name || ' has been delivered. Thanks for shopping!' END,
      '/portal/marketplace', o.tenant_id);
  END IF;
END;
$function$;

-- reject_shop_order (394's live body, verbatim) — adds an explicit,
-- independent guard against rejecting an already-delivered order (it
-- was already effectively blocked once status = 'confirmed' is
-- required for delivery, since this already requires status =
-- 'announced' — this makes the invariant explicit rather than
-- implicit/derived from the other function).
CREATE OR REPLACE FUNCTION public.reject_shop_order(p_order_id uuid, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE o shop_orders%ROWTYPE; s shops%ROWTYPE; item RECORD; v_is_keeper boolean;
BEGIN
  SELECT * INTO o FROM shop_orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found' USING ERRCODE = 'P0001'; END IF;
  IF o.fulfillment_status = 'delivered' THEN
    RAISE EXCEPTION 'This order has already been delivered — it cannot be rejected.' USING ERRCODE = 'P0001';
  END IF;
  IF o.status <> 'announced' THEN RAISE EXCEPTION 'This order is not awaiting confirmation.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO s FROM shops WHERE id = o.shop_id;

  v_is_keeper := s.portal_user_id IS NOT NULL AND s.portal_user_id = current_portal_user_id() AND s.commission_mode = 'per_order';
  IF NOT (COALESCE(current_admin_permission('post_transactions'), false) OR v_is_keeper) THEN
    RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001';
  END IF;

  FOR item IN SELECT product_id, quantity FROM shop_order_items WHERE order_id = p_order_id LOOP
    UPDATE shop_products SET quantity_on_hand = quantity_on_hand + item.quantity WHERE id = item.product_id;
  END LOOP;

  UPDATE shop_orders SET status = 'rejected', rejected_reason = p_reason WHERE id = p_order_id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (o.portal_user_id, 'shop_order_rejected', 'Order could not be confirmed',
    'Your order from ' || s.name || ' could not be confirmed.' || COALESCE(' ' || p_reason, ''), '/accounts');
END;
$function$;
