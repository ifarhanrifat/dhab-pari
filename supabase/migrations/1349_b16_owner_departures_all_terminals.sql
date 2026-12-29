-- B16, Dec 29 fix order: owner bottom nav "روانگیاں" (Departures) opened
-- an empty page whose only content was a hint saying "this board shows
-- only one terminal's departures, pick a terminal to view the
-- schedule" with a button away to a different page -- a genuine dead
-- end for an owner/fleet_manager/accountant, who have no fixed
-- counter_id the way terminal_staff do. my_terminal_departures_board
-- (true-latest: 1141) only ever resolved the CALLER's own fixed
-- counter; this widens it so a caller with no fixed counter gets every
-- one of their fleet's departures by default, tagged with the full
-- list of the fleet's own terminals, plus an optional p_counter_id to
-- filter down to one -- the terminal filter B16 asks for. A
-- terminal_staff member's own fixed-counter scoping is completely
-- unchanged (p_counter_id is ignored for them, same as before).
DROP FUNCTION IF EXISTS public.my_terminal_departures_board(date);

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
      RETURN jsonb_build_object('counter_id', NULL, 'counter_city', NULL, 'counter_name', NULL, 'departures', '[]'::jsonb, 'counters', '[]'::jsonb, 'fixed_to_counter', false);
    END IF;
    IF p_counter_id IS NOT NULL AND EXISTS (SELECT 1 FROM fleet_counters WHERE id = p_counter_id AND fleet_id = v_fleet_id) THEN
      v_counter_id := p_counter_id;
    END IF;
  END IF;

  IF v_counter_id IS NOT NULL THEN
    SELECT city, name INTO v_counter_city, v_counter_name FROM fleet_counters WHERE id = v_counter_id;
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'city', city, 'name', name) ORDER BY city), '[]'::jsonb)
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

  RETURN jsonb_build_object('counter_id', v_counter_id, 'counter_city', v_counter_city, 'counter_name', v_counter_name, 'departures', v_departures, 'counters', v_counters, 'fixed_to_counter', v_fixed_to_counter);
END;
$function$;

REVOKE ALL ON FUNCTION public.my_terminal_departures_board(date, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_terminal_departures_board(date, uuid) TO authenticated;

-- Read-only check: run after applying (as an owner with no counter_id of their own).
-- select counter_id, counter_city, jsonb_array_length(departures) as n, jsonb_array_length(counters) as terminal_count, fixed_to_counter from my_terminal_departures_board();
