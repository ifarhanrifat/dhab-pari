-- Real ask, 2026-12-10: shadi's fare policy said "beyond 250km, ask the
-- committee for a custom quote" -- investigated deeply and confirmed
-- there is no admin override anywhere in the codebase for this; past
-- max_distance_km, fare_too_far_error() simply refuses the booking,
-- full stop. The copy promised a path that doesn't exist.
--
-- Fix, per the decisions made: add a genuine second rate tier
-- (outstation_rate_per_km_pkr, higher than the intercity rate) so
-- distance past max_distance_km gets priced, not blocked -- the
-- committee never has to manually intervene. Generalized at the
-- fare_travel_between() level (every service that uses this shared
-- helper could have one), but only shadi's own service_fare_policies
-- rows get a real outstation rate set here -- hourly/rental/equipment
-- keep outstation_rate_per_km_pkr NULL, so fare_too_far_error() still
-- fires for them exactly as before. Nothing about their behavior
-- changes.
ALTER TABLE service_fare_policies ADD COLUMN IF NOT EXISTS outstation_rate_per_km_pkr decimal;

CREATE OR REPLACE FUNCTION fare_travel_between(
  p_service varchar, p_tenant_id uuid, p_from_lat numeric, p_from_lng numeric, p_to_lat numeric, p_to_lng numeric
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  pol service_fare_policies; v_road numeric; v_intercity_km numeric; v_outstation_km numeric; v_charge numeric;
  v_has_outstation_tier boolean;
BEGIN
  pol := fare_policy(p_tenant_id, p_service);
  v_has_outstation_tier := pol.outstation_rate_per_km_pkr IS NOT NULL;
  IF p_from_lat IS NULL OR p_from_lng IS NULL OR p_to_lat IS NULL OR p_to_lng IS NULL THEN
    RETURN jsonb_build_object('known', false, 'road_km', NULL, 'free_radius_km', pol.free_radius_km, 'travel_km', 0,
      'travel_rate_per_km_pkr', pol.travel_rate_per_km_pkr, 'outstation_rate_per_km_pkr', pol.outstation_rate_per_km_pkr,
      'travel_charge_pkr', 0, 'max_distance_km', pol.max_distance_km, 'too_far', false);
  END IF;
  v_road := round(haversine_km(p_from_lat, p_from_lng, p_to_lat, p_to_lng) * 1.3);

  -- Intercity leg: free_radius_km to max_distance_km (or to v_road, if
  -- there's no max_distance_km / the trip never reaches it).
  v_intercity_km := greatest(0, least(v_road, COALESCE(pol.max_distance_km, v_road)) - pol.free_radius_km);
  -- Outstation leg: whatever's left past max_distance_km -- zero unless
  -- the trip actually crosses that boundary.
  v_outstation_km := greatest(0, v_road - COALESCE(pol.max_distance_km, v_road));

  v_charge := round(v_intercity_km * 2 * pol.travel_rate_per_km_pkr)
    + round(v_outstation_km * 2 * COALESCE(pol.outstation_rate_per_km_pkr, pol.travel_rate_per_km_pkr));

  RETURN jsonb_build_object(
    'known', true, 'road_km', v_road, 'free_radius_km', pol.free_radius_km, 'travel_km', v_intercity_km + v_outstation_km,
    'intercity_km', v_intercity_km, 'outstation_km', v_outstation_km,
    'travel_rate_per_km_pkr', pol.travel_rate_per_km_pkr, 'outstation_rate_per_km_pkr', pol.outstation_rate_per_km_pkr,
    'travel_charge_pkr', v_charge, 'max_distance_km', pol.max_distance_km,
    -- Only still a hard block when there's no outstation tier to price
    -- the extra distance with -- exactly preserves hourly/rental/
    -- equipment's current behavior (no outstation rate set for them).
    'too_far', pol.max_distance_km IS NOT NULL AND v_road > pol.max_distance_km AND NOT v_has_outstation_tier
  );
END;
$$;

-- Real decision: 1.5x the intercity rate, the same multiplier this app
-- already uses elsewhere for "further/harder" distance pricing (rental's
-- own one-way-vs-return convention) -- not an arbitrary new number.
-- Applied proportionally per tenant's own existing rate, not a single
-- hardcoded figure, so a tenant with a different base rate still gets a
-- sensibly-scaled outstation rate.
UPDATE service_fare_policies SET outstation_rate_per_km_pkr = round(travel_rate_per_km_pkr * 1.5, 2)
WHERE service_key = 'shadi' AND outstation_rate_per_km_pkr IS NULL;

-- Real bug confirmed live: this class's real vehicle_kind is 'sedan'
-- (a real, recognizable car category -- Bolan van/Hiace van are named
-- the same honest way), but its display name told a booker "Decorated
-- car" instead -- every wedding car gets decorated for the day, that's
-- not a distinguishing vehicle type, and it left a booker with no way
-- to know what car they were actually getting.
UPDATE shadi_vehicle_classes SET name_en = 'Sedan car', name_ur = 'سیڈان کار' WHERE class_key = 'sedan';
