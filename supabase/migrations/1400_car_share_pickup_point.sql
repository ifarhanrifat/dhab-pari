-- Part A item 2 (car route-sharing fixes, Dec 30 order): the car
-- booking sheet needs a pickup point -- vehicle_trip_bookings had no
-- such field at all, so there was nothing to add it to.
--
-- Plain free-text, not a GPS pin: this is the rider telling the owner
-- a landmark/address in words ("Chowk X, near the petrol pump"), not
-- the precise live-location pickup pin ride_dispatch_requests already
-- has for the ride_dispatch sub-flow (pickup_lat/pickup_lng/
-- pickup_label, already surfaced by trip_booking_lifecycle_detail,
-- 830) -- a plain trip-share booking has no dispatch request at all,
-- so that map pin stays blank for the ordinary case this item is
-- about. Kept as its own separate field rather than overloading
-- pickup_label, since the two come from genuinely different sources
-- and a dispatch booking could in principle have both.
ALTER TABLE vehicle_trip_bookings ADD COLUMN IF NOT EXISTS pickup_point text;

-- book_trip_offer (true-latest: 816): adding p_pickup_point changes
-- the param count, so CREATE OR REPLACE alone would ADD a third
-- overload rather than replace -- confirmed live there are already
-- TWO: a legacy 2-arg (uuid,integer) that predates p_leg, never
-- dropped, plus the 3-arg one 816 actually uses. buses/page.tsx's own
-- comment on its book_trip_offer call already names the resulting
-- ambiguity ("PostgREST can't resolve a 2-key call between them,
-- PGRST203 -- this was already broken"). Dropping both legacy
-- signatures here leaves exactly one, fixing that pre-existing bug
-- as a side effect instead of adding a third candidate to it. No
-- PUBLIC/anon grant on either (confirmed live) -- re-applying the
-- same authenticated-only grant after the drop, per the standing
-- "DROP+CREATE resets grants to PUBLIC" rule. Rest of the body
-- copied verbatim from 816's own source.
DROP FUNCTION IF EXISTS public.book_trip_offer(uuid, integer);
DROP FUNCTION IF EXISTS public.book_trip_offer(uuid, integer, character varying);
CREATE FUNCTION public.book_trip_offer(p_trip_offer_id uuid, p_seats_requested integer, p_leg character varying DEFAULT 'oneway', p_pickup_point text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $function$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  o vehicle_trip_offers%ROWTYPE;
  v_owner_tenant_id uuid;
  v_fare_offer_id uuid;
  v_booking_id uuid;
  v_leg character varying;
  v_fare_per_seat numeric;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO o FROM vehicle_trip_offers WHERE id = p_trip_offer_id FOR UPDATE;
  IF NOT FOUND OR o.status <> 'open' THEN RAISE EXCEPTION 'This trip is no longer available.' USING ERRCODE = 'P0001'; END IF;

  SELECT tenant_id INTO v_owner_tenant_id FROM vehicles WHERE id = o.vehicle_id;
  IF v_owner_tenant_id != my_tenant_id() AND NOT has_share_agreement(v_owner_tenant_id, my_tenant_id(), 'trip_share') THEN
    RAISE EXCEPTION 'This trip is not shared with your village yet.' USING ERRCODE = 'P0001';
  END IF;

  IF p_seats_requested IS NULL OR p_seats_requested <= 0 OR p_seats_requested > o.seats_available THEN
    RAISE EXCEPTION 'Only % seat(s) available on this trip.', o.seats_available USING ERRCODE = 'P0001';
  END IF;

  v_leg := CASE WHEN o.trip_type = 'return' AND p_leg = 'return' THEN 'return' ELSE 'oneway' END;
  v_fare_per_seat := CASE WHEN o.trip_type = 'return' AND v_leg = 'oneway' THEN round(o.listed_fare_per_seat_pkr / 2) ELSE o.listed_fare_per_seat_pkr END;

  INSERT INTO vehicle_trip_fare_offers (trip_offer_id, portal_user_id, seats_requested, proposed_fare_per_seat_pkr, status, responded_at)
  VALUES (p_trip_offer_id, v_portal_user_id, p_seats_requested, v_fare_per_seat, 'accepted', now())
  RETURNING id INTO v_fare_offer_id;

  INSERT INTO vehicle_trip_bookings (trip_offer_id, fare_offer_id, vehicle_id, portal_user_id, seats, agreed_fare_per_seat_pkr, total_amount_pkr, leg, pickup_point)
  VALUES (o.id, v_fare_offer_id, o.vehicle_id, v_portal_user_id, p_seats_requested, v_fare_per_seat, p_seats_requested * v_fare_per_seat, v_leg, NULLIF(trim(COALESCE(p_pickup_point, '')), ''))
  RETURNING id INTO v_booking_id;

  UPDATE vehicle_trip_offers SET seats_available = o.seats_available - p_seats_requested,
    status = CASE WHEN o.seats_available - p_seats_requested <= 0 THEN 'closed' ELSE status END
    WHERE id = o.id;

  -- Part A item 3: owner notification rewritten to the Urdu wording
  -- the order itself specifies ("آپ کے X سے Y سفر پر N سیٹ بک ہو گئی"),
  -- plus its own English counterpart -- the old body had no Urdu at
  -- all (confirmed by reading 816's own source).
  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
  SELECT v.portal_user_id, 'trip_booked', 'Seat booked', 'نشست بک ہو گئی',
    p_seats_requested || ' seat(s) booked (' || v_leg || ') at ₨' || to_char(v_fare_per_seat, 'FM999,999,999') || '/seat for your ' || o.origin || ' → ' || o.destination || ' trip.',
    'آپ کے ' || COALESCE(o.origin_ur, o.origin) || ' سے ' || COALESCE(o.destination_ur, o.destination) || ' سفر پر ' || p_seats_requested || ' سیٹ بک ہو گئی۔',
    '/portal/my-vehicle/trips'
  FROM vehicles v WHERE v.id = o.vehicle_id AND v.portal_user_id IS NOT NULL;

  RETURN jsonb_build_object('booking_id', v_booking_id, 'leg', v_leg, 'fare_per_seat', v_fare_per_seat);
END;
$function$;
REVOKE ALL ON FUNCTION public.book_trip_offer(uuid, integer, character varying, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.book_trip_offer(uuid, integer, character varying, text) TO authenticated;

-- trip_booking_lifecycle_detail (true-latest: 830): adds pickup_point
-- to the returned jsonb, alongside (not replacing) the existing GPS
-- pickup_lat/pickup_lng/pickup_label fields -- same reasoning as above,
-- these are two different things that can both exist. Rest of the
-- body copied verbatim from 830's own source.
CREATE OR REPLACE FUNCTION trip_booking_lifecycle_detail(p_trip_booking_id uuid) RETURNS jsonb AS $$
DECLARE
  b vehicle_trip_bookings%ROWTYPE; o vehicle_trip_offers%ROWTYPE; v vehicles%ROWTYPE;
  v_portal_user_id uuid := current_portal_user_id();
  v_role varchar; v_pickup_lat decimal; v_pickup_lng decimal; v_pickup_label text; v_is_out_of_city boolean;
BEGIN
  SELECT * INTO b FROM vehicle_trip_bookings WHERE id = p_trip_booking_id;
  IF NOT FOUND THEN RETURN NULL; END IF;
  SELECT * INTO o FROM vehicle_trip_offers WHERE id = b.trip_offer_id;
  SELECT * INTO v FROM vehicles WHERE id = b.vehicle_id;

  IF b.portal_user_id = v_portal_user_id THEN v_role := 'rider';
  ELSIF v.portal_user_id = v_portal_user_id THEN v_role := 'driver';
  ELSE RETURN NULL;
  END IF;

  SELECT pickup_lat, pickup_lng, pickup_label, is_out_of_city INTO v_pickup_lat, v_pickup_lng, v_pickup_label, v_is_out_of_city
  FROM ride_dispatch_requests WHERE trip_offer_id = b.trip_offer_id;

  RETURN jsonb_build_object(
    'booking_id', b.id, 'role', v_role, 'status', b.status, 'trip_offer_id', b.trip_offer_id,
    'origin', o.origin, 'origin_ur', o.origin_ur, 'destination', o.destination, 'destination_ur', o.destination_ur,
    'pickup_lat', v_pickup_lat, 'pickup_lng', v_pickup_lng, 'pickup_label', v_pickup_label,
    'pickup_point', b.pickup_point,
    'dest_lat', o.dest_lat, 'dest_lng', o.dest_lng,
    'pin', CASE WHEN v_role = 'rider' THEN b.pin ELSE NULL END,
    'has_pin', b.pin IS NOT NULL,
    'vehicle_id', b.vehicle_id, 'rider_portal_user_id', b.portal_user_id,
    'total_amount_pkr', b.total_amount_pkr, 'is_out_of_city', COALESCE(v_is_out_of_city, false),
    'seats', b.seats, 'departure_time_estimate', o.departure_time_estimate,
    'vehicle_number', v.vehicle_number, 'owner_name', v.owner_name, 'owner_mobile', v.owner_mobile
  );
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;
