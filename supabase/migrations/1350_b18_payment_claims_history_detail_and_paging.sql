-- Dec 29 fix order, B18: "Payment approvals history: ~40 identical
-- approved ₨3,500 rows with no passenger, booking code, seat or
-- travel date, no paging or filter, English times."
--
-- fleet_payment_claims_history (1176) reads off fleet_audit_log
-- entries that accept/decline_ride_booking_seat and confirm/reject_
-- monthly_subscription write via log_fleet_action -- the 'details'
-- jsonb genuinely never captured the passenger's name, ride_bookings.
-- ticket_no, seat count or travel_date at all, so there was nothing
-- for the frontend to render even if it tried. This adds all four to
-- the logged payload (ride_bookings already has ticket_no since
-- migration 948; route_subscriptions has no per-row seat/travel_date
-- concept, so only the subscriber's name is added there), and adds
-- p_offset to fleet_payment_claims_history for real "load more" paging
-- (p_limit alone just silently capped the list at 50 with no way to
-- see older rows).
--
-- accept_ride_booking_seat's true-latest body is migration 1303 (added
-- p_reason for the G3 zero-amount-claim guard; migration 1314 then
-- dropped the stale 1-arg overload -- so this keeps the 2-arg
-- signature, CREATE OR REPLACE in place, no DROP needed). decline_ride_
-- booking_seat / confirm_monthly_subscription / reject_monthly_
-- subscription are unchanged since 1176 and keep their exact existing
-- signatures too.

create or replace function public.accept_ride_booking_seat(p_booking_id uuid, p_reason text DEFAULT NULL::text)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  b ride_bookings%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
  v_commission_pct decimal; v_commission_amount decimal; v_commission_account uuid; v_commission_voucher_id uuid;
  v_passenger_name varchar;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND OR b.route_id IS NULL THEN RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = b.route_id;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  IF b.announced_method IN ('bank', 'easypaisa', 'jazzcash') THEN
    IF NOT fleet_viewer_is_owner_or_accountant(v_vehicle.fleet_id) THEN
      RAISE EXCEPTION 'Only the fleet owner or accountant can approve a payment transfer.' USING ERRCODE = 'P0001';
    END IF;
    IF COALESCE(b.total_amount_pkr, 0) <= 0 AND coalesce(trim(p_reason), '') = '' THEN
      RAISE EXCEPTION 'This claim is for ₨0 — enter a reason before approving it.' USING ERRCODE = 'P0001';
    END IF;
  ELSIF NOT (is_route_owner(b.route_id) OR is_route_operator(b.route_id) OR can_manage_vehicle(v_route.vehicle_id)) THEN
    RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001';
  END IF;

  IF b.status != 'announced' THEN RAISE EXCEPTION 'This booking is not awaiting confirmation.' USING ERRCODE = 'P0001'; END IF;
  IF b.is_mid_route_catch AND b.catch_request_expires_at IS NOT NULL AND now() > b.catch_request_expires_at THEN
    RAISE EXCEPTION 'This catch request has expired.' USING ERRCODE = 'P0001';
  END IF;
  IF b.seat_accepted_at IS NOT NULL THEN RETURN; END IF;

  IF v_vehicle.commission_mode = 'per_order' THEN
    v_commission_pct := vehicle_commission_pct(v_vehicle.vehicle_type, v_route.classification);
    v_commission_amount := round(b.total_amount_pkr * v_commission_pct / 100, 2);
    IF v_commission_amount > 0 THEN
      SELECT id INTO v_commission_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-4050' AND tenant_id = b.tenant_id;
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
      VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
        'Marketplace commission — ' || v_route.origin || ' → ' || v_route.destination || ' ride (paid directly to driver)', v_commission_amount, v_commission_account, ensure_vehicle_account(v_vehicle.id), v_vehicle.owner_name)
      RETURNING id INTO v_commission_voucher_id;
    END IF;
  END IF;

  UPDATE ride_bookings SET status = 'confirmed', confirmed_at = now(), seat_accepted_at = now(), payment_hold_expires_at = NULL,
    commission_voucher_id = v_commission_voucher_id WHERE id = p_booking_id;

  IF b.announced_method IN ('bank', 'easypaisa', 'jazzcash') AND v_vehicle.fleet_id IS NOT NULL THEN
    SELECT full_name INTO v_passenger_name FROM portal_users WHERE id = b.portal_user_id;
    PERFORM log_fleet_action(v_vehicle.fleet_id, 'payment_claim_approved', jsonb_build_object(
      'kind', 'ride_booking', 'amount_pkr', b.total_amount_pkr, 'method', b.announced_method,
      'route_label', v_route.origin || ' → ' || v_route.destination,
      'passenger_name', v_passenger_name, 'ticket_no', b.ticket_no, 'seats', b.seats, 'travel_date', b.travel_date
    ));
  END IF;

  INSERT INTO route_participants (route_id, portal_user_id, is_active)
  VALUES (b.route_id, b.portal_user_id, true)
  ON CONFLICT (route_id, portal_user_id) DO UPDATE SET is_active = true;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
  VALUES (b.portal_user_id, 'ride_booking_seat_accepted',
    CASE WHEN b.announced_proof_url IS NOT NULL THEN 'Your payment was approved — seat confirmed' ELSE 'Your seat is confirmed' END,
    CASE WHEN b.announced_proof_url IS NOT NULL THEN 'آپ کی ادائیگی منظور ہو گئی — نشست کنفرم ہو گئی' ELSE 'آپ کی نشست کنفرم ہو گئی' END,
    (CASE WHEN b.announced_proof_url IS NOT NULL THEN 'Your transfer was approved and y' ELSE 'Y' END) || 'our seat for ' || v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' is confirmed. You''re now in the ride group — live map, chat and boarding are open.',
    (CASE WHEN b.announced_proof_url IS NOT NULL THEN 'آپ کی منتقلی منظور ہو گئی اور آپ کی ' ELSE 'آپ کی ' END) || 'نشست ' || v_route.origin || ' → ' || v_route.destination || ' بتاریخ ' || to_char(b.travel_date, 'DD Mon YYYY') || ' کے لیے کنفرم ہو گئی ہے۔ اب آپ رائیڈ گروپ میں ہیں — لائیو میپ، چیٹ اور بورڈنگ کھلی ہے۔',
    '/portal/marketplace/trips');
