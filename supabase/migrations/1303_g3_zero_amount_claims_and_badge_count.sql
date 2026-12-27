-- G3, Dec 27 fix order: transfer claims with ₨0 can be approved with
-- no warning, and the Payment Approvals sidebar badge counts resolved
-- claims, not just pending ones.
--
-- Part 1: accept_ride_booking_seat approved a bank/easypaisa/jazzcash
-- transfer claim unconditionally -- there was no check at all on
-- total_amount_pkr, so a ₨0 claim (a booking that was somehow created
-- with no fare, or had one zeroed out) went through exactly like a
-- real payment. A genuine ₨0 transfer claim should never be routine;
-- this adds an optional trailing p_reason so an owner/accountant can
-- still override it deliberately (e.g. a comped seat), but a bare
-- click on a ₨0 claim is now refused.
create or replace function public.accept_ride_booking_seat(p_booking_id uuid, p_reason text DEFAULT NULL::text)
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
    -- G3 fix: a transfer claim for ₨0 (or less) needs a deliberate
    -- reason, not a routine approve click.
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

-- Part 2: portal_sidebar_badges() bucketed every unread notification
-- linking to /portal/fleet/payment-approvals into that page's badge --
-- including notifications sent AFTER a claim was already resolved
-- (e.g. a "payment approved" confirmation that nobody happened to
-- open), so the count only ever grew. This page is a real work queue,
-- not an inbox; its badge should be "how many claims actually need my
-- action right now", computed the same way fleet_pending_payment_claims
-- already does, not an unread-notifications tally.
create or replace function public.portal_sidebar_badges()
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  v_user uuid;
  v_out jsonb;
  v_unread_chats int;
  v_pending_claims int;
BEGIN
  v_user := current_portal_user_id();
  IF v_user IS NULL THEN RETURN '{}'::jsonb; END IF;

  SELECT coalesce(jsonb_object_agg(page, n), '{}'::jsonb) INTO v_out
    FROM (
      SELECT CASE
          WHEN split_part(ltrim(link, '/'), '/', 2) IN ('fleet', 'marketplace') AND split_part(ltrim(link, '/'), '/', 3) <> ''
            THEN split_part(ltrim(link, '/'), '/', 2) || '/' || split_part(ltrim(link, '/'), '/', 3)
          ELSE split_part(ltrim(link, '/'), '/', 2)
        END AS page,
        count(*) AS n
        FROM portal_notifications
       WHERE portal_user_id = v_user AND is_read = false AND link LIKE '/portal/%'
       GROUP BY 1
    ) s;

  SELECT count(*) INTO v_unread_chats
    FROM mentor_messages m
    JOIN mentor_conversations c ON c.id = m.conversation_id
   WHERE m.sender_portal_user_id <> v_user
     AND (
       (c.student_portal_user_id = v_user AND m.created_at > c.student_last_read_at)
       OR (c.mentor_portal_user_id = v_user AND m.created_at > c.mentor_last_read_at)
     );

  -- G3 fix: real pending-claims count across every fleet this user is
  -- owner or accountant of, same two queues fleet_pending_payment_claims
  -- itself unions (ride_booking transfer claims, subscription charges).
  SELECT count(*) INTO v_pending_claims
    FROM (
      SELECT rb.id FROM ride_bookings rb
        JOIN vehicle_routes vr ON vr.id = rb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
       WHERE rb.status = 'announced' AND rb.announced_proof_url IS NOT NULL
         AND (
           EXISTS (SELECT 1 FROM fleets f WHERE f.id = v.fleet_id AND f.owning_portal_user_id = v_user)
           OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = v.fleet_id AND fs.portal_user_id = v_user AND fs.role = 'accountant')
         )
      UNION ALL
      SELECT s.id FROM route_subscriptions s
        JOIN vehicle_routes vr ON vr.id = s.route_id JOIN vehicles v ON v.id = vr.vehicle_id
        JOIN route_subscription_charges c ON c.subscription_id = s.id AND c.status = 'due'
       WHERE s.status = 'pending' AND c.proof_url IS NOT NULL
         AND (
           EXISTS (SELECT 1 FROM fleets f WHERE f.id = v.fleet_id AND f.owning_portal_user_id = v_user)
           OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = v.fleet_id AND fs.portal_user_id = v_user AND fs.role = 'accountant')
         )
    ) claims;

  IF v_pending_claims > 0 THEN
    v_out := v_out || jsonb_build_object('fleet/payment-approvals', v_pending_claims);
  ELSE
    v_out := v_out - 'fleet/payment-approvals';
  END IF;

  RETURN v_out || jsonb_build_object(
    'blood-donor', (
      SELECT count(*)
        FROM blood_request_contacts c
        JOIN blood_requests r ON r.id = c.request_id
        JOIN blood_donors d ON d.id = c.blood_donor_id
       WHERE d.portal_user_id = v_user
         AND c.response = 'pending'
         AND c.stood_down_at IS NULL
         AND r.status = 'open'
    ),
    'mentors', v_unread_chats
  );
END;
$function$;
