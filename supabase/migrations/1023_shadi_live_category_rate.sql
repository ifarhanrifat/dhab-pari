-- Real bug reported live: a vehicle's shadi_full_day_rate_pkr is a
-- one-time snapshot copied in at registration-approval time (491/493/
-- 519/593/833/834/837/838) -- it never updates again even when the
-- vehicle's own category's fare card (vehicle_categories.
-- shadi_full_day_rate_pkr, 834) changes afterward, or for any vehicle
-- approved before that category-card system existed at all. Confirmed
-- live: Kaka_Hadi's vehicle is category "Economy Car — AC" (card now
-- Rs 5500) but is stuck showing Rs 1000, its original approval-time
-- value from 2026-09-02 -- well before 834.
--
-- Fix, per the decision made: (1) one-time backfill every vehicle whose
-- stored rate no longer matches its own category's live card, and (2)
-- going forward, every place that reads or locks in a vehicle's shadi
-- rate prefers the live category card over the stored column -- the
-- stored column now only matters as a fallback for a vehicle with no
-- category_id at all (pre-833 data), consistent with 834's own "no
-- manual rates" rule. A request's OWN already-locked-in full_day_rate_
-- pkr (shadi_vehicle_requests, read by my_shadi_events/vehicle_shadi_
-- requests) is deliberately NOT touched here -- a price a driver already
-- responded to shouldn't move retroactively just because the category
-- card changed later; only the *listing* rate (what a NEW request would
-- lock in) goes live.

-- 1) One-time backfill.
UPDATE vehicles v SET shadi_full_day_rate_pkr = vc.shadi_full_day_rate_pkr
FROM vehicle_categories vc
WHERE v.category_id = vc.id AND vc.shadi_full_day_rate_pkr IS NOT NULL
  AND v.offers_shadi AND v.shadi_full_day_rate_pkr IS DISTINCT FROM vc.shadi_full_day_rate_pkr;

-- 2) Listing: live category rate first, vehicle's own stored value as fallback.
CREATE OR REPLACE FUNCTION shadi_bookable_vehicles() RETURNS jsonb AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', v.id, 'owner_name', v.owner_name, 'owner_mobile', v.owner_mobile, 'vehicle_type', v.vehicle_type, 'color', v.color, 'model', v.model, 'has_ac', v.has_ac,
    'shadi_vehicle_class', v.shadi_vehicle_class,
    'shadi_full_day_rate_pkr', COALESCE(vc.shadi_full_day_rate_pkr, v.shadi_full_day_rate_pkr),
    'cover_url', (SELECT m.url FROM vehicle_media m WHERE m.vehicle_id = v.id AND m.is_cover LIMIT 1),
    'avg_rating', (SELECT round(avg(r.stars)::numeric, 1) FROM ratings r WHERE r.target_party_type = 'vehicle' AND r.target_party_id = v.id),
    'shared_from_other_village', v.tenant_id <> my_tenant_id(),
    'owner_village_name', CASE WHEN v.tenant_id <> my_tenant_id() THEN (SELECT t.name FROM tenants t WHERE t.id = v.tenant_id) ELSE NULL END
  ) ORDER BY v.owner_name), '[]'::jsonb)
  FROM vehicles v LEFT JOIN vehicle_categories vc ON vc.id = v.category_id
  WHERE v.is_active AND v.offers_shadi AND COALESCE(vc.shadi_full_day_rate_pkr, v.shadi_full_day_rate_pkr) IS NOT NULL
    AND (v.tenant_id = my_tenant_id() OR EXISTS (
      SELECT 1 FROM marketplace_share_agreements sa
      WHERE sa.owner_tenant_id = v.tenant_id AND sa.target_tenant_id = my_tenant_id() AND sa.category = 'shadi' AND sa.is_active
    ));
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

