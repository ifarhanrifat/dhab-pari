-- Migration 1017: real chat between rider and driver on a City Purchase
-- order, 2026-12-09.
--
-- Real gap flagged live: "Rider and villager can't chat when the
-- purchase price is up or the same product is not available?" —
-- correct, confirmed in the code: the only channel was a phone call
-- link, and mark_city_purchase_purchased has zero gate against the
-- goods budget at all (the driver can enter any actual cost). This
-- existed before yesterday's fee-negotiation cleanup too -- that change
-- only touched the DELIVERY service fee, never the goods purchase price
-- vs budget, which was never covered by any chat/approval mechanism.
--
-- Rather than build a new chat system, this reuses the one already
-- built for exactly this shape of problem (migration 422/658): a
-- generic negotiation_threads/negotiation_messages pair, with a
-- ref_type/ref_id convention already wired to 4 other booking types via
-- ensure_booking_thread()/booking_thread_id(). Deliberately NOT using
-- the existing 'booking' kind those 4 reuse -- that kind's own UI
-- hides the propose-a-new-amount box on purpose ("flat committee-rate,
-- chat is for coordination, not price haggling" -- true for
-- hourly/equipment/rental/shadi, which have fixed rates). City Purchase
-- is the opposite case: the driver finding a different real price or a
-- substitute item at the shop IS exactly a price-haggling moment, so it
-- gets its own 'city_purchase' kind, which keeps the existing propose/
-- accept-offer UI (propose_negotiation_offer/accept_negotiation, no
-- changes needed there -- already generic over thread_id).
ALTER TABLE negotiation_threads DROP CONSTRAINT IF EXISTS negotiation_threads_kind_check;
ALTER TABLE negotiation_threads ADD CONSTRAINT negotiation_threads_kind_check CHECK (kind IN ('fetch', 'share', 'pro', 'booking', 'city_purchase'));
ALTER TABLE negotiation_threads DROP CONSTRAINT IF EXISTS negotiation_threads_ref_type_check;
ALTER TABLE negotiation_threads ADD CONSTRAINT negotiation_threads_ref_type_check CHECK (ref_type IS NULL OR ref_type IN ('hourly_booking', 'equipment_booking', 'rental_booking', 'shadi_vehicle_request', 'city_purchase_request'));

-- Same idempotent find-or-create shape as ensure_booking_thread (658),
-- kept as its own function rather than parameterizing that one, since
-- that name/kind is specifically 'booking' and this is deliberately a
-- different kind.
CREATE OR REPLACE FUNCTION ensure_city_purchase_thread(p_request_id uuid, p_vehicle_id uuid, p_initiator_portal_user_id uuid, p_item text) RETURNS uuid AS $$
DECLARE v_thread_id uuid;
BEGIN
  INSERT INTO negotiation_threads (kind, initiator_portal_user_id, vehicle_id, item, ref_type, ref_id)
  VALUES ('city_purchase', p_initiator_portal_user_id, p_vehicle_id, p_item, 'city_purchase_request', p_request_id)
  ON CONFLICT (ref_type, ref_id) WHERE ref_type IS NOT NULL DO NOTHING
  RETURNING id INTO v_thread_id;
  IF v_thread_id IS NULL THEN
    SELECT id INTO v_thread_id FROM negotiation_threads WHERE ref_type = 'city_purchase_request' AND ref_id = p_request_id;
  END IF;
  RETURN v_thread_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION ensure_city_purchase_thread(uuid, uuid, uuid, text) FROM PUBLIC, anon;

