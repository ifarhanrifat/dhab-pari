-- Real finding while fixing shadi's outstation tier: this message
-- promised "ask the committee for a custom quote" for EVERY service
-- that hits this wall (hourly/rental/equipment, now that shadi has its
-- own real outstation rate and no longer calls this at all) -- but
-- there is no admin override anywhere in the codebase for any of them.
-- No false promise; just states the real limit.
CREATE OR REPLACE FUNCTION fare_too_far_error(p_road_km numeric, p_max_km numeric) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'This place is about % km away — this service only covers trips up to % km.',
    round(p_road_km), round(p_max_km) USING ERRCODE = 'P0001';
END;
$$;