-- 3) Request-creation points: lock in the same live-preferred rate.
CREATE OR REPLACE FUNCTION add_shadi_vehicle_request(p_event_id uuid, p_vehicle_id uuid) RETURNS uuid AS $$
DECLARE e shadi_events%ROWTYPE; v vehicles%ROWTYPE; v_rate numeric; v_request_id uuid;
BEGIN
  SELECT * INTO e FROM shadi_events WHERE id = p_event_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Event not found.' USING ERRCODE = 'P0001'; END IF;
  IF e.portal_user_id <> current_portal_user_id() THEN RAISE EXCEPTION 'This is not your booking.' USING ERRCODE = 'P0001'; END IF;
  IF e.status <> 'collecting' THEN RAISE EXCEPTION 'This booking is no longer collecting responses.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v FROM vehicles WHERE id = p_vehicle_id AND is_active AND offers_shadi;
  IF NOT FOUND THEN RAISE EXCEPTION 'This vehicle is not available for wedding booking.' USING ERRCODE = 'P0001'; END IF;
  SELECT COALESCE((SELECT vc.shadi_full_day_rate_pkr FROM vehicle_categories vc WHERE vc.id = v.category_id), v.shadi_full_day_rate_pkr) INTO v_rate;
  IF v_rate IS NULL THEN RAISE EXCEPTION 'This vehicle is not available for wedding booking.' USING ERRCODE = 'P0001'; END IF;
  IF v.portal_user_id = e.portal_user_id THEN RAISE EXCEPTION 'You cannot book your own vehicle.' USING ERRCODE = 'P0001'; END IF;
  IF EXISTS (SELECT 1 FROM shadi_vehicle_requests WHERE event_id = p_event_id AND vehicle_id = p_vehicle_id) THEN
    RAISE EXCEPTION 'This vehicle has already been asked for this event.' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO shadi_vehicle_requests (event_id, vehicle_id, full_day_rate_pkr) VALUES (p_event_id, p_vehicle_id, v_rate)
  RETURNING id INTO v_request_id;

  IF v.portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (v.portal_user_id, 'shadi_request_received', 'Wedding booking request',
      'For ' || to_char(e.event_date, 'DD Mon YYYY') || ' — Rs ' || round(v_rate) || ' full day', '/portal/my-vehicle/shadi');
  END IF;
  RETURN v_request_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION create_shadi_event(
  p_event_date date, p_venue_address text, p_distance_km decimal, p_notes text, p_vehicle_ids uuid[],
  p_venue_lat decimal DEFAULT NULL, p_venue_lng decimal DEFAULT NULL
) RETURNS uuid AS $$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_event_id uuid;
  v_vehicle_id uuid;
  v_request_id uuid;
  v vehicles%ROWTYPE;
  v_rate numeric;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  IF p_event_date IS NULL OR p_event_date < (now() AT TIME ZONE 'Asia/Karachi')::date THEN
    RAISE EXCEPTION 'Pick a wedding date that has not already passed.' USING ERRCODE = 'P0001';
  END IF;
  IF p_venue_address IS NULL OR trim(p_venue_address) = '' THEN RAISE EXCEPTION 'Enter the venue address.' USING ERRCODE = 'P0001'; END IF;
  IF p_distance_km IS NULL OR p_distance_km < 0 THEN RAISE EXCEPTION 'Enter the approximate distance.' USING ERRCODE = 'P0001'; END IF;
  IF p_vehicle_ids IS NULL OR array_length(p_vehicle_ids, 1) IS NULL OR array_length(p_vehicle_ids, 1) = 0 THEN
    RAISE EXCEPTION 'Select at least one vehicle.' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO shadi_events (portal_user_id, event_date, venue_address, venue_lat, venue_lng, distance_km, notes)
  VALUES (v_portal_user_id, p_event_date, trim(p_venue_address), p_venue_lat, p_venue_lng, p_distance_km, NULLIF(trim(p_notes), ''))
  RETURNING id INTO v_event_id;

  FOREACH v_vehicle_id IN ARRAY p_vehicle_ids LOOP
    SELECT * INTO v FROM vehicles WHERE id = v_vehicle_id AND is_active AND offers_shadi;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'One of the selected vehicles is no longer available for wedding booking.' USING ERRCODE = 'P0001';
    END IF;
    SELECT COALESCE((SELECT vc.shadi_full_day_rate_pkr FROM vehicle_categories vc WHERE vc.id = v.category_id), v.shadi_full_day_rate_pkr) INTO v_rate;
    IF v_rate IS NULL THEN
      RAISE EXCEPTION 'One of the selected vehicles is no longer available for wedding booking.' USING ERRCODE = 'P0001';
    END IF;
    IF v.portal_user_id = v_portal_user_id THEN RAISE EXCEPTION 'You cannot book your own vehicle.' USING ERRCODE = 'P0001'; END IF;

    INSERT INTO shadi_vehicle_requests (event_id, vehicle_id, full_day_rate_pkr) VALUES (v_event_id, v_vehicle_id, v_rate)
    RETURNING id INTO v_request_id;
    PERFORM ensure_booking_thread('shadi_vehicle_request', v_request_id, v_vehicle_id, v_portal_user_id, trim(coalesce(v.model, v.vehicle_type)) || ' — ' || to_char(p_event_date, 'DD Mon'));
  END LOOP;

  RETURN v_event_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION invite_shadi_replacement(p_event_id uuid, p_withdrawn_request_id uuid, p_vehicle_id uuid) RETURNS uuid AS $$
