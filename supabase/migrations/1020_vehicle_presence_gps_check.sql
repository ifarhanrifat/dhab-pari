-- Migration 1020: flag (not block) a city presence check-in against
-- real GPS, 2026-12-09.
--
-- Real ask: "how the system knows that some bikes or vehicles are in
-- Chakwal or out of station, how authenticated it would be, can we
-- make it better?" -- traced the real mechanism: vehicle_check_in_city
-- (421) is, by its own migration comment, "an explicit driver check-in,
-- not GPS-derived" -- a driver just taps a city, nothing cross-checks
-- it against reality. The only gate is vehicle_trust_score, which a
-- brand-new driver clears on day one (starts at 50/100, floor is 15).
--
-- This app already has real, live GPS per vehicle (vehicles.current_lat/
-- current_lng, kept fresh whenever a vehicle is online -- the same data
-- ride-dispatch matching already relies on) and a proven, already-used
-- pattern for grabbing one fresh fix at the moment of an action
-- (toggleOnline's own getCurrentPositionOnce(), "never block the actual
-- toggle on it" -- same philosophy applied here: this flags, it never
-- blocks a check-in, since a denied/stale GPS fix is common and
-- shouldn't stop a driver from working).
ALTER TABLE vehicle_city_presence ADD COLUMN IF NOT EXISTS gps_check varchar
  CHECK (gps_check IS NULL OR gps_check IN ('verified', 'mismatch', 'no_gps'));

DROP FUNCTION IF EXISTS vehicle_check_in_city(uuid, uuid, timestamptz);
CREATE FUNCTION vehicle_check_in_city(
  p_vehicle_id uuid, p_city_id uuid, p_expected_return_at timestamptz DEFAULT NULL,
  p_lat numeric DEFAULT NULL, p_lng numeric DEFAULT NULL
) RETURNS uuid AS $$
DECLARE
  v vehicles%ROWTYPE; ci cities%ROWTYPE; v_is_admin boolean := COALESCE(current_admin_permission('manage_parties'), false);
  v_id uuid; v_check_lat numeric; v_check_lng numeric; v_gps_check varchar; v_distance_km numeric;
BEGIN
  SELECT * INTO v FROM vehicles WHERE id = p_vehicle_id AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'This vehicle is not available.' USING ERRCODE = 'P0001'; END IF;
  IF NOT (v_is_admin OR v.portal_user_id = current_portal_user_id()) THEN
    RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO ci FROM cities WHERE id = p_city_id AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'That city is not available.' USING ERRCODE = 'P0001'; END IF;

  -- Prefer a fresh fix taken right now (passed in by the caller); fall
  -- back to the vehicle's own last-known position, but only if it's
  -- recent enough to mean anything about "right now."
  v_check_lat := p_lat; v_check_lng := p_lng;
  IF v_check_lat IS NULL AND v.current_location_updated_at > now() - interval '6 hours' THEN
    v_check_lat := v.current_lat; v_check_lng := v.current_lng;
  END IF;

  IF v_check_lat IS NULL OR ci.lat IS NULL THEN
    v_gps_check := 'no_gps';
  ELSE
    v_distance_km := haversine_km(v_check_lat, v_check_lng, ci.lat, ci.lng);
    -- A city's own lat/lng is roughly its centre, not a precise point --
    -- 25km comfortably covers a real city's own sprawl without being so
    -- loose it stops meaning anything.
    v_gps_check := CASE WHEN v_distance_km <= 25 THEN 'verified' ELSE 'mismatch' END;
  END IF;

  UPDATE vehicle_city_presence SET is_active = false, checked_out_at = now()
    WHERE vehicle_id = p_vehicle_id AND is_active;

  INSERT INTO vehicle_city_presence (vehicle_id, city_id, expected_return_at, gps_check)
  VALUES (p_vehicle_id, p_city_id, p_expected_return_at, v_gps_check)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION vehicle_check_in_city(uuid, uuid, timestamptz, numeric, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION vehicle_check_in_city(uuid, uuid, timestamptz, numeric, numeric) TO authenticated;

-- Surfaced wherever a city's present-vehicle list is read (dispatch
-- broadcast, city-fetch rider list) so a GPS-backed check-in and a
-- purely self-declared one are no longer indistinguishable.
DROP FUNCTION IF EXISTS vehicles_present_in_city(uuid);
CREATE FUNCTION vehicles_present_in_city(p_city_id uuid)
RETURNS TABLE(vehicle_id uuid, owner_name varchar, owner_mobile varchar, vehicle_type varchar, vehicle_number varchar, checked_in_at timestamptz, expected_return_at timestamptz, gps_check varchar) AS $$
  SELECT v.id, v.owner_name, v.owner_mobile, v.vehicle_type, v.vehicle_number, p.checked_in_at, p.expected_return_at, p.gps_check
  FROM vehicle_city_presence p
  JOIN vehicles v ON v.id = p.vehicle_id
  WHERE p.city_id = p_city_id AND p.is_active AND v.is_active AND v.delivers
  ORDER BY p.checked_in_at ASC;
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION vehicles_present_in_city(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION vehicles_present_in_city(uuid) TO authenticated;
