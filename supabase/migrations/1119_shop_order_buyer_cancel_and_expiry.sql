-- Batch 5: place_shop_order deducts stock immediately on order
-- creation (quantity_on_hand -= qty), and the only existing way to
-- give it back is the shop rejecting the order (reject_shop_order).
-- A buyer who changes their mind, or an order the shop never acts
-- on at all, had no way to release that stock -- it just sat
-- reserved indefinitely against a sale that may never happen.
--
-- Adds:
-- 1. cancel_shop_order(p_order_id) -- buyer-only, only while still
--    'announced' (not yet confirmed or rejected), releases stock the
--    same way reject_shop_order does, notifies the shop.
-- 2. expire_stale_shop_orders() -- a 48-hour sweep (scheduler-only;
--    no legitimate client call site, matches the pattern already
--    used for the other sweep functions in this review) that
--    auto-cancels any order still 'announced' after 48 hours and
--    releases its stock, notifying both sides.
-- 'cancelled' and 'expired' are both added to shop_orders' status
-- check so a shop reviewing its order history can tell "the buyer
-- backed out" from "nobody acted on this in time" apart from the
-- shop's own rejections.

ALTER TABLE shop_orders DROP CONSTRAINT shop_orders_status_check;
ALTER TABLE shop_orders ADD CONSTRAINT shop_orders_status_check
  CHECK (status IN ('announced', 'confirmed', 'rejected', 'cancelled', 'expired'));

CREATE OR REPLACE FUNCTION public.cancel_shop_order(p_order_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o shop_orders%ROWTYPE; s shops%ROWTYPE; item RECORD;
BEGIN
  SELECT * INTO o FROM shop_orders WHERE id = p_order_id AND tenant_id = my_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found' USING ERRCODE = 'P0001'; END IF;
  IF o.portal_user_id IS DISTINCT FROM current_portal_user_id() THEN
    RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001';
  END IF;
  IF o.status <> 'announced' THEN
    RAISE EXCEPTION 'This order has already been confirmed — contact the shop directly to cancel it.' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO s FROM shops WHERE id = o.shop_id;

  FOR item IN SELECT product_id, quantity FROM shop_order_items WHERE order_id = p_order_id LOOP
    UPDATE shop_products SET quantity_on_hand = quantity_on_hand + item.quantity WHERE id = item.product_id;
  END LOOP;

  UPDATE shop_orders SET status = 'cancelled', fulfillment_status = 'cancelled' WHERE id = p_order_id;

  IF s.portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
    VALUES (s.portal_user_id, 'shop_order_cancelled', 'Order cancelled',
      'A buyer cancelled their order worth Rs ' || round(o.total_amount_pkr) || ' before it was confirmed.', '/portal/my-shop/reports', s.tenant_id);
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.cancel_shop_order(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_shop_order(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.expire_stale_shop_orders() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o RECORD; item RECORD; s shops%ROWTYPE;
BEGIN
  FOR o IN SELECT * FROM shop_orders WHERE status = 'announced' AND announced_at < now() - interval '48 hours' FOR UPDATE SKIP LOCKED LOOP
    FOR item IN SELECT product_id, quantity FROM shop_order_items WHERE order_id = o.id LOOP
      UPDATE shop_products SET quantity_on_hand = quantity_on_hand + item.quantity WHERE id = item.product_id;
    END LOOP;

    UPDATE shop_orders SET status = 'expired', fulfillment_status = 'cancelled' WHERE id = o.id;

    SELECT * INTO s FROM shops WHERE id = o.shop_id;
    IF s.portal_user_id IS NOT NULL THEN
      INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
      VALUES (s.portal_user_id, 'shop_order_expired', 'Order expired',
        'An unconfirmed order worth Rs ' || round(o.total_amount_pkr) || ' expired after 48 hours — its stock has been released.', '/portal/my-shop/reports', s.tenant_id);
    END IF;
    IF o.portal_user_id IS NOT NULL THEN
      INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
      VALUES (o.portal_user_id, 'shop_order_expired', 'Order expired',
        'Your order worth Rs ' || round(o.total_amount_pkr) || ' was not confirmed in time and has expired.', '/accounts', o.tenant_id);
    END IF;
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION public.expire_stale_shop_orders() FROM PUBLIC, anon, authenticated;

SELECT cron.schedule('expire-stale-shop-orders', '*/30 * * * *', $$SELECT expire_stale_shop_orders()$$);
