-- Real bug found live, confirmed by direct report: the booking form
-- asked for BOTH a real venue location pin (venueLoc, already required)
-- AND a separate manually-typed "Approximate Distance" number -- but
-- trg_shadi_request_travel (776) already prefers the real venue pin
-- over this number the moment a vehicle gets picked (fare_travel_quote
-- against that vehicle's own base location), and the pin has been a
-- required field the whole time. So the manual number never actually
-- affected the real price at all -- it was pure guesswork a villager
-- was forced to type for nothing, and worse, misleading: if their
-- guess didn't match the real distance, what they typed and what they
-- got charged could disagree with no explanation why.
--
-- Fix: p_distance_km is no longer taken from the client at all --
-- distance_km is now always computed server-side from the real venue
-- pin against the village's own home point (tenant_home_point, same
-- fallback fare_travel_quote itself already uses when no specific
-- vehicle is picked yet), using the identical haversine*1.3 road-
-- estimate formula fare_travel_between uses, for one consistent
-- "approximately how far" figure across the whole shadi feature. This
-- is a display/reference figure shown to the driver to judge the job
-- (the real charged price still comes from each specific vehicle's own
-- base location, computed separately by the existing trigger) -- never
-- the source of truth for price, same as before, just no longer also
-- asked of the villager pointlessly.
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
  v_distance_km decimal;
  h record;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  IF p_event_date IS NULL OR p_event_date < (now() AT TIME ZONE 'Asia/Karachi')::date THEN
    RAISE EXCEPTION 'Pick a wedding date that has not already passed.' USING ERRCODE = 'P0001';
  END IF;
  IF p_venue_address IS NULL OR trim(p_venue_address) = '' THEN RAISE EXCEPTION 'Enter the venue address.' USING ERRCODE = 'P0001'; END IF;
  IF p_venue_lat IS NULL OR p_venue_lng IS NULL THEN RAISE EXCEPTION 'Pick the venue location on the map.' USING ERRCODE = 'P0001'; END IF;
  IF p_vehicle_ids IS NULL OR array_length(p_vehicle_ids, 1) IS NULL OR array_length(p_vehicle_ids, 1) = 0 THEN
    RAISE EXCEPTION 'Select at least one vehicle.' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO h FROM tenant_home_point(COALESCE(my_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid));
  v_distance_km := round(haversine_km(h.lat, h.lng, p_venue_lat, p_venue_lng) * 1.3);

  INSERT INTO shadi_events (portal_user_id, event_date, venue_address, venue_lat, venue_lng, distance_km, notes)
  VALUES (v_portal_user_id, p_event_date, trim(p_venue_address), p_venue_lat, p_venue_lng, v_distance_km, NULLIF(trim(p_notes), ''))
  RETURNING id INTO v_event_id;

  FOREACH v_vehicle_id IN ARRAY p_vehicle_ids LOOP
    SELECT * INTO v FROM vehicles WHERE id = v_vehicle_id AND is_active AND offers_shadi;
    IF NOT FOUND OR v.shadi_full_day_rate_pkr IS NULL THEN
      RAISE EXCEPTION 'One of the selected vehicles is no longer available for wedding booking.' USING ERRCODE = 'P0001';
    END IF;
    IF v.portal_user_id = v_portal_user_id THEN RAISE EXCEPTION 'You cannot book your own vehicle.' USING ERRCODE = 'P0001'; END IF;

    INSERT INTO shadi_vehicle_requests (event_id, vehicle_id, full_day_rate_pkr) VALUES (v_event_id, v_vehicle_id, v.shadi_full_day_rate_pkr)
    RETURNING id INTO v_request_id;
    PERFORM ensure_booking_thread('shadi_vehicle_request', v_request_id, v_vehicle_id, v_portal_user_id, trim(coalesce(v.model, v.vehicle_type)) || ' — ' || to_char(p_event_date, 'DD Mon'));
  END LOOP;

  RETURN v_event_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
