-- Dec 24 review, Plan 3, item 3.4: "History of payment claims
-- (approved/declined, amount, method, decider, time)."
--
-- payment-approvals/page.tsx's own header comment already named this
-- gap directly: "There's no existing 'payment history with resolved
-- status' ledger RPC... a true approved/rejected history is a
-- follow-up RPC, not something this pass invents." Once a claim is
-- accepted/declined/confirmed/rejected, every trace of the decision
-- disappeared -- no record of who decided, when, or for how much.
--
-- fleet_audit_log already exists and already has a reader
-- (fleet_audit_log_recent, used by fleet/staff), but that one is
-- owner-only and mixes in unrelated staff actions -- a dedicated,
-- owner+accountant-gated RPC filtered to payment-claim actions is
-- cleaner than widening a log meant for HR-sensitive staff activity.
--
-- All four functions below keep their exact existing signature, so
-- this is CREATE OR REPLACE in place -- no DROP needed, verified via
-- pg_proc count = 1 each after applying.

CREATE OR REPLACE FUNCTION public.accept_ride_booking_seat(p_booking_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE b ride_bookings%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND OR b.route_id IS NULL THEN RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = b.route_id;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  IF b.announced_method IN ('bank', 'easypaisa', 'jazzcash') THEN
    IF NOT fleet_viewer_is_owner_or_accountant(v_vehicle.fleet_id) THEN
      RAISE EXCEPTION 'Only the fleet owner or accountant can approve a payment transfer.' USING ERRCODE = 'P0001';
    END IF;
  ELSIF NOT (is_route_owner(b.route_id) OR is_route_operator(b.route_id) OR can_manage_vehicle(v_route.vehicle_id)) THEN
    RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001';
  END IF;

  IF b.status != 'announced' THEN RAISE EXCEPTION 'This booking is not awaiting confirmation.' USING ERRCODE = 'P0001'; END IF;
  IF b.is_mid_route_catch AND b.catch_request_expires_at IS NOT NULL AND now() > b.catch_request_expires_at THEN
    RAISE EXCEPTION 'This catch request has expired.' USING ERRCODE = 'P0001';
  END IF;
  IF b.seat_accepted_at IS NOT NULL THEN RETURN; END IF;

  UPDATE ride_bookings SET seat_accepted_at = now(), payment_hold_expires_at = NULL WHERE id = p_booking_id;

  -- 3.4: only payment-transfer claims (not a driver's own cash
  -- approval) belong in the payment-claims history.
  IF b.announced_method IN ('bank', 'easypaisa', 'jazzcash') AND v_vehicle.fleet_id IS NOT NULL THEN
    PERFORM log_fleet_action(v_vehicle.fleet_id, 'payment_claim_approved', jsonb_build_object(
      'kind', 'ride_booking', 'amount_pkr', b.total_amount_pkr, 'method', b.announced_method,
      'route_label', v_route.origin || ' → ' || v_route.destination
    ));
  END IF;

  INSERT INTO route_participants (route_id, portal_user_id, is_active)
  VALUES (b.route_id, b.portal_user_id, true)
  ON CONFLICT (route_id, portal_user_id) DO UPDATE SET is_active = true;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (b.portal_user_id, 'ride_booking_seat_accepted',
    CASE WHEN b.announced_proof_url IS NOT NULL THEN 'Your payment was approved — seat confirmed' ELSE 'Your seat is confirmed' END,
    (CASE WHEN b.announced_proof_url IS NOT NULL THEN 'Your transfer was approved and y' ELSE 'Y' END) || 'our seat for ' || v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' is confirmed. You''re now in the ride group — live map, chat and boarding are open.',
    '/portal/marketplace/trips');
END;
$function$;

CREATE OR REPLACE FUNCTION public.decline_ride_booking_seat(p_booking_id uuid, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE b ride_bookings%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND OR b.route_id IS NULL THEN RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = b.route_id;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  IF b.announced_method IN ('bank', 'easypaisa', 'jazzcash') THEN
    IF NOT fleet_viewer_is_owner_or_accountant(v_vehicle.fleet_id) THEN
      RAISE EXCEPTION 'Only the fleet owner or accountant can reject a payment transfer.' USING ERRCODE = 'P0001';
    END IF;
  ELSIF NOT (is_route_owner(b.route_id) OR is_route_operator(b.route_id) OR can_manage_vehicle(v_route.vehicle_id)) THEN
    RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001';
  END IF;
  IF b.status != 'announced' THEN RAISE EXCEPTION 'This booking is not awaiting confirmation.' USING ERRCODE = 'P0001'; END IF;

  UPDATE ride_bookings SET status = 'rejected', rejected_reason = p_reason, payment_hold_expires_at = NULL WHERE id = p_booking_id;
  DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = p_booking_id;
  DELETE FROM ride_booking_catch_locations WHERE ride_booking_id = p_booking_id;

  IF b.announced_method IN ('bank', 'easypaisa', 'jazzcash') AND v_vehicle.fleet_id IS NOT NULL THEN
    PERFORM log_fleet_action(v_vehicle.fleet_id, 'payment_claim_rejected', jsonb_build_object(
      'kind', 'ride_booking', 'amount_pkr', b.total_amount_pkr, 'method', b.announced_method,
      'route_label', v_route.origin || ' → ' || v_route.destination, 'reason', p_reason
    ));
  END IF;

  IF b.announced_method IN ('bank', 'easypaisa', 'jazzcash') THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (b.portal_user_id, 'ride_booking_rejected', 'Your seat request could not be confirmed', 'آپ کی سیٹ کی درخواست کی تصدیق نہیں ہو سکی',
      'The owner or accountant could not confirm your transfer for ' || v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || '.' || COALESCE(' ' || p_reason, '') || ' If you already sent the money, contact the owner.',
      'مالک یا اکاؤنٹنٹ آپ کی رقم کی منتقلی ' || v_route.origin || ' → ' || v_route.destination || ' بتاریخ ' || to_char(b.travel_date, 'DD Mon YYYY') || ' کی تصدیق نہ کر سکے۔' || COALESCE(' ' || p_reason, '') || ' اگر رقم پہلے ہی بھیجی جا چکی ہے تو مالک سے رابطہ کریں۔',
      '/portal/marketplace/trips');
  ELSE
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (b.portal_user_id, 'ride_booking_rejected', 'Your seat request could not be confirmed', 'آپ کی سیٹ کی درخواست کی تصدیق نہیں ہو سکی',
      'The driver could not confirm your seat for ' || v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || '.' || COALESCE(' ' || p_reason, '') || ' Your payment was not taken through the app — settle directly with the driver if anything was already paid.',
      'ڈرائیور آپ کی سیٹ ' || v_route.origin || ' → ' || v_route.destination || ' بتاریخ ' || to_char(b.travel_date, 'DD Mon YYYY') || ' کی تصدیق نہ کر سکا۔' || COALESCE(' ' || p_reason, '') || ' آپ کی ادائیگی ایپ کے ذریعے نہیں لی گئی — اگر کچھ ادا کیا جا چکا ہے تو براہ راست ڈرائیور سے رابطہ کریں۔',
      '/portal/marketplace/trips');
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.confirm_monthly_subscription(p_subscription_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_sub route_subscriptions%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
  v_month int := extract(month FROM (now() AT TIME ZONE 'Asia/Karachi'))::int;
  v_year int := extract(year FROM (now() AT TIME ZONE 'Asia/Karachi'))::int;
  v_daily_share numeric; v_remaining_days date[]; v_deposit numeric; v_i int;
BEGIN
  SELECT * INTO v_sub FROM route_subscriptions WHERE id = p_subscription_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'You can only manage your own route''s riders.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = v_sub.route_id;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;
  IF NOT (is_route_owner(v_sub.route_id) OR fleet_viewer_is_owner_or_accountant(v_vehicle.fleet_id)) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can approve this.' USING ERRCODE = 'P0001';
  END IF;
  IF v_sub.status != 'pending' THEN RAISE EXCEPTION 'This application is not awaiting confirmation.' USING ERRCODE = 'P0001'; END IF;

  v_remaining_days := scheduled_days_remaining_in_month(v_sub.route_id);
  v_daily_share := round(v_sub.monthly_fee_pkr / scheduled_days_in_month(v_sub.route_id, v_month, v_year));
  v_deposit := v_daily_share * coalesce(array_length(v_remaining_days, 1), 0);

  UPDATE route_subscriptions SET status = 'active', payment_hold_expires_at = NULL WHERE id = p_subscription_id;

  IF v_remaining_days IS NOT NULL AND array_length(v_remaining_days, 1) > 0 THEN
    FOR v_i IN 1..array_length(v_remaining_days, 1) LOOP
      INSERT INTO route_run_attendance (route_id, subscription_id, run_date, present, marked_by)
      VALUES (v_sub.route_id, p_subscription_id, v_remaining_days[v_i], true, current_portal_user_id())
      ON CONFLICT (subscription_id, run_date) DO NOTHING;
    END LOOP;
  END IF;
  UPDATE route_subscription_charges SET amount_pkr = v_deposit
    WHERE subscription_id = p_subscription_id AND month = v_month AND year = v_year AND status = 'due';

  IF v_vehicle.fleet_id IS NOT NULL THEN
    PERFORM log_fleet_action(v_vehicle.fleet_id, 'payment_claim_approved', jsonb_build_object(
      'kind', 'monthly_subscription', 'amount_pkr', v_deposit, 'method', 'monthly_subscription',
      'route_label', v_route.origin || ' → ' || v_route.destination
    ));
  END IF;

  INSERT INTO route_participants (route_id, portal_user_id, is_active)
  VALUES (v_sub.route_id, v_sub.portal_user_id, true)
  ON CONFLICT (route_id, portal_user_id) DO UPDATE SET is_active = true;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (v_sub.portal_user_id, 'route_monthly_confirmed', 'Your monthly seat is confirmed',
    'The owner or accountant approved your monthly seat on ' || v_route.origin || ' → ' || v_route.destination || '. You''re now in the ride group — live map, chat and boarding are open. This advance is non-refundable once paid.',
    '/portal/marketplace/route/' || v_sub.route_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.reject_monthly_subscription(p_subscription_id uuid, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_sub route_subscriptions%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
BEGIN
  SELECT * INTO v_sub FROM route_subscriptions WHERE id = p_subscription_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'You can only manage your own route''s riders.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = v_sub.route_id;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;
  IF NOT (is_route_owner(v_sub.route_id) OR fleet_viewer_is_owner_or_accountant(v_vehicle.fleet_id)) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can reject this.' USING ERRCODE = 'P0001';
  END IF;
  IF v_sub.status != 'pending' THEN RAISE EXCEPTION 'This application is not awaiting confirmation.' USING ERRCODE = 'P0001'; END IF;

  UPDATE route_subscriptions SET status = 'cancelled', cancellation_reason = p_reason, payment_hold_expires_at = NULL WHERE id = p_subscription_id;
  DELETE FROM route_subscription_charges WHERE subscription_id = p_subscription_id AND status = 'due';

  IF v_vehicle.fleet_id IS NOT NULL THEN
    PERFORM log_fleet_action(v_vehicle.fleet_id, 'payment_claim_rejected', jsonb_build_object(
      'kind', 'monthly_subscription', 'amount_pkr', v_sub.monthly_fee_pkr, 'method', 'monthly_subscription',
      'route_label', v_route.origin || ' → ' || v_route.destination, 'reason', p_reason
    ));
  END IF;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (v_sub.portal_user_id, 'route_monthly_rejected', 'Your monthly seat application could not be confirmed',
    'The owner or accountant could not approve your monthly seat on ' || v_route.origin || ' → ' || v_route.destination || '.' || COALESCE(' ' || p_reason, '') || ' Your payment was not taken through the app — settle directly with the driver if anything was already paid.',
    '/portal/marketplace/route/' || v_sub.route_id);
END;
$function$;

-- New RPC: owner/accountant-gated, filtered to payment-claim decisions
-- only (not every staff action fleet_audit_log_recent would include).
CREATE OR REPLACE FUNCTION public.fleet_payment_claims_history(p_fleet_id uuid, p_limit integer DEFAULT 50)
 RETURNS TABLE(id uuid, decider_name varchar, action varchar, details jsonb, created_at timestamptz)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT l.id, pu.full_name, l.action, l.details, l.created_at
  FROM fleet_audit_log l
  LEFT JOIN portal_users pu ON pu.id = l.actor_portal_user_id
  WHERE l.fleet_id = p_fleet_id
    AND l.action IN ('payment_claim_approved', 'payment_claim_rejected')
    AND fleet_viewer_is_owner_or_accountant(p_fleet_id)
  ORDER BY l.created_at DESC
  LIMIT LEAST(p_limit, 200);
$function$;
REVOKE ALL ON FUNCTION public.fleet_payment_claims_history(uuid, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fleet_payment_claims_history(uuid, integer) TO authenticated;