DECLARE e shadi_events%ROWTYPE; withdrawn shadi_vehicle_requests%ROWTYPE; v vehicles%ROWTYPE; v_rate numeric; v_request_id uuid;
BEGIN
  SELECT * INTO e FROM shadi_events WHERE id = p_event_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Event not found.' USING ERRCODE = 'P0001'; END IF;
  IF e.portal_user_id <> current_portal_user_id() THEN RAISE EXCEPTION 'This is not your booking.' USING ERRCODE = 'P0001'; END IF;
  IF e.status <> 'confirmed' THEN RAISE EXCEPTION 'This event is not confirmed yet.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO withdrawn FROM shadi_vehicle_requests WHERE id = p_withdrawn_request_id AND event_id = p_event_id;
  IF NOT FOUND OR withdrawn.status <> 'withdrawn' THEN RAISE EXCEPTION 'That vehicle slot is not open for replacement.' USING ERRCODE = 'P0001'; END IF;
  IF withdrawn.advance_share_pkr IS NULL THEN RAISE EXCEPTION 'This slot has no reserved advance to transfer.' USING ERRCODE = 'P0001'; END IF;
  IF EXISTS (SELECT 1 FROM shadi_vehicle_requests WHERE replaces_request_id = p_withdrawn_request_id AND status IN ('requested', 'accepted')) THEN
    RAISE EXCEPTION 'A replacement is already pending or accepted for this slot.' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v FROM vehicles WHERE id = p_vehicle_id AND is_active AND offers_shadi;
  IF NOT FOUND THEN RAISE EXCEPTION 'This vehicle is not available for wedding booking.' USING ERRCODE = 'P0001'; END IF;
  SELECT COALESCE((SELECT vc.shadi_full_day_rate_pkr FROM vehicle_categories vc WHERE vc.id = v.category_id), v.shadi_full_day_rate_pkr) INTO v_rate;
  IF v_rate IS NULL THEN RAISE EXCEPTION 'This vehicle is not available for wedding booking.' USING ERRCODE = 'P0001'; END IF;
  IF v.portal_user_id = e.portal_user_id THEN RAISE EXCEPTION 'You cannot book your own vehicle.' USING ERRCODE = 'P0001'; END IF;
  IF EXISTS (SELECT 1 FROM shadi_vehicle_requests WHERE event_id = p_event_id AND vehicle_id = p_vehicle_id AND status NOT IN ('declined', 'withdrawn', 'cancelled')) THEN
    RAISE EXCEPTION 'This vehicle already has a live request for this event.' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO shadi_vehicle_requests (event_id, vehicle_id, full_day_rate_pkr, replaces_request_id)
  VALUES (p_event_id, p_vehicle_id, v_rate, p_withdrawn_request_id)
  RETURNING id INTO v_request_id;

  IF v.portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (v.portal_user_id, 'shadi_request_received', 'Wedding booking request (replacing another vehicle)',
      'For ' || to_char(e.event_date, 'DD Mon YYYY') || ' — Rs ' || round(v_rate) || ' full day', '/portal/my-vehicle/shadi');
  END IF;
  RETURN v_request_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION replace_shadi_vehicle_request(p_old_request_id uuid, p_new_vehicle_id uuid) RETURNS uuid AS $$
DECLARE r shadi_vehicle_requests%ROWTYPE; e shadi_events%ROWTYPE; v vehicles%ROWTYPE; v_rate numeric; v_request_id uuid;
BEGIN
  SELECT * INTO r FROM shadi_vehicle_requests WHERE id = p_old_request_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO e FROM shadi_events WHERE id = r.event_id FOR UPDATE;
  IF e.portal_user_id <> current_portal_user_id() THEN RAISE EXCEPTION 'This is not your booking.' USING ERRCODE = 'P0001'; END IF;
  IF e.status <> 'collecting' THEN RAISE EXCEPTION 'This booking is no longer collecting responses.' USING ERRCODE = 'P0001'; END IF;
  IF r.status <> 'requested' THEN RAISE EXCEPTION 'This request has already been responded to.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v FROM vehicles WHERE id = p_new_vehicle_id AND is_active AND offers_shadi;
  IF NOT FOUND THEN RAISE EXCEPTION 'This vehicle is not available for wedding booking.' USING ERRCODE = 'P0001'; END IF;
  SELECT COALESCE((SELECT vc.shadi_full_day_rate_pkr FROM vehicle_categories vc WHERE vc.id = v.category_id), v.shadi_full_day_rate_pkr) INTO v_rate;
  IF v_rate IS NULL THEN RAISE EXCEPTION 'This vehicle is not available for wedding booking.' USING ERRCODE = 'P0001'; END IF;
  IF v.portal_user_id = e.portal_user_id THEN RAISE EXCEPTION 'You cannot book your own vehicle.' USING ERRCODE = 'P0001'; END IF;
  IF EXISTS (SELECT 1 FROM shadi_vehicle_requests WHERE event_id = e.id AND vehicle_id = p_new_vehicle_id AND id <> p_old_request_id) THEN
    RAISE EXCEPTION 'This vehicle has already been asked for this event.' USING ERRCODE = 'P0001';
  END IF;

  UPDATE shadi_vehicle_requests SET status = 'cancelled' WHERE id = p_old_request_id;

  INSERT INTO shadi_vehicle_requests (event_id, vehicle_id, full_day_rate_pkr) VALUES (e.id, p_new_vehicle_id, v_rate)
  RETURNING id INTO v_request_id;

  IF v.portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (v.portal_user_id, 'shadi_request_received', 'Wedding booking request',
      'For ' || to_char(e.event_date, 'DD Mon YYYY') || ' — Rs ' || round(v_rate) || ' full day', '/portal/my-vehicle/shadi');
  END IF;
  RETURN v_request_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
