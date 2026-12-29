-- Round 5 retest, item E: the departures board's own terminal heading
-- ("Peshawar · GT Road Terminal") stayed English even on the Urdu
-- interface. fleet_counters.city_ur/name_ur have existed and been
-- populated since 1146/1244 (reused throughout this app elsewhere --
-- 1311, 1342, 1373 all read them) -- my_terminal_departures_board
-- (true-latest: 1349) just never selected them. Same signature, no
-- drop needed.
CREATE OR REPLACE FUNCTION public.my_terminal_departures_board(p_date date DEFAULT NULL::date, p_counter_id uuid DEFAULT NULL::uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_fleet_id uuid;
  v_counter_id uuid;
  v_counter_city varchar;
  v_counter_name varchar;
  v_counter_city_ur varchar;
  v_counter_name_ur varchar;
  v_fixed_to_counter boolean := false;
  v_today date := COALESCE(p_date, (now() AT TIME ZONE 'Asia/Karachi')::date);
  v_departures jsonb;
  v_counters jsonb;
BEGIN
  SELECT fs.fleet_id, fs.counter_id INTO v_fleet_id, v_counter_id
  FROM fleet_staff fs WHERE fs.portal_user_id = current_portal_user_id() AND fs.counter_id IS NOT NULL
  LIMIT 1;

  IF v_counter_id IS NOT NULL THEN
    v_fixed_to_counter := true;
  ELSE
    SELECT f.id INTO v_fleet_id FROM fleets f WHERE f.owning_portal_user_id = current_portal_user_id();
    IF v_fleet_id IS NULL THEN
      SELECT fs.fleet_id INTO v_fleet_id FROM fleet_staff fs WHERE fs.portal_user_id = current_portal_user_id() LIMIT 1;
    END IF;
    IF v_fleet_id IS NULL THEN
      RETURN jsonb_build_object('counter_id', NULL, 'counter_city', NULL, 'counter_name', NULL, 'counter_city_ur', NULL, 'counter_name_ur', NULL, 'departures', '[]'::jsonb, 'counters', '[]'::jsonb, 'fixed_to_counter', false);
    END IF;
    IF p_counter_id IS NOT NULL AND EXISTS (SELECT 1 FROM fleet_counters WHERE id = p_counter_id AND fleet_id = v_fleet_id) THEN
      v_counter_id := p_counter_id;
    END IF;
  END IF;

  IF v_counter_id IS NOT NULL THEN
    SELECT city, name, city_ur, name_ur INTO v_counter_city, v_counter_name, v_counter_city_ur, v_counter_name_ur FROM fleet_counters WHERE id = v_counter_id;
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'city', city, 'name', name, 'city_ur', city_ur, 'name_ur', name_ur) ORDER BY city), '[]'::jsonb)
  INTO v_counters FROM fleet_counters WHERE fleet_id = v_fleet_id;

  SELECT COALESCE(jsonb_agg(
    s || jsonb_build_object(
      'seats_booked_count', COALESCE(seatinfo.seats_booked, 0),
      'boarded_count', COALESCE(seatinfo.boarded, 0)
    )
    ORDER BY COALESCE(s->>'departure_time', s->>'return_departure_time', '')
  ), '[]'::jsonb) INTO v_departures
  FROM jsonb_array_elements(fleet_vehicle_schedule(v_fleet_id, v_today)) AS s
  LEFT JOIN LATERAL (
    SELECT
      COALESCE((SELECT SUM(seats) FROM ride_bookings WHERE route_id = (s->>'route_id')::uuid AND travel_date = v_today AND status = 'confirmed'), 0)
      + COALESCE((SELECT SUM(seats) FROM manual_ride_bookings WHERE route_id = (s->>'route_id')::uuid AND travel_date = v_today AND status = 'confirmed'), 0)
      AS seats_booked,
      COALESCE((SELECT COUNT(*) FROM ride_bookings WHERE route_id = (s->>'route_id')::uuid AND travel_date = v_today AND status = 'confirmed' AND boarded_at IS NOT NULL), 0)
      + COALESCE((SELECT COUNT(*) FROM manual_ride_bookings WHERE route_id = (s->>'route_id')::uuid AND travel_date = v_today AND status = 'confirmed' AND boarded_at IS NOT NULL), 0)
      AS boarded
  ) seatinfo ON true
  -- No v_counter_id at all (owner/manager/accountant with no filter chosen): every one of the fleet's departures, unfiltered.
  WHERE v_counter_id IS NULL
    OR lower(s->>'origin') = lower(v_counter_city) OR lower(s->>'destination') = lower(v_counter_city)
    OR EXISTS (SELECT 1 FROM route_stops rs WHERE rs.route_id = (s->>'route_id')::uuid AND rs.counter_id = v_counter_id);

  RETURN jsonb_build_object('counter_id', v_counter_id, 'counter_city', v_counter_city, 'counter_name', v_counter_name, 'counter_city_ur', v_counter_city_ur, 'counter_name_ur', v_counter_name_ur, 'departures', v_departures, 'counters', v_counters, 'fixed_to_counter', v_fixed_to_counter);
END;
$function$;

REVOKE ALL ON FUNCTION public.my_terminal_departures_board(date, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_terminal_departures_board(date, uuid) TO authenticated;

-- Read-only check: run after applying (as an owner/staff whose fleet has Urdu counter names set).
-- select counter_id, counter_city, counter_city_ur, counter_name, counter_name_ur from my_terminal_departures_board();
