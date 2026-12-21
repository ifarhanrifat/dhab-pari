-- Security review finding (Batch 3): complete_trip_booking posts
-- commission to system='donors_projects'/code='DP-4050' instead of
-- the per-tenant marketplace commission account, and its booking
-- lookup has no tenant scoping.
--
-- This is the SAME regression twice: migration 765 already diagnosed
-- and fixed this exact bug once (764 had copied complete_trip_
-- booking's body from a stale, pre-multi-tenancy read earlier in that
-- session instead of grepping the current definition — DP-4050
-- doesn't exist any more, so commission silently failed outright
-- whenever commission_pct > 0). Migration 830 then reintroduced the
-- identical mistake while adding an unrelated, real feature (a
-- rider-facing "ride completed" notification) — its own comment
-- confirms the notification was the only intended change to this
-- function, so 765's tenant scoping, correct account, and category-
-- aware commission calc were all silently lost again as a side
-- effect, not on purpose.
--
-- Restores 765's body exactly, keeping 830's portal_notifications
-- addition on top (not reverting it).
--
-- NOT done here, flagged separately: "record commission even if the
-- driver never taps Complete" needs a real auto-completion design
-- (what counts as "done" without a tap — time since departure? GPS
-- arrival at destination? how long to wait before assuming
-- completion rather than an abandoned/cancelled trip?) — this
-- codebase has cron sweeps for the equivalent route-run problem
-- (ghost-departure-sweep, stale-route-run-sweep) but none of those
-- patterns map directly onto a one-off trip booking without risking
-- auto-completing (and charging commission on) a trip that never
-- actually happened. Needs its own design pass, not a rushed guess
-- here.

CREATE OR REPLACE FUNCTION public.complete_trip_booking(p_trip_booking_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  b vehicle_trip_bookings%ROWTYPE; v vehicles%ROWTYPE; o vehicle_trip_offers%ROWTYPE;
  v_vehicle_account uuid; v_commission_account uuid; v_commission_pct decimal; v_commission_amount decimal := 0;
  v_commission_voucher_id uuid; v_trip_label text;
BEGIN
  SELECT * INTO b FROM vehicle_trip_bookings WHERE id = p_trip_booking_id AND tenant_id = my_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found' USING ERRCODE = 'P0001'; END IF;
  IF b.status NOT IN ('confirmed', 'in_progress') THEN RAISE EXCEPTION 'This trip is not awaiting completion.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v FROM vehicles WHERE id = b.vehicle_id;
  SELECT * INTO o FROM vehicle_trip_offers WHERE id = b.trip_offer_id;
  IF v.portal_user_id IS DISTINCT FROM current_portal_user_id() AND NOT COALESCE(current_admin_permission('post_transactions'), false) THEN
    RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001';
  END IF;

  UPDATE vehicle_trip_bookings SET status = 'completed', completed_at = now() WHERE id = p_trip_booking_id;

  v_trip_label := CASE WHEN o.trip_type = 'return' THEN 'return trip' ELSE 'trip' END;

  IF v.commission_mode = 'per_order' THEN
    v_vehicle_account := ensure_vehicle_account(v.id);
    SELECT id INTO v_commission_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-4050' AND tenant_id = my_tenant_id();
    v_commission_pct := CASE WHEN v.category_id IS NOT NULL THEN vehicle_category_commission_pct(v.category_id, o.classification) ELSE vehicle_commission_pct(v.vehicle_type, o.classification) END;
    v_commission_amount := round(b.total_amount_pkr * v_commission_pct / 100, 2);
    IF v_commission_amount > 0 THEN
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
      VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
        'Marketplace commission — ' || o.origin || ' → ' || o.destination || ' ' || v_trip_label || ' (paid directly to driver)', v_commission_amount, v_commission_account, v_vehicle_account, v.owner_name)
      RETURNING id INTO v_commission_voucher_id;
      UPDATE vehicle_trip_bookings SET commission_voucher_id = v_commission_voucher_id WHERE id = p_trip_booking_id;
    END IF;
    PERFORM check_seller_balance_notify('vehicle', v.id);
  END IF;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (b.portal_user_id, 'trip_booking_completed', 'Ride completed',
    o.origin || ' → ' || o.destination || ' has finished. Fare: Rs ' || round(b.total_amount_pkr), '/portal/marketplace/shared');

  RETURN jsonb_build_object('amount', b.total_amount_pkr, 'commission', v_commission_amount);
END;
$function$;