END;
$function$;

create or replace function public.decline_ride_booking_seat(p_booking_id uuid, p_reason text DEFAULT NULL::text)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE b ride_bookings%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE; v_passenger_name varchar;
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
    SELECT full_name INTO v_passenger_name FROM portal_users WHERE id = b.portal_user_id;
    PERFORM log_fleet_action(v_vehicle.fleet_id, 'payment_claim_rejected', jsonb_build_object(
      'kind', 'ride_booking', 'amount_pkr', b.total_amount_pkr, 'method', b.announced_method,
      'route_label', v_route.origin || ' → ' || v_route.destination, 'reason', p_reason,
      'passenger_name', v_passenger_name, 'ticket_no', b.ticket_no, 'seats', b.seats, 'travel_date', b.travel_date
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

create or replace function public.confirm_monthly_subscription(p_subscription_id uuid)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  v_sub route_subscriptions%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
  v_month int := extract(month FROM (now() AT TIME ZONE 'Asia/Karachi'))::int;
  v_year int := extract(year FROM (now() AT TIME ZONE 'Asia/Karachi'))::int;
  v_daily_share numeric; v_remaining_days date[]; v_deposit numeric; v_i int; v_passenger_name varchar;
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
    SELECT full_name INTO v_passenger_name FROM portal_users WHERE id = v_sub.portal_user_id;
    PERFORM log_fleet_action(v_vehicle.fleet_id, 'payment_claim_approved', jsonb_build_object(
      'kind', 'monthly_subscription', 'amount_pkr', v_deposit, 'method', 'monthly_subscription',
      'route_label', v_route.origin || ' → ' || v_route.destination, 'passenger_name', v_passenger_name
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

create or replace function public.reject_monthly_subscription(p_subscription_id uuid, p_reason text DEFAULT NULL::text)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_sub route_subscriptions%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE; v_passenger_name varchar;
BEGIN
  SELECT * INTO v_sub FROM route_subscriptions WHERE id = p_subscription_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'You can only manage your own route''s riders.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = v_sub.route_id;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;
  IF NOT (is_route_owner(v_sub.route_id) OR fleet_viewer_is_owner_or_accountant(v_vehicle.fleet_id)) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can reject this.' USING ERRCODE = 'P0001';
  END IF;
  IF v_sub.status != 'pending' THEN RAISE EXCEPTION 'This application is not awaiting confirmation.' USING ERRCODE = 'P0001'; END IF;

  UPDATE route_subscriptions SET status = 'cancelled', cancellation_reason = p_reason WHERE id = p_subscription_id;
  DELETE FROM route_subscription_charges WHERE subscription_id = p_subscription_id AND status = 'due';

  IF v_vehicle.fleet_id IS NOT NULL THEN
    SELECT full_name INTO v_passenger_name FROM portal_users WHERE id = v_sub.portal_user_id;
    PERFORM log_fleet_action(v_vehicle.fleet_id, 'payment_claim_rejected', jsonb_build_object(
      'kind', 'monthly_subscription', 'amount_pkr', v_sub.monthly_fee_pkr, 'method', 'monthly_subscription',
      'route_label', v_route.origin || ' → ' || v_route.destination, 'reason', p_reason, 'passenger_name', v_passenger_name
    ));
  END IF;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (v_sub.portal_user_id, 'route_monthly_rejected', 'Your monthly seat application could not be confirmed',
    'The owner or accountant could not approve your monthly seat on ' || v_route.origin || ' → ' || v_route.destination || '.' || COALESCE(' ' || p_reason, '') || ' Your payment was not taken through the app — settle directly with the driver if anything was already paid.',
    '/portal/marketplace/route/' || v_sub.route_id);
END;
$function$;

-- p_offset added for real "load more" paging. This was wrong when
-- first written: adding a trailing parameter does NOT replace the old
-- signature in place -- confirmed live, applying left both the old
-- 2-arg (1176) and new 3-arg function coexisting as overloads
-- (pg_proc count = 2). Every call site already passes p_offset by
-- name, so it wasn't a live bug, but it's dead, ungoverned clutter --
-- drop the stale 2-arg overload explicitly, per the standing
-- "drop the old signature in the same migration" rule.
DROP FUNCTION IF EXISTS public.fleet_payment_claims_history(uuid, integer);
create or replace function public.fleet_payment_claims_history(p_fleet_id uuid, p_limit integer DEFAULT 50, p_offset integer DEFAULT 0)
 returns table(id uuid, decider_name varchar, action varchar, details jsonb, created_at timestamptz)
 language sql stable security definer set search_path to 'public'
as $function$
  SELECT l.id, pu.full_name, l.action, l.details, l.created_at
  FROM fleet_audit_log l
  LEFT JOIN portal_users pu ON pu.id = l.actor_portal_user_id
  WHERE l.fleet_id = p_fleet_id
    AND l.action IN ('payment_claim_approved', 'payment_claim_rejected')
    AND fleet_viewer_is_owner_or_accountant(p_fleet_id)
  ORDER BY l.created_at DESC
  LIMIT LEAST(p_limit, 200) OFFSET GREATEST(p_offset, 0);
$function$;
REVOKE ALL ON FUNCTION public.fleet_payment_claims_history(uuid, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fleet_payment_claims_history(uuid, integer, integer) TO authenticated;

-- Read-only check, once applied: confirm the new fields show up on a
-- freshly-decided claim (passenger_name/ticket_no/seats/travel_date
-- populated, not null) and that paging works (second page returns
-- different ids than the first).
-- select details->>'passenger_name', details->>'ticket_no', details->>'seats', details->>'travel_date'
--   from fleet_audit_log where action = 'payment_claim_approved' order by created_at desc limit 5;