-- Create the thread the instant a driver is actually assigned — same
-- moment claim_shadi_slot (658) does it for weddings. Re-CREATEs
-- accept_city_purchase_request (same 2-arg signature from yesterday's
-- migration 1016, so no DROP needed) with one addition.
CREATE OR REPLACE FUNCTION accept_city_purchase_request(p_request_id uuid, p_vehicle_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  v vehicles%ROWTYPE; r city_purchase_requests%ROWTYPE; q jsonb; v_committed_tier varchar; v_hours numeric; v_deadline timestamptz;
BEGIN
  SELECT * INTO v FROM vehicles WHERE id = p_vehicle_id;
  IF NOT FOUND OR v.portal_user_id IS DISTINCT FROM current_portal_user_id() THEN
    RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001';
  END IF;
  IF v.per_km_pkr IS NULL THEN
    RAISE EXCEPTION 'Your per-km rate has not been set yet — ask the committee to set it before accepting jobs.' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO r FROM city_purchase_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request not found.' USING ERRCODE = 'P0001'; END IF;
  IF r.status <> 'ringing' THEN RAISE EXCEPTION 'This request is no longer open.' USING ERRCODE = 'P0001'; END IF;
  IF r.initiator_portal_user_id = current_portal_user_id() THEN
    RAISE EXCEPTION 'You cannot accept your own request.' USING ERRCODE = 'P0001';
  END IF;

  q := city_purchase_price(p_request_id, p_vehicle_id, NULL);

  v_committed_tier := vehicle_committed_urgency_tier(p_vehicle_id);
  IF v_committed_tier IS NOT NULL AND v_committed_tier <> r.urgency THEN
    RAISE EXCEPTION 'You are committed to % deliveries right now — finish those before accepting a different urgency tier.', v_committed_tier USING ERRCODE = 'P0001';
  END IF;

  UPDATE city_purchase_invitations SET status = 'accepted', responded_at = now()
    WHERE request_id = p_request_id AND vehicle_id = p_vehicle_id AND status = 'ringing';
  IF NOT FOUND THEN RAISE EXCEPTION 'You were not invited to this request, or someone else already accepted it.' USING ERRCODE = 'P0001'; END IF;
  UPDATE city_purchase_invitations SET status = 'expired', responded_at = now()
    WHERE request_id = p_request_id AND vehicle_id <> p_vehicle_id AND status = 'ringing';

  v_hours := city_purchase_deliver_hours(r.area, r.urgency);
  v_deadline := CASE WHEN v_hours IS NOT NULL THEN now() + make_interval(mins => (v_hours * 60)::int)
    ELSE ((GREATEST(COALESCE(r.scheduled_date, (now() AT TIME ZONE 'Asia/Karachi')::date), (now() AT TIME ZONE 'Asia/Karachi')::date) + time '23:59') AT TIME ZONE 'Asia/Karachi') END;

  UPDATE city_purchase_requests SET
    status = 'approved', accepted_vehicle_id = p_vehicle_id, trip_mode = q->>'trip_mode',
    distance_fare_pkr = (q->>'distance_fare_pkr')::numeric, detour_km = (q->>'detour_km')::numeric, detour_fuel_pkr = (q->>'detour_fuel_pkr')::numeric,
    addon_fee_pkr = (q->>'addon_fee_pkr')::numeric, total_fare_pkr = (q->>'total_fare_pkr')::numeric,
    approved_at = now(), driver_confirmed_at = now(), deliver_by = v_deadline
  WHERE id = p_request_id;

  -- Real gap, 2026-12-09: no channel existed at all for "the price is
  -- different" or "this item isn't available" once a driver is at the
  -- shop -- a phone call was the only option. Opens the chat thread
  -- the instant a driver is assigned, so it's there before either side
  -- needs it.
  PERFORM ensure_city_purchase_thread(p_request_id, p_vehicle_id, r.initiator_portal_user_id, r.item);

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (r.initiator_portal_user_id, 'city_purchase_accepted', 'Your city purchase request was accepted',
    v.owner_name || ' — Rs ' || round((q->>'total_fare_pkr')::numeric) || CASE WHEN q->>'trip_mode' = 'carry_back' THEN ' (one way)' ELSE ' (two way)' END,
    '/portal/marketplace/city-purchase/' || p_request_id);

  RETURN city_purchase_request_detail(p_request_id);
END;
$function$;
