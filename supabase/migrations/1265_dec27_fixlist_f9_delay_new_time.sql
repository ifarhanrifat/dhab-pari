-- F9, delay-alert half: "delay alert with new time". Delay detection
-- and rider notification already exist in full (set_route_day_delay
-- for a manually-marked delay, auto_check_route_delay for a live-GPS
-- auto-detected one) -- both already say "running about N minutes
-- late" in English and Urdu with the same dedup-by-refreshing-the-
-- existing-unread-alert pattern. The only real gap is that neither
-- states the revised clock time, just the minute offset. Add it where
-- there's an actual scheduled time to offset from.
CREATE OR REPLACE FUNCTION public.set_route_day_delay(p_route_id uuid, p_travel_date date, p_direction character varying DEFAULT 'outbound'::character varying, p_delay_minutes integer DEFAULT NULL::integer, p_note character varying DEFAULT NULL::character varying)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_vehicle_id uuid; v_route vehicle_routes%ROWTYPE; v_was_delayed boolean;
  v_origin_ur varchar; v_destination_ur varchar;
  v_scheduled_time time; v_new_time_text text;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_administer_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'Only a fleet manager or the owner can mark a delay.' USING ERRCODE = 'P0001'; END IF;
  v_origin_ur := COALESCE(v_route.origin_ur, v_route.origin);
  v_destination_ur := COALESCE(v_route.destination_ur, v_route.destination);
  v_scheduled_time := CASE WHEN p_direction = 'return' THEN v_route.return_departure_time ELSE v_route.departure_time END;

  v_was_delayed := EXISTS (SELECT 1 FROM route_day_delays WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction);

  IF p_delay_minutes IS NULL OR p_delay_minutes <= 0 THEN
    DELETE FROM route_day_delays WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction;
    IF v_was_delayed THEN
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
      SELECT DISTINCT rb.portal_user_id, 'route_delay_cleared', 'Back on time', 'وقت پر واپس آ گئی',
        v_route.origin || ' → ' || v_route.destination || ' is running on time again.',
        v_origin_ur || ' سے ' || v_destination_ur || ' کا سفر دوبارہ وقت پر چل رہا ہے۔',
        '/portal/marketplace/route/' || p_route_id
      FROM ride_bookings rb WHERE rb.route_id = p_route_id AND rb.travel_date = p_travel_date AND rb.direction = p_direction
        AND rb.status IN ('announced', 'confirmed');
    END IF;
  ELSE
    v_new_time_text := CASE WHEN v_scheduled_time IS NOT NULL THEN to_char(v_scheduled_time + (p_delay_minutes || ' minutes')::interval, 'HH12:MI AM') ELSE NULL END;

    INSERT INTO route_day_delays (route_id, travel_date, direction, delay_minutes, note, marked_by, auto_detected)
    VALUES (p_route_id, p_travel_date, p_direction, p_delay_minutes, nullif(trim(coalesce(p_note, '')), ''), current_portal_user_id(), false)
    ON CONFLICT (route_id, travel_date, direction) DO UPDATE SET
      delay_minutes = p_delay_minutes, note = nullif(trim(coalesce(p_note, '')), ''), marked_by = current_portal_user_id(), marked_at = now(), auto_detected = false;

    -- Dedup: refresh an existing unread 'route_delayed' alert for this
    -- route/date/direction/rider instead of piling on a new one.
    WITH recipients AS (
      SELECT DISTINCT rb.portal_user_id FROM ride_bookings rb
      WHERE rb.route_id = p_route_id AND rb.travel_date = p_travel_date AND rb.direction = p_direction
        AND rb.status IN ('announced', 'confirmed')
    ),
    refreshed AS (
      UPDATE portal_notifications pn SET
        title = 'Running late', title_ur = 'تاخیر سے چل رہی ہے',
        body = v_route.origin || ' → ' || v_route.destination || ' is running about ' || p_delay_minutes || ' minutes late.'
          || COALESCE(' New expected time: ' || v_new_time_text || '.', '')
          || CASE WHEN p_note IS NOT NULL AND trim(p_note) != '' THEN ' ' || p_note ELSE '' END,
        body_ur = v_origin_ur || ' سے ' || v_destination_ur || ' کا سفر تقریباً ' || p_delay_minutes || ' منٹ تاخیر سے چل رہا ہے۔'
          || COALESCE(' نیا متوقع وقت: ' || v_new_time_text || '۔', '')
          || CASE WHEN p_note IS NOT NULL AND trim(p_note) != '' THEN ' ' || p_note ELSE '' END,
        is_read = false, created_at = now()
      FROM recipients r
      WHERE pn.portal_user_id = r.portal_user_id AND pn.event_type = 'route_delayed'
        AND pn.link = '/portal/marketplace/route/' || p_route_id AND pn.is_read = false
      RETURNING pn.portal_user_id
    )
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    SELECT r.portal_user_id, 'route_delayed', 'Running late', 'تاخیر سے چل رہی ہے',
      v_route.origin || ' → ' || v_route.destination || ' is running about ' || p_delay_minutes || ' minutes late.'
        || COALESCE(' New expected time: ' || v_new_time_text || '.', '')
        || CASE WHEN p_note IS NOT NULL AND trim(p_note) != '' THEN ' ' || p_note ELSE '' END,
      v_origin_ur || ' سے ' || v_destination_ur || ' کا سفر تقریباً ' || p_delay_minutes || ' منٹ تاخیر سے چل رہا ہے۔'
        || COALESCE(' نیا متوقع وقت: ' || v_new_time_text || '۔', '')
        || CASE WHEN p_note IS NOT NULL AND trim(p_note) != '' THEN ' ' || p_note ELSE '' END,
      '/portal/marketplace/route/' || p_route_id
    FROM recipients r
    WHERE r.portal_user_id NOT IN (SELECT portal_user_id FROM refreshed);
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.auto_check_route_delay(p_route_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_route vehicle_routes%ROWTYPE;
  v_run route_runs%ROWTYPE;
  v_existing route_day_delays%ROWTYPE;
  v_existing_found boolean;
  v_driver_portal_user_id uuid;
  v_driver_lat numeric; v_driver_lng numeric;
  v_elapsed_min numeric; v_actual_fraction numeric; v_expected_fraction numeric; v_behind_min numeric;
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_origin_ur varchar; v_destination_ur varchar;
  v_scheduled_time time; v_new_time_text text;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF v_route.route_duration_min IS NULL OR v_route.route_duration_min <= 0 THEN RETURN; END IF;
  v_origin_ur := COALESCE(v_route.origin_ur, v_route.origin);
  v_destination_ur := COALESCE(v_route.destination_ur, v_route.destination);

  SELECT * INTO v_run FROM route_runs WHERE route_id = p_route_id AND ended_at IS NULL ORDER BY started_at DESC LIMIT 1;
  IF v_run.id IS NULL THEN RETURN; END IF;
  v_scheduled_time := CASE WHEN v_run.direction = 'return' THEN v_route.return_departure_time ELSE v_route.departure_time END;

  SELECT * INTO v_existing FROM route_day_delays WHERE route_id = p_route_id AND travel_date = v_today AND direction = v_run.direction;
  v_existing_found := FOUND;
  IF v_existing_found AND NOT v_existing.auto_detected THEN RETURN; END IF;

  SELECT sh.driver_portal_user_id INTO v_driver_portal_user_id
    FROM route_run_driver_shifts sh WHERE sh.route_run_id = v_run.id AND sh.ended_at IS NULL LIMIT 1;
  IF v_driver_portal_user_id IS NULL THEN RETURN; END IF;

  SELECT rl.lat, rl.lng INTO v_driver_lat, v_driver_lng
    FROM route_live_locations rl WHERE rl.route_id = p_route_id AND rl.portal_user_id = v_driver_portal_user_id;
  IF v_driver_lat IS NULL THEN RETURN; END IF;

  SELECT fraction_remaining INTO v_actual_fraction FROM route_catch_feasibility(p_route_id, v_driver_lat, v_driver_lng);
  IF v_actual_fraction IS NULL THEN RETURN; END IF;

  v_elapsed_min := extract(epoch FROM (now() - v_run.started_at)) / 60;
  IF v_run.direction = 'return' THEN
    v_expected_fraction := least(1, greatest(0, v_elapsed_min / v_route.route_duration_min));
    v_behind_min := (v_expected_fraction - v_actual_fraction) * v_route.route_duration_min;
  ELSE
    v_expected_fraction := least(1, greatest(0, 1 - v_elapsed_min / v_route.route_duration_min));
    v_behind_min := (v_actual_fraction - v_expected_fraction) * v_route.route_duration_min;
  END IF;

  IF NOT v_existing_found THEN
    IF v_behind_min >= 10 THEN
      v_new_time_text := CASE WHEN v_scheduled_time IS NOT NULL THEN to_char(v_scheduled_time + (round(v_behind_min)::int || ' minutes')::interval, 'HH12:MI AM') ELSE NULL END;

      INSERT INTO route_day_delays (route_id, travel_date, direction, delay_minutes, note, marked_by, auto_detected)
      VALUES (p_route_id, v_today, v_run.direction, round(v_behind_min)::int, 'Estimated automatically from the vehicle''s live location.', v_driver_portal_user_id, true);

      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
      SELECT DISTINCT rb.portal_user_id, 'route_delayed', 'Running late', 'تاخیر سے چل رہی ہے',
        v_route.origin || ' → ' || v_route.destination || ' is running about ' || round(v_behind_min)::int || ' minutes late (estimated from its live location).'
          || COALESCE(' New expected time: ' || v_new_time_text || '.', ''),
        v_origin_ur || ' سے ' || v_destination_ur || ' کا سفر تقریباً ' || round(v_behind_min)::int || ' منٹ تاخیر سے چل رہا ہے (گاڑی کی لائیو لوکیشن سے تخمینہ)۔'
          || COALESCE(' نیا متوقع وقت: ' || v_new_time_text || '۔', ''),
        '/portal/marketplace/route/' || p_route_id
      FROM ride_bookings rb WHERE rb.route_id = p_route_id AND rb.travel_date = v_today AND rb.direction = v_run.direction
        AND rb.status IN ('announced', 'confirmed');
    END IF;
  ELSE
    IF v_behind_min <= 5 THEN
      DELETE FROM route_day_delays WHERE route_id = p_route_id AND travel_date = v_today AND direction = v_run.direction;
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
      SELECT DISTINCT rb.portal_user_id, 'route_delay_cleared', 'Back on time', 'وقت پر واپس آ گئی',
        v_route.origin || ' → ' || v_route.destination || ' is running on time again.',
        v_origin_ur || ' سے ' || v_destination_ur || ' کا سفر دوبارہ وقت پر چل رہا ہے۔',
        '/portal/marketplace/route/' || p_route_id
      FROM ride_bookings rb WHERE rb.route_id = p_route_id AND rb.travel_date = v_today AND rb.direction = v_run.direction
        AND rb.status IN ('announced', 'confirmed');
    ELSIF round(v_behind_min)::int != v_existing.delay_minutes THEN
      UPDATE route_day_delays SET delay_minutes = round(v_behind_min)::int WHERE route_id = p_route_id AND travel_date = v_today AND direction = v_run.direction;
    END IF;
  END IF;
END;
$function$;
