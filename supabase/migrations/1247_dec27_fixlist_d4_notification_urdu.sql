-- Dec 27 fix order, D4: these rider-facing notifications were
-- English-only (no title_ur/body_ur), unlike their siblings
-- (book_standalone_return_seat, cancel_ride_booking's ops-facing
-- branch) which already carry both. portal_notifications.title_ur/
-- body_ur already exist; dates stay English per standing convention.

create or replace function public.accept_ride_booking_seat(p_booking_id uuid)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  b ride_bookings%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
  v_commission_pct decimal; v_commission_amount decimal; v_commission_account uuid; v_commission_voucher_id uuid;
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
    PERFORM log_fleet_action(v_vehicle.fleet_id, 'payment_claim_approved', jsonb_build_object(
      'kind', 'ride_booking', 'amount_pkr', b.total_amount_pkr, 'method', b.announced_method,
      'route_label', v_route.origin || ' → ' || v_route.destination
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
    (CASE WHEN b.announced_proof_url IS NOT NULL THEN 'آپ کی ٹرانسفر منظور ہو گئی اور ' ELSE '' END) || to_char(b.travel_date, 'DD Mon YYYY') || ' کو ' || COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' کے لیے آپ کی نشست کنفرم ہو گئی ہے۔ اب آپ سفر گروپ میں ہیں — لائیو میپ، چیٹ اور بورڈنگ کھلے ہیں۔',
    '/portal/marketplace/trips');
END;
$function$;

create or replace function public.board_ride_bookings(p_booking_ids uuid[], p_luggage_note character varying DEFAULT NULL::character varying)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_id uuid; b ride_bookings%ROWTYPE; v_owner_ok boolean; v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
BEGIN
  FOREACH v_id IN ARRAY p_booking_ids LOOP
    SELECT * INTO b FROM ride_bookings WHERE id = v_id FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;
    IF b.status NOT IN ('announced', 'confirmed') OR b.boarded_at IS NOT NULL THEN CONTINUE; END IF;
    IF b.travel_date != v_today THEN CONTINUE; END IF;

    IF b.route_id IS NOT NULL THEN
      v_owner_ok := is_route_operator(b.route_id) OR is_terminal_incharge_or_admin(route_origin_counter_id(b.route_id));
    ELSE
      SELECT EXISTS (SELECT 1 FROM adda_queue_entries e JOIN vehicles v ON v.id = e.vehicle_id WHERE e.id = b.adda_queue_entry_id AND v.portal_user_id = current_portal_user_id()) INTO v_owner_ok;
    END IF;
    IF NOT v_owner_ok THEN RAISE EXCEPTION 'You do not manage this booking''s vehicle.' USING ERRCODE = 'P0001'; END IF;

    IF b.status = 'announced' THEN
      PERFORM post_ride_booking_commission(v_id);
    END IF;

    UPDATE ride_bookings SET boarded_at = now(), luggage_note = COALESCE(nullif(trim(coalesce(p_luggage_note, '')), ''), luggage_note) WHERE id = v_id;
    DELETE FROM ride_booking_catch_locations WHERE ride_booking_id = v_id;
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (b.portal_user_id, 'rider_boarded', 'You''re on board', 'آپ سوار ہو گئے ہیں', 'The driver has marked you as boarded.', 'ڈرائیور نے آپ کو سوار درج کر دیا ہے۔',
      CASE WHEN b.route_id IS NOT NULL THEN '/portal/marketplace/route/' || b.route_id ELSE '/portal/marketplace/buses' END);
  END LOOP;
END;
$function$;

create or replace function public.mark_rider_no_show(p_booking_id uuid, p_reason text DEFAULT NULL::text)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE b ride_bookings%ROWTYPE; v_owner_ok boolean;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  IF b.status NOT IN ('announced', 'confirmed') THEN RAISE EXCEPTION 'This booking is not active.' USING ERRCODE = 'P0001'; END IF;
  IF b.boarded_at IS NOT NULL THEN RAISE EXCEPTION 'This rider has already boarded.' USING ERRCODE = 'P0001'; END IF;

  IF b.route_id IS NOT NULL THEN
    v_owner_ok := is_route_owner(b.route_id) OR is_route_operator(b.route_id);
  ELSE
    SELECT EXISTS (SELECT 1 FROM adda_queue_entries e JOIN vehicles v ON v.id = e.vehicle_id WHERE e.id = b.adda_queue_entry_id AND v.portal_user_id = current_portal_user_id()) INTO v_owner_ok;
  END IF;
  IF NOT v_owner_ok THEN RAISE EXCEPTION 'You do not manage this booking''s vehicle.' USING ERRCODE = 'P0001'; END IF;

  UPDATE ride_bookings SET status = 'no_show', no_show_at = now(), rejected_reason = p_reason WHERE id = p_booking_id;
  DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = p_booking_id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
  VALUES (b.portal_user_id, 'ride_booking_no_show', 'Marked as a no-show', 'غیر حاضر درج کر دیا گیا',
    'The driver marked you absent for this ride and closed the booking.' || COALESCE(' ' || p_reason, ''),
    'ڈرائیور نے اس سفر کے لیے آپ کو غیر حاضر درج کر کے بکنگ بند کر دی ہے۔' || COALESCE(' ' || p_reason, ''),
    CASE WHEN b.route_id IS NOT NULL THEN '/portal/marketplace/route/' || b.route_id ELSE '/portal/marketplace' END);
END;
$function$;

create or replace function public.post_ride_booking_commission(p_booking_id uuid)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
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

  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
  VALUES (b.portal_user_id, 'ride_booking_confirmed', 'Booking confirmed', 'بکنگ کنفرم ہو گئی',
    'Your seat booking for ' || ctx.origin || ' → ' || ctx.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' has been confirmed.',
    to_char(b.travel_date, 'DD Mon YYYY') || ' کو ' || COALESCE(ctx.origin_ur, ctx.origin) || ' سے ' || COALESCE(ctx.destination_ur, ctx.destination) || ' کے لیے آپ کی نشست کی بکنگ کنفرم ہو گئی ہے۔',
    '/accounts', b.tenant_id);

  RETURN jsonb_build_object('amount', b.total_amount_pkr, 'commission', v_commission_amount);
END;
$function$;

create or replace function public.cancel_ride_booking(p_booking_id uuid, p_reason text)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  b ride_bookings%ROWTYPE; r vehicle_routes%ROWTYPE; v vehicles%ROWTYPE;
  v_portal_user_id uuid := current_portal_user_id();
  v_is_rider boolean; v_is_driver boolean; v_is_admin boolean; v_is_fleet_manager boolean;
  v_departure timestamptz;
  v_within_cutoff boolean;
  v_late boolean := false;
  v_is_ghost boolean := false;
  v_escalation_min numeric;
  v_reversal_id uuid; v_reversal_no varchar;
  v_refund_pct numeric := 100;
  v_hours_before numeric;
  v_has_tiers boolean;
  v_had_payment boolean;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found' USING ERRCODE = 'P0001'; END IF;
  IF b.status = 'cancelled' THEN RAISE EXCEPTION 'This booking is already cancelled.' USING ERRCODE = 'P0001'; END IF;
  IF b.status = 'rejected' THEN RAISE EXCEPTION 'This booking was already declined.' USING ERRCODE = 'P0001'; END IF;
  IF b.boarded_at IS NOT NULL THEN RAISE EXCEPTION 'This booking has already boarded and can''t be cancelled.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM vehicle_routes WHERE id = b.route_id;
  SELECT * INTO v FROM vehicles WHERE id = r.vehicle_id;

  v_had_payment := NOT (b.announced_method = 'pay_at_boarding' AND b.fare_collected_at IS NULL);

  v_is_rider := v_portal_user_id IS NOT NULL AND b.portal_user_id = v_portal_user_id;
  v_is_driver := v.portal_user_id IS NOT NULL AND v.portal_user_id = v_portal_user_id;
  v_is_admin := is_admin_of_vehicle_village(r.vehicle_id, 'post_transactions');
  v_is_fleet_manager := is_route_administrator(b.route_id) OR is_route_operator(b.route_id);
  IF NOT (v_is_rider OR v_is_driver OR v_is_admin OR v_is_fleet_manager) THEN
    RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001';
  END IF;

  IF b.route_id IS NOT NULL AND b.direction = 'outbound' THEN
    SELECT COALESCE(value::numeric, 45) INTO v_escalation_min FROM site_settings WHERE key = 'ghost_departure_escalation_minutes' LIMIT 1;
    SELECT true INTO v_is_ghost FROM route_day_delays
      WHERE route_id = b.route_id AND travel_date = b.travel_date AND direction = 'outbound'
        AND auto_detected AND pre_departure AND delay_minutes >= v_escalation_min
      LIMIT 1;
  END IF;

  IF v_is_rider AND NOT v_is_driver AND NOT v_is_admin AND NOT v_is_fleet_manager AND b.status = 'confirmed' AND NOT COALESCE(v_is_ghost, false) THEN
    v_departure := (b.travel_date + COALESCE(CASE WHEN b.direction = 'return' THEN r.return_departure_time ELSE r.departure_time END, '00:00'::time)) AT TIME ZONE 'Asia/Karachi';
    SELECT EXISTS(SELECT 1 FROM route_refund_tiers WHERE route_id = r.id) INTO v_has_tiers;
    IF v_has_tiers THEN
      v_hours_before := extract(epoch FROM (v_departure - now())) / 3600;
      v_refund_pct := COALESCE(
        (SELECT refund_pct FROM route_refund_tiers WHERE route_id = r.id AND min_hours_before_departure <= v_hours_before ORDER BY min_hours_before_departure DESC LIMIT 1),
        0
      );
      v_late := v_refund_pct < 100;
    ELSE
      v_within_cutoff := r.departure_time IS NOT NULL AND v_departure - now() < interval '2 hours';
      v_late := v_within_cutoff;
      v_refund_pct := CASE WHEN v_late THEN 0 ELSE 100 END;
    END IF;
  END IF;

  IF b.status = 'confirmed' AND v_refund_pct > 0 THEN
    IF b.commission_voucher_id IS NOT NULL THEN
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name, reverses_voucher_id, reversal_reason)
      SELECT system, voucher_type, (now() AT TIME ZONE 'Asia/Karachi')::date,
        (CASE WHEN v_refund_pct < 100 THEN round(v_refund_pct) || '% reversal of ' ELSE 'Reversal of ' END) || voucher_no || ' — ride booking cancelled: ' || COALESCE(trim(p_reason), 'no reason given'),
        round(amount_pkr * v_refund_pct / 100, 2), to_account_id, from_account_id, party_name, id,
        COALESCE(trim(p_reason), 'Ride booking cancelled') || CASE WHEN v_refund_pct < 100 THEN ' (' || round(v_refund_pct) || '% refund)' ELSE '' END
      FROM vouchers WHERE id = b.commission_voucher_id
      RETURNING id INTO v_reversal_id;
      IF v_refund_pct = 100 THEN
        UPDATE vouchers SET reversed_by_voucher_id = v_reversal_id WHERE id = b.commission_voucher_id;
      END IF;
    END IF;
    IF b.gross_voucher_id IS NOT NULL THEN
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name, reverses_voucher_id, reversal_reason)
      SELECT system, voucher_type, (now() AT TIME ZONE 'Asia/Karachi')::date,
        (CASE WHEN v_refund_pct < 100 THEN round(v_refund_pct) || '% reversal of ' ELSE 'Reversal of ' END) || voucher_no || ' — ride booking cancelled: ' || COALESCE(trim(p_reason), 'no reason given'),
        round(amount_pkr * v_refund_pct / 100, 2), to_account_id, from_account_id, party_name, id,
        COALESCE(trim(p_reason), 'Ride booking cancelled') || CASE WHEN v_refund_pct < 100 THEN ' (' || round(v_refund_pct) || '% refund)' ELSE '' END
      FROM vouchers WHERE id = b.gross_voucher_id
      RETURNING id INTO v_reversal_id;
      IF v_refund_pct = 100 THEN
        UPDATE vouchers SET reversed_by_voucher_id = v_reversal_id WHERE id = b.gross_voucher_id;
      END IF;
    END IF;
  END IF;

  UPDATE ride_bookings SET status = 'cancelled', cancelled_at = now(), cancelled_by_portal_user_id = v_portal_user_id,
    cancellation_reason = COALESCE(trim(p_reason), CASE WHEN v_is_ghost THEN 'Bus never departed' ELSE NULL END), is_late_cancellation = v_had_payment AND v_late,
    refund_pct = CASE WHEN b.status = 'confirmed' AND v_had_payment THEN v_refund_pct ELSE NULL END,
    refund_amount_pkr = CASE WHEN b.status = 'confirmed' AND v_had_payment THEN round(b.total_amount_pkr * v_refund_pct / 100, 2) ELSE NULL END
  WHERE id = p_booking_id;
  DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = p_booking_id;
  DELETE FROM ride_booking_catch_locations WHERE ride_booking_id = p_booking_id;

  IF v_is_rider AND NOT v_is_driver THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
    SELECT rec.portal_user_id, 'ride_booking_cancelled', 'A rider cancelled', 'ایک مسافر نے بکنگ منسوخ کر دی',
      'A seat booking for ' || r.origin || ' → ' || r.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' was cancelled'
        || (CASE WHEN NOT v_had_payment THEN ' (nothing had been paid — no refund).' WHEN v_is_ghost THEN ' (the route never departed).' WHEN v_late AND v_refund_pct = 0 THEN ' (late — no refund).' WHEN v_late THEN ' (late — ' || round(v_refund_pct) || '% refund).' ELSE '.' END),
      to_char(b.travel_date, 'DD Mon YYYY') || ' کو ' || COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کی ایک نشست کی بکنگ منسوخ کر دی گئی'
        || (CASE WHEN NOT v_had_payment THEN ' (کچھ ادا نہیں کیا گیا تھا — کوئی واپسی نہیں)۔' WHEN v_is_ghost THEN ' (سفر کبھی روانہ نہیں ہوا)۔' WHEN v_late AND v_refund_pct = 0 THEN ' (تاخیر سے — کوئی واپسی نہیں)۔' WHEN v_late THEN ' (تاخیر سے — ' || round(v_refund_pct) || '% واپسی)۔' ELSE '۔' END),
      '/portal/fleet/bookings?route=' || r.id, v.tenant_id
    FROM fleet_ops_recipients(r.id) rec;
  ELSE
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (b.portal_user_id, 'ride_booking_cancelled', 'Your booking was cancelled', 'آپ کی بکنگ منسوخ کر دی گئی',
      'Your seat booking for ' || r.origin || ' → ' || r.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' was cancelled.'
        || COALESCE(' ' || trim(p_reason), ''),
      to_char(b.travel_date, 'DD Mon YYYY') || ' کو ' || COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کے لیے آپ کی نشست کی بکنگ منسوخ کر دی گئی ہے۔'
        || COALESCE(' ' || trim(p_reason), ''),
      '/accounts');
  END IF;

  RETURN jsonb_build_object('status', 'cancelled', 'was_late', v_had_payment AND v_late, 'refund_pct', CASE WHEN v_had_payment THEN v_refund_pct ELSE NULL END, 'reversed', b.status = 'confirmed' AND v_refund_pct > 0 AND v_had_payment);
END;
$function$;
