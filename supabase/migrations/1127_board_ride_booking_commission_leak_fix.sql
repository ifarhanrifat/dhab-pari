-- Real gap, found 2026-12-22 (item 3 pre-check, work order): board_ride_bookings
-- (the driver's "mark passenger boarded" action) never transitioned a
-- booking's status and never called confirm_ride_booking. A driver could
-- board a passenger who paid cash directly at boarding, and if nobody
-- separately ran confirm_ride_booking afterward, that per_order vehicle's
-- marketplace commission for the ride was never posted -- silently, with
-- no sweep ever catching it (run_stale_booking_sweep explicitly skips
-- anything already accepted).
--
-- Fix: extract confirm_ride_booking's per_order commission-posting body
-- into a shared, un-gated helper (post_ride_booking_commission) that both
-- confirm_ride_booking (admin/keeper-triggered, as before) and
-- board_ride_bookings (driver-triggered, new) can call. board_ride_bookings
-- has ALREADY verified, before this call, that the caller legitimately
-- operates this specific vehicle (is_route_operator(...) / the adda
-- vehicle-ownership check) -- a narrower, specific authorization than
-- confirm_ride_booking's own post_transactions/keeper gate -- so it's safe
-- to post commission from there directly without re-checking that gate.
--
-- Scope: this only closes the leak for commission_mode = 'per_order'
-- vehicles, which is the only case with a per-order commission to leak.
-- monthly_lumpsum vehicles have no per-trip commission (handled by the
-- separate monthly cron charge) -- their gross-voucher confirmation stays
-- a deliberate, unchanged manual admin step via confirm_ride_booking, same
-- as before this migration. That is a conscious choice, not an oversight:
-- the existing post_transactions gate on that branch is a real cash-
-- reconciliation control, and nothing about this bug touches it.

CREATE FUNCTION post_ride_booking_commission(p_booking_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  b ride_bookings%ROWTYPE; ctx RECORD; v vehicles%ROWTYPE;
  v_vehicle_account uuid; v_commission_account uuid;
  v_commission_pct decimal; v_commission_amount decimal;
  v_commission_voucher_id uuid;
BEGIN
  -- Trusted-caller contract: no authorization check here on purpose --
  -- only confirm_ride_booking and board_ride_bookings call this, and both
  -- have already established the caller's right to act on this booking's
  -- vehicle before reaching this point. Not reachable directly by a client.
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id AND tenant_id = my_tenant_id() FOR UPDATE;
  IF NOT FOUND OR b.status <> 'announced' THEN RETURN NULL; END IF;

  SELECT * INTO ctx FROM ride_booking_context(p_booking_id);
  SELECT * INTO v FROM vehicles WHERE id = ctx.vehicle_id;
  IF v.commission_mode <> 'per_order' THEN RETURN NULL; END IF;

  v_vehicle_account := ensure_vehicle_account(v.id);
  SELECT id INTO v_commission_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-4050' AND tenant_id = b.tenant_id;

  v_commission_pct := vehicle_commission_pct(v.vehicle_type, ctx.classification);
  v_commission_amount := round(b.total_amount_pkr * v_commission_pct / 100, 2);

  IF v_commission_amount > 0 THEN
    INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
    VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
      'Marketplace commission — ' || ctx.origin || ' → ' || ctx.destination || ' ride (paid directly to driver)', v_commission_amount, v_commission_account, v_vehicle_account, v.owner_name)
    RETURNING id INTO v_commission_voucher_id;
  END IF;

  UPDATE ride_bookings SET status = 'confirmed', confirmed_at = now(), confirmed_by = current_admin_user_id(),
    commission_voucher_id = v_commission_voucher_id WHERE id = p_booking_id;

  PERFORM check_seller_balance_notify('vehicle', v.id);

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
  VALUES (b.portal_user_id, 'ride_booking_confirmed', 'Booking confirmed',
    'Your seat booking for ' || ctx.origin || ' → ' || ctx.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' has been confirmed.', '/accounts', b.tenant_id);

  RETURN jsonb_build_object('amount', b.total_amount_pkr, 'commission', v_commission_amount);
END;
$$;

REVOKE ALL ON FUNCTION post_ride_booking_commission(uuid) FROM PUBLIC, anon, authenticated;

-- confirm_ride_booking: unchanged behavior, now calls the shared helper
-- for its per_order branch instead of duplicating the logic.
CREATE OR REPLACE FUNCTION public.confirm_ride_booking(p_booking_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  b ride_bookings%ROWTYPE; ctx RECORD; v vehicles%ROWTYPE;
  v_cash_account uuid; v_vehicle_account uuid;
  v_gross_voucher_id uuid; v_gross_voucher_no varchar;
  v_is_keeper boolean;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id AND tenant_id = my_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found' USING ERRCODE = 'P0001'; END IF;
  IF b.status <> 'announced' THEN RAISE EXCEPTION 'This booking is not awaiting confirmation.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO ctx FROM ride_booking_context(p_booking_id);
  SELECT * INTO v FROM vehicles WHERE id = ctx.vehicle_id;

  v_is_keeper := v.portal_user_id IS NOT NULL AND v.portal_user_id = current_portal_user_id() AND v.commission_mode = 'per_order';
  IF NOT (COALESCE(current_admin_permission('post_transactions'), false) OR v_is_keeper) THEN
    RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001';
  END IF;

  IF v.commission_mode = 'per_order' THEN
    RETURN post_ride_booking_commission(p_booking_id);
  END IF;

  -- monthly_lumpsum: unchanged from 389/393.
  IF NOT COALESCE(current_admin_permission('post_transactions'), false) THEN
    RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001';
  END IF;
  v_vehicle_account := ensure_vehicle_account(v.id);
  SELECT id INTO v_cash_account FROM accounts WHERE system = 'marketplace'
    AND code = (CASE WHEN b.announced_method = 'cash' THEN 'MKT-1001' ELSE 'MKT-1002' END) AND tenant_id = b.tenant_id;

  INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
  VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
    ctx.origin || ' → ' || ctx.destination || ' — ' || b.seats || ' seat(s), ' || to_char(b.travel_date, 'DD Mon YYYY') || ' · paid via portal, confirmed',
    b.announced_amount_pkr, v_vehicle_account, v_cash_account, v.owner_name)
  RETURNING id, voucher_no INTO v_gross_voucher_id, v_gross_voucher_no;

  UPDATE ride_bookings SET status = 'confirmed', confirmed_at = now(), confirmed_by = current_admin_user_id(),
    gross_voucher_id = v_gross_voucher_id WHERE id = p_booking_id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
  VALUES (b.portal_user_id, 'ride_booking_confirmed', 'Booking confirmed',
    'Your seat booking for ' || ctx.origin || ' → ' || ctx.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' has been confirmed.', '/accounts', b.tenant_id);

  RETURN jsonb_build_object('voucher_no', v_gross_voucher_no, 'amount', b.announced_amount_pkr);
END;
$function$;

-- board_ride_bookings: now closes the leak by posting commission (via the
-- shared helper) the moment an 'announced' per_order booking is boarded,
-- instead of leaving it to rely on someone separately confirming later.
CREATE OR REPLACE FUNCTION public.board_ride_bookings(p_booking_ids uuid[], p_luggage_note character varying DEFAULT NULL::character varying)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_id uuid; b ride_bookings%ROWTYPE; v_owner_ok boolean;
BEGIN
  FOREACH v_id IN ARRAY p_booking_ids LOOP
    SELECT * INTO b FROM ride_bookings WHERE id = v_id FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;
    IF b.status NOT IN ('announced', 'confirmed') OR b.boarded_at IS NOT NULL THEN CONTINUE; END IF;

    IF b.route_id IS NOT NULL THEN
      v_owner_ok := is_route_operator(b.route_id);
    ELSE
      SELECT EXISTS (SELECT 1 FROM adda_queue_entries e JOIN vehicles v ON v.id = e.vehicle_id WHERE e.id = b.adda_queue_entry_id AND v.portal_user_id = current_portal_user_id()) INTO v_owner_ok;
    END IF;
    IF NOT v_owner_ok THEN RAISE EXCEPTION 'You do not manage this booking''s vehicle.' USING ERRCODE = 'P0001'; END IF;

    IF b.status = 'announced' THEN
      PERFORM post_ride_booking_commission(v_id);
    END IF;

    UPDATE ride_bookings SET boarded_at = now(), luggage_note = COALESCE(nullif(trim(coalesce(p_luggage_note, '')), ''), luggage_note) WHERE id = v_id;
    DELETE FROM ride_booking_catch_locations WHERE ride_booking_id = v_id;
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (b.portal_user_id, 'rider_boarded', 'You''re on board', 'The driver has marked you as boarded.',
      CASE WHEN b.route_id IS NOT NULL THEN '/portal/marketplace/route/' || b.route_id ELSE '/portal/marketplace/buses' END);
  END LOOP;
END;
$function$;

-- Security fix, found 2026-12-22 (go-live precondition check on 1105-1121):
-- migration 1126 (applied earlier today) replaced sweep_due_shadi_advances()
-- -- which 1110 had locked down to `authenticated` only -- with a new
-- one-parameter overload (p_system_run boolean). A fresh CREATE FUNCTION
-- grants PUBLIC execute by default, and 1126 never re-added the
-- REVOKE/GRANT for the new signature -- confirmed live: anon and public
-- both had EXECUTE on it. Worse than a lost grant: p_system_run is a
-- plain, client-suppliable boolean with nothing tying it to cron's actual
-- execution context, so ANY caller -- authenticated or not -- could call
-- sweep_due_shadi_advances(p_system_run := true) directly and release
-- every village's due wedding advances in one call, completely bypassing
-- the per-tenant scoping 1126 was written to add.
--
-- Fix: remove the trust decision from the argument entirely, following
-- 1113's own established convention (cron jobs run as postgres, which
-- bypasses grants as superuser, so a cron-only function needs no
-- client-facing grant at all). Rename the real implementation to a fully
-- private helper with no grants to any client role; expose two distinct,
-- fixed-arity entry points instead of one overloaded name (two overloads
-- of the same name already caused a live "not unique" error this same
-- session -- see 1126 -- so this avoids ever recreating that ambiguity):
-- a zero-arg sweep_due_shadi_advances(), granted to authenticated only,
-- hardcoding the scoped (p_system_run = false) behavior the wedding pages
-- already call with no arguments; and a zero-arg
-- run_shadi_advance_sweep_system(), granted to nobody (only
-- postgres/superuser -- i.e. only the cron job -- can call it),
-- hardcoding the full (p_system_run = true) release.

ALTER FUNCTION sweep_due_shadi_advances(boolean) RENAME TO sweep_due_shadi_advances_impl;
REVOKE ALL ON FUNCTION sweep_due_shadi_advances_impl(boolean) FROM PUBLIC, anon, authenticated;

CREATE FUNCTION sweep_due_shadi_advances() RETURNS integer
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT sweep_due_shadi_advances_impl(false);
$$;
REVOKE ALL ON FUNCTION sweep_due_shadi_advances() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION sweep_due_shadi_advances() TO authenticated;

CREATE FUNCTION run_shadi_advance_sweep_system() RETURNS integer
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT sweep_due_shadi_advances_impl(true);
$$;
REVOKE ALL ON FUNCTION run_shadi_advance_sweep_system() FROM PUBLIC, anon, authenticated;

SELECT cron.unschedule('shadi-advance-sweep-run');
SELECT cron.schedule('shadi-advance-sweep-run', '20 4 * * *', $$SELECT run_shadi_advance_sweep_system()$$);
