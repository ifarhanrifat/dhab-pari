-- Security review finding (Batch 2 item 8): neither reject_shop_order
-- nor notify_customer_bill_ready filtered by tenant (village) at all
-- — an admin with current_admin_permission('manage_parties' /
-- 'post_transactions') in one village could reject another village's
-- shop order, or trigger a bill-ready notification on another
-- village's customer, since current_admin_permission() itself isn't
-- tenant-scoped (it only checks the admin's own permission flags, not
-- which tenant the target row belongs to). my_tenant_id() is this
-- codebase's own helper for exactly this check, used throughout.
--
-- reject_shop_order here builds on migration 1107 (which added the
-- fulfillment_status = 'delivered' guard) — adding the tenant filter
-- on top of that, not reverting it.

CREATE OR REPLACE FUNCTION public.reject_shop_order(p_order_id uuid, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE o shop_orders%ROWTYPE; s shops%ROWTYPE; item RECORD; v_is_keeper boolean;
BEGIN
  SELECT * INTO o FROM shop_orders WHERE id = p_order_id AND tenant_id = my_tenant_id() FOR UPDATE;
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

CREATE OR REPLACE FUNCTION public.notify_customer_bill_ready(p_invoice_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_customer_id uuid;
  v_shop_id uuid;
  v_shop_name text;
  v_invoice_number int;
  v_total decimal;
BEGIN
  SELECT inv.customer_id, inv.invoice_number, inv.total_amount_pkr, c.shop_id, s.name
    INTO v_customer_id, v_invoice_number, v_total, v_shop_id, v_shop_name
    FROM shop_customer_invoices inv
    JOIN shop_customers c ON c.id = inv.customer_id
    JOIN shops s ON s.id = c.shop_id
    WHERE inv.id = p_invoice_id AND s.tenant_id = my_tenant_id();
  IF v_customer_id IS NULL THEN
    RAISE EXCEPTION 'Invoice not found.';
  END IF;
  IF NOT (current_admin_permission('manage_parties') OR user_manages_shop(v_shop_id)) THEN
    RAISE EXCEPTION 'You do not manage this account''s shop.';
  END IF;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  SELECT l.portal_user_id, 'shop_bill_ready',
    v_shop_name || ' — New Bill',
    'Bill #' || v_invoice_number || ' — Rs ' || trim(to_char(v_total, 'FM999,999,999,990')) || ' is ready. View it in Shop Credit / Udhar.',
    '/portal/my-credit'
  FROM shop_customer_links l WHERE l.customer_id = v_customer_id;
END;
$function$;
