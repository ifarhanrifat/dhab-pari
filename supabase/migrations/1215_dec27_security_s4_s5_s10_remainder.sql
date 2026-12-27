-- Closes the S5 and S10 items flagged as deferred when batch 1 shipped
-- (S4's remainder was app-code only -- signup/whatsapp/email-change/
-- invite codes moved to verification_codes, see src/lib/verificationCodes.ts
-- and the routes that now import it).
--
-- S5 remainder: start_route_run, offboard_rider, reassign_ride_booking_to_route,
-- reschedule_ride_booking and fleet_notify_route_riders all gated on
-- is_route_owner or can_manage_vehicle directly -- both resolve true for
-- ANY fleet_staff row on the fleet, any role, not just the people actually
-- running this route (owner, fleet_manager, or the assigned/substitute
-- driver). record_fuel_entry, set_maintenance_order_status and
-- fleet_swap_rental_vehicle had the same can_manage_vehicle gate for a
-- single vehicle. respond_rental_booking/start_rental_trip's
-- already-assigned-vehicle branch used bare current_admin_permission
-- ('manage_parties') with no village scoping at all -- the same bug
-- class S2/S6 fixed elsewhere, found here while reviewing this family.
--
-- S10 remainder: route_departure_chalan and route_manual_bookings_today
-- show a full route manifest (every passenger's name/mobile/payment
-- method) to any fleet_staff, including a terminal_staff member posted
-- at a different, non-origin counter on the same route who has no
-- dispatch role in this specific departure. vehicle_search_bookings let
-- a terminal_staff search every counter's passengers on a vehicle, same
-- shape as fleet_search_bookings before its own S10 fix.

create or replace function public.is_vehicle_operator(p_vehicle_id uuid)
 returns boolean language sql stable security definer set search_path to 'public'
as $function$
  select exists (select 1 from vehicles v where v.id = p_vehicle_id and v.portal_user_id = current_portal_user_id())
    or exists (select 1 from vehicles v join fleets f on f.id = v.fleet_id where v.id = p_vehicle_id and f.owning_portal_user_id = current_portal_user_id())
    or exists (select 1 from vehicles v join fleet_staff fs on fs.fleet_id = v.fleet_id where v.id = p_vehicle_id and fs.portal_user_id = current_portal_user_id() and fs.role = 'fleet_manager');
$function$;

-- S5: start_route_run -- was is_route_owner only (= can_manage_vehicle,
-- any fleet_staff). Now owner/fleet_manager (is_route_administrator) or
-- the actual operating driver/co-driver/substitute (is_route_operator).
create or replace function public.start_route_run(p_route_id uuid, p_direction character varying DEFAULT 'outbound'::character varying)
 returns uuid language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  v_id uuid; v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE; v_portal_user_id uuid := current_portal_user_id();
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_todow int := extract(dow FROM (now() AT TIME ZONE 'Asia/Karachi'))::int;
  v_origin_counter_id uuid;
  v_minutes_to_departure numeric;
  v_stale_run route_runs%ROWTYPE;
  v_todays_check vehicle_inspections%ROWTYPE;
BEGIN
  IF NOT (is_route_administrator(p_route_id) OR is_route_operator(p_route_id)) THEN RAISE EXCEPTION 'You can only start your own route.' USING ERRCODE = 'P0001'; END IF;
  IF p_direction NOT IN ('outbound', 'return') THEN RAISE EXCEPTION 'Invalid direction.' USING ERRCODE = 'P0001'; END IF;

  IF EXISTS (SELECT 1 FROM route_day_delays WHERE route_id = p_route_id AND travel_date = v_today AND direction = p_direction AND not_run) THEN
    RAISE EXCEPTION 'This departure was marked as not run — ask the fleet manager or owner to clear it first.' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_stale_run FROM route_runs WHERE route_id = p_route_id AND ended_at IS NULL LIMIT 1;
  IF FOUND THEN
    IF EXTRACT(EPOCH FROM (now() - v_stale_run.started_at)) / 3600.0 > route_run_stale_cutoff_hours(p_route_id) THEN
      UPDATE route_run_driver_shifts SET ended_at = now() WHERE route_run_id = v_stale_run.id AND ended_at IS NULL;
      UPDATE route_runs SET ended_at = now() WHERE id = v_stale_run.id;
    ELSE
      RAISE EXCEPTION 'This route already has an active run — end it before starting another.' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;

  SELECT * INTO v_todays_check FROM vehicle_inspections
  WHERE vehicle_id = v_vehicle.id AND (created_at AT TIME ZONE 'Asia/Karachi')::date = v_today
  ORDER BY created_at DESC LIMIT 1;
  IF FOUND AND NOT (v_todays_check.tyres_ok AND v_todays_check.lights_ok AND v_todays_check.brakes_ok AND v_todays_check.mirrors_ok AND v_todays_check.documents_ok) THEN
    RAISE EXCEPTION 'Today''s vehicle check has a failed item — fix it and submit a passing check before starting.' USING ERRCODE = 'P0001';
  END IF;

  IF v_route.one_off_date IS NOT NULL THEN
    IF v_route.one_off_date != v_today THEN
      RAISE EXCEPTION 'This route only runs once, on %.', to_char(v_route.one_off_date, 'DD Mon YYYY') USING ERRCODE = 'P0001';
    END IF;
  ELSIF NOT (v_todow = ANY(v_route.days_of_week)) THEN
    RAISE EXCEPTION 'This route is not scheduled to run today.' USING ERRCODE = 'P0001';
  END IF;

  IF p_direction = 'return' AND NOT EXISTS (
    SELECT 1 FROM route_runs
    WHERE route_id = p_route_id AND direction = 'outbound' AND ended_at IS NOT NULL
      AND (started_at AT TIME ZONE 'Asia/Karachi')::date = v_today
  ) THEN
    RAISE EXCEPTION 'Start and finish today''s departure run before starting the return (wapsi) run.' USING ERRCODE = 'P0001';
  END IF;

  IF p_direction = 'outbound' AND v_route.departure_time IS NOT NULL THEN
    v_minutes_to_departure := extract(epoch FROM (((v_today + v_route.departure_time) AT TIME ZONE 'Asia/Karachi') - now())) / 60;
    IF v_minutes_to_departure > 120 THEN
      RAISE EXCEPTION 'Too early to start — % departs at %, up to 2 hours before is allowed.',
        v_route.origin, to_char(v_route.departure_time, 'HH12:MI AM') USING ERRCODE = 'P0001';
    END IF;
  END IF;

  v_origin_counter_id := route_origin_counter_id(p_route_id);
  IF v_origin_counter_id IS NOT NULL AND NOT is_terminal_incharge_or_admin(v_origin_counter_id) THEN
    RAISE EXCEPTION 'Only this route''s origin terminal can start it — ask the terminal in charge to start the run.' USING ERRCODE = 'P0001';
  END IF;

  IF EXISTS (SELECT 1 FROM hourly_bookings WHERE vehicle_id = v_vehicle.id AND status = 'in_progress') THEN
    RAISE EXCEPTION 'This vehicle is currently out on an hourly rental — finish that trip before starting a scheduled run.' USING ERRCODE = 'P0001';
  END IF;
  IF EXISTS (SELECT 1 FROM rental_bookings WHERE vehicle_id = v_vehicle.id AND status = 'in_progress') THEN
    RAISE EXCEPTION 'This vehicle is currently out on a rental trip — finish that trip before starting a scheduled run.' USING ERRCODE = 'P0001';
  END IF;

  PERFORM charge_vehicle_ride_stake(v_route.vehicle_id, 'Route run started (' ||
    (CASE WHEN p_direction = 'return' THEN v_route.destination || ' → ' || v_route.origin ELSE v_route.origin || ' → ' || v_route.destination END) || ')',
    p_route_id::text || ':' || p_direction || ':' || v_today::text);

  INSERT INTO route_runs (route_id, direction) VALUES (p_route_id, p_direction) RETURNING id INTO v_id;

  INSERT INTO route_run_driver_shifts (route_run_id, driver_portal_user_id) VALUES (v_id, v_portal_user_id);

  INSERT INTO route_participants (route_id, portal_user_id, is_active, sharing_location)
  VALUES (p_route_id, v_portal_user_id, true, true)
  ON CONFLICT (route_id, portal_user_id) DO UPDATE SET sharing_location = true, is_active = true;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
  SELECT rp.portal_user_id, 'route_run_started', 'The bus is on its way', 'بس روانہ ہو گئی',
    (CASE WHEN p_direction = 'return' THEN v_route.destination || ' → ' || v_route.origin ELSE v_route.origin || ' → ' || v_route.destination END) || ' — live arrival times are now showing.',
    (CASE WHEN p_direction = 'return' THEN COALESCE(v_route.destination_ur, v_route.destination) || ' → ' || COALESCE(v_route.origin_ur, v_route.origin) ELSE COALESCE(v_route.origin_ur, v_route.origin) || ' → ' || COALESCE(v_route.destination_ur, v_route.destination) END) || ' — اب لائیو آمد کا وقت دکھایا جا رہا ہے۔',
    '/portal/marketplace/route/' || p_route_id
  FROM route_participants rp WHERE rp.route_id = p_route_id AND rp.is_active = true;

  RETURN v_id;
END;
$function$;

-- S5: offboard_rider -- was is_route_owner only.
create or replace function public.offboard_rider(p_run_id uuid, p_booking_id uuid, p_reason text DEFAULT NULL::text)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_run route_runs%ROWTYPE; v_booking ride_bookings%ROWTYPE;
BEGIN
  SELECT * INTO v_run FROM route_runs WHERE id = p_run_id;
  IF NOT FOUND OR NOT (is_route_administrator(v_run.route_id) OR is_route_operator(v_run.route_id)) THEN RAISE EXCEPTION 'You can only manage your own route''s runs.' USING ERRCODE = 'P0001'; END IF;
  IF v_run.direction != 'outbound' THEN RAISE EXCEPTION 'Offboarding happens on the outbound leg, before the return starts.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v_booking FROM ride_bookings WHERE id = p_booking_id;
  IF NOT FOUND OR v_booking.route_id != v_run.route_id THEN RAISE EXCEPTION 'That booking is not on this route.' USING ERRCODE = 'P0001'; END IF;
  IF v_booking.travel_date != v_run.started_at::date THEN RAISE EXCEPTION 'That booking is not for today''s run.' USING ERRCODE = 'P0001'; END IF;
  IF v_booking.direction != 'outbound' THEN RAISE EXCEPTION 'Only an outbound booking can be offboarded from the return.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO route_run_offboards (ride_booking_id, route_id, reason, offboarded_by)
  VALUES (p_booking_id, v_run.route_id, p_reason, current_portal_user_id())
  ON CONFLICT (ride_booking_id) DO UPDATE SET reason = p_reason, offboarded_at = now(), offboarded_by = current_portal_user_id();

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (v_booking.portal_user_id, 'route_offboarded', 'Not included on the return trip',
    'The driver has marked you as not returning on today''s trip' || CASE WHEN p_reason IS NOT NULL AND trim(p_reason) != '' THEN ' — ' || p_reason ELSE '' END || '.',
    '/portal/marketplace/route/' || v_run.route_id);

  PERFORM alert_return_seat_available(v_run.route_id, v_booking.travel_date, v_booking.seats);
END;
$function$;

-- S5: reassign_ride_booking_to_route -- was is_route_owner OR is_route_operator;
-- tightened the admin half to is_route_administrator.
create or replace function public.reassign_ride_booking_to_route(p_booking_id uuid, p_new_route_id uuid, p_new_travel_date date DEFAULT NULL::date, p_reason text DEFAULT NULL::text)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  b ride_bookings%ROWTYPE; v_old_route vehicle_routes%ROWTYPE; v_new_route vehicle_routes%ROWTYPE;
  v_travel_date date; v_available int; v_ticket_no varchar; v_new_booking_id uuid; v_weekday int;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND OR b.route_id IS NULL THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT (is_route_administrator(b.route_id) OR is_route_operator(b.route_id)) THEN
    RAISE EXCEPTION 'You can only manage your own route''s bookings.' USING ERRCODE = 'P0001';
  END IF;
  IF NOT (is_route_administrator(p_new_route_id) OR is_route_operator(p_new_route_id)) THEN
    RAISE EXCEPTION 'You can only reassign to a bus you also manage.' USING ERRCODE = 'P0001';
  END IF;
  IF b.status != 'announced' THEN RAISE EXCEPTION 'This booking is not eligible for reassignment.' USING ERRCODE = 'P0001'; END IF;
  IF b.boarded_at IS NOT NULL OR b.dropped_off_at IS NOT NULL THEN
    RAISE EXCEPTION 'This rider has already boarded — reassignment is only for a seat that hasn''t boarded yet.' USING ERRCODE = 'P0001';
  END IF;
  IF p_new_route_id = b.route_id THEN RAISE EXCEPTION 'Pick a different bus to move this seat to.' USING ERRCODE = 'P0001'; END IF;

  v_travel_date := COALESCE(p_new_travel_date, b.travel_date);
  SELECT * INTO v_new_route FROM vehicle_routes WHERE id = p_new_route_id;
  IF NOT FOUND OR NOT v_new_route.is_active THEN RAISE EXCEPTION 'That bus is not available right now.' USING ERRCODE = 'P0001'; END IF;
  IF v_new_route.one_off_date IS NOT NULL AND v_travel_date != v_new_route.one_off_date THEN
    RAISE EXCEPTION 'That bus only runs once, on %.', to_char(v_new_route.one_off_date, 'DD Mon YYYY') USING ERRCODE = 'P0001';
  END IF;
  v_weekday := extract(dow FROM v_travel_date)::int;
  IF NOT (v_weekday = ANY(v_new_route.days_of_week)) THEN
    RAISE EXCEPTION 'That bus does not run on %.', to_char(v_travel_date, 'DD Mon YYYY') USING ERRCODE = 'P0001';
  END IF;

  v_available := route_seats_available(p_new_route_id, v_travel_date);
  IF b.seats > v_available THEN
    RAISE EXCEPTION 'Only % seat(s) left on that bus.', v_available USING ERRCODE = 'P0001';
  END IF;

  v_ticket_no := generate_ticket_no();
  INSERT INTO ride_bookings (
    route_id, portal_user_id, travel_date, seats, total_amount_pkr, status,
    announced_amount_pkr, announced_method, announced_proof_url, announced_at,
    seat_accepted_at, ticket_no, reassigned_from_booking_id
  ) VALUES (
    p_new_route_id, b.portal_user_id, v_travel_date, b.seats, b.total_amount_pkr, 'announced',
    b.announced_amount_pkr, b.announced_method, b.announced_proof_url, now(),
    now(), v_ticket_no, b.id
  ) RETURNING id INTO v_new_booking_id;

  UPDATE ride_bookings SET status = 'rejected', rejected_reason = COALESCE(p_reason, 'Reassigned to another bus by the fleet.'), reassigned_to_booking_id = v_new_booking_id
  WHERE id = p_booking_id;
  DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = p_booking_id;

  INSERT INTO route_participants (route_id, portal_user_id, is_active)
  VALUES (p_new_route_id, b.portal_user_id, true)
  ON CONFLICT (route_id, portal_user_id) DO UPDATE SET is_active = true;

  SELECT * INTO v_old_route FROM vehicle_routes WHERE id = b.route_id;
  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (b.portal_user_id, 'ride_booking_reassigned', 'Your seat has been moved to another bus',
    'Your seat on ' || v_old_route.origin || ' → ' || v_old_route.destination || ' has been moved to ' ||
    v_new_route.origin || ' → ' || v_new_route.destination || ' on ' || to_char(v_travel_date, 'DD Mon YYYY') ||
    '. Your fare already covers this — no extra payment needed.',
    '/portal/marketplace/trips');

  RETURN jsonb_build_object('new_booking_id', v_new_booking_id, 'ticket_no', v_ticket_no, 'travel_date', v_travel_date);
END;
$function$;

-- S5: reschedule_ride_booking -- was own-booking OR can_manage_vehicle (any fleet_staff).
create or replace function public.reschedule_ride_booking(p_booking_id uuid, p_new_travel_date date, p_board_stop_id uuid DEFAULT NULL::uuid, p_alight_stop_id uuid DEFAULT NULL::uuid, p_clear_stops boolean DEFAULT false, p_seat_numbers integer[] DEFAULT NULL::integer[])
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  b ride_bookings%ROWTYPE; r vehicle_routes%ROWTYPE; v_available int; v_weekday int;
  v_board_stop route_stops%ROWTYPE; v_alight_stop route_stops%ROWTYPE;
  v_segment_fraction numeric := 1; v_new_total numeric;
  v_use_board_stop_id uuid; v_use_alight_stop_id uuid;
  v_changing_stops boolean := p_clear_stops OR p_board_stop_id IS NOT NULL OR p_alight_stop_id IS NOT NULL;
  v_lo int; v_hi int; v_sn int;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM vehicle_routes WHERE id = b.route_id;
  IF NOT (b.portal_user_id = current_portal_user_id() OR is_route_administrator(b.route_id) OR is_route_operator(b.route_id)) THEN
    RAISE EXCEPTION 'That is not your booking.' USING ERRCODE = 'P0001';
  END IF;
  IF b.status NOT IN ('announced', 'confirmed') THEN RAISE EXCEPTION 'This booking can no longer be rescheduled.' USING ERRCODE = 'P0001'; END IF;
  IF b.route_id IS NULL THEN RAISE EXCEPTION 'This booking cannot be rescheduled.' USING ERRCODE = 'P0001'; END IF;
  IF p_new_travel_date < (now() AT TIME ZONE 'Asia/Karachi')::date THEN RAISE EXCEPTION 'Pick a date in the future.' USING ERRCODE = 'P0001'; END IF;
  IF v_changing_stops AND b.status != 'announced' THEN
    RAISE EXCEPTION 'Your seat is already confirmed by the driver — cancel and book again to change your boarding stop.' USING ERRCODE = 'P0001';
  END IF;

  IF r.fare_mode = 'flex' THEN RAISE EXCEPTION 'This route''s fare depends on the date it''s booked for — cancel and rebook instead.' USING ERRCODE = 'P0001'; END IF;

  v_weekday := extract(dow FROM p_new_travel_date)::int;
  IF NOT (v_weekday = ANY(r.days_of_week)) THEN RAISE EXCEPTION 'This route does not run on that day.' USING ERRCODE = 'P0001'; END IF;

  v_available := route_seats_available(b.route_id, p_new_travel_date);
  IF b.seats > v_available THEN RAISE EXCEPTION 'Only % seat(s) left on that date.', v_available USING ERRCODE = 'P0001'; END IF;

  IF p_clear_stops THEN
    v_use_board_stop_id := NULL; v_use_alight_stop_id := NULL; v_segment_fraction := 1;
  ELSIF p_board_stop_id IS NOT NULL OR p_alight_stop_id IS NOT NULL THEN
    IF (p_board_stop_id IS NULL) != (p_alight_stop_id IS NULL) THEN
      RAISE EXCEPTION 'Pick both a board and an alight stop, or neither.' USING ERRCODE = 'P0001';
    END IF;
    SELECT * INTO v_board_stop FROM route_stops WHERE id = p_board_stop_id AND route_id = b.route_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real board stop on this route.' USING ERRCODE = 'P0001'; END IF;
    SELECT * INTO v_alight_stop FROM route_stops WHERE id = p_alight_stop_id AND route_id = b.route_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real alight stop on this route.' USING ERRCODE = 'P0001'; END IF;
    v_segment_fraction := route_fraction_remaining(b.route_id, v_board_stop.lat, v_board_stop.lng) - route_fraction_remaining(b.route_id, v_alight_stop.lat, v_alight_stop.lng);
    IF v_segment_fraction <= 0 THEN RAISE EXCEPTION 'The alight stop must be further along the route than the board stop.' USING ERRCODE = 'P0001'; END IF;
    v_use_board_stop_id := p_board_stop_id; v_use_alight_stop_id := p_alight_stop_id;
  ELSE
    v_use_board_stop_id := b.board_stop_id; v_use_alight_stop_id := b.alight_stop_id;
    IF b.board_stop_id IS NOT NULL AND b.alight_stop_id IS NOT NULL THEN
      SELECT * INTO v_board_stop FROM route_stops WHERE id = b.board_stop_id;
      SELECT * INTO v_alight_stop FROM route_stops WHERE id = b.alight_stop_id;
      v_segment_fraction := route_fraction_remaining(b.route_id, v_board_stop.lat, v_board_stop.lng) - route_fraction_remaining(b.route_id, v_alight_stop.lat, v_alight_stop.lng);
    END IF;
  END IF;

  v_new_total := round(b.seats * r.fare_per_seat_pkr * v_segment_fraction);

  UPDATE ride_bookings SET travel_date = p_new_travel_date, board_stop_id = v_use_board_stop_id, alight_stop_id = v_use_alight_stop_id, total_amount_pkr = v_new_total
  WHERE id = p_booking_id;

  v_lo := seat_stop_order(v_use_board_stop_id, -1);
  v_hi := seat_stop_order(v_use_alight_stop_id, 2000000000);

  IF p_seat_numbers IS NOT NULL THEN
    IF array_length(p_seat_numbers, 1) IS DISTINCT FROM b.seats THEN
      RAISE EXCEPTION 'Pick exactly % seat(s).', b.seats USING ERRCODE = 'P0001';
    END IF;
    IF EXISTS (SELECT 1 FROM unnest(p_seat_numbers) sn WHERE sn < 1 OR sn > route_effective_seats_for_date(b.route_id, p_new_travel_date)) THEN
      RAISE EXCEPTION 'That seat doesn''t exist on this vehicle.' USING ERRCODE = 'P0001';
    END IF;
    DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = p_booking_id;
    FOREACH v_sn IN ARRAY (SELECT array_agg(x ORDER BY x) FROM unnest(p_seat_numbers) x) LOOP
      PERFORM assert_seat_segment_free(b.route_id, p_new_travel_date, 'outbound', v_sn, v_lo, v_hi);
      INSERT INTO ride_booking_seat_numbers (ride_booking_id, route_id, travel_date, direction, seat_number, board_order, alight_order)
      VALUES (p_booking_id, b.route_id, p_new_travel_date, 'outbound', v_sn, v_lo, v_hi);
    END LOOP;
  ELSE
    PERFORM assert_seat_segment_free(b.route_id, p_new_travel_date, 'outbound', sn.seat_number, v_lo, v_hi)
      FROM ride_booking_seat_numbers sn WHERE sn.ride_booking_id = p_booking_id ORDER BY sn.seat_number;
    UPDATE ride_booking_seat_numbers SET travel_date = p_new_travel_date, board_order = v_lo, alight_order = v_hi WHERE ride_booking_id = p_booking_id;
  END IF;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  SELECT v.portal_user_id, 'route_booking_rescheduled', 'A rider rescheduled their seat',
    r.origin || ' → ' || r.destination || ' — moved to ' || to_char(p_new_travel_date, 'DD Mon') || '.', '/portal/my-vehicle/routes'
  FROM vehicles v WHERE v.id = r.vehicle_id AND v.portal_user_id IS NOT NULL;
END;
$function$;

-- S5: fleet_notify_route_riders -- was can_manage_vehicle (any fleet_staff).
create or replace function public.fleet_notify_route_riders(p_route_id uuid, p_travel_date date, p_title character varying, p_body text)
 returns integer language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_count int;
BEGIN
  IF NOT (is_route_administrator(p_route_id) OR is_route_operator(p_route_id)) THEN
    RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001';
  END IF;
  IF trim(coalesce(p_title, '')) = '' OR trim(coalesce(p_body, '')) = '' THEN
    RAISE EXCEPTION 'Enter a title and message.' USING ERRCODE = 'P0001';
  END IF;

  WITH riders AS (
    SELECT DISTINCT portal_user_id FROM ride_bookings
    WHERE route_id = p_route_id AND travel_date = p_travel_date AND status IN ('announced', 'confirmed')
  )
  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  SELECT portal_user_id, 'fleet_message', trim(p_title), trim(p_body), '/portal/marketplace/route/' || p_route_id FROM riders;
  GET DIAGNOSTICS v_count = ROW_COUNT;

  RETURN v_count;
END;
$function$;

-- S5: record_fuel_entry / set_maintenance_order_status / fleet_swap_rental_vehicle
-- -- were can_manage_vehicle (any fleet_staff). is_vehicle_operator keeps the
-- actual driver (any employment status) + owner + fleet_manager, drops
-- accountant/terminal_staff with no connection to this specific vehicle.
create or replace function public.record_fuel_entry(p_vehicle_id uuid, p_litres numeric, p_rate_pkr numeric, p_odometer_km integer DEFAULT NULL::integer)
 returns uuid language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_portal_user_id uuid := current_portal_user_id(); v_id uuid;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  IF NOT is_vehicle_operator(p_vehicle_id) THEN RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001'; END IF;
  IF p_litres IS NULL OR p_litres <= 0 THEN RAISE EXCEPTION 'Enter real litres.' USING ERRCODE = 'P0001'; END IF;
  IF p_rate_pkr IS NULL OR p_rate_pkr <= 0 THEN RAISE EXCEPTION 'Enter a real rate.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO vehicle_fuel_log (vehicle_id, odometer_km, litres, rate_pkr, issued_by_portal_user_id)
  VALUES (p_vehicle_id, p_odometer_km, p_litres, p_rate_pkr, v_portal_user_id)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

create or replace function public.set_maintenance_order_status(p_id uuid, p_status character varying)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_vehicle_id uuid;
BEGIN
  SELECT vehicle_id INTO v_vehicle_id FROM vehicle_maintenance_orders WHERE id = p_id;
  IF v_vehicle_id IS NULL THEN RAISE EXCEPTION 'Work order not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT is_vehicle_operator(v_vehicle_id) THEN RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001'; END IF;
  IF p_status NOT IN ('scheduled', 'in_progress', 'hold', 'completed') THEN RAISE EXCEPTION 'Unknown status.' USING ERRCODE = 'P0001'; END IF;
  UPDATE vehicle_maintenance_orders SET status = p_status, completed_at = CASE WHEN p_status = 'completed' THEN now() ELSE NULL END WHERE id = p_id;
END;
$function$;

create or replace function public.fleet_swap_rental_vehicle(p_booking_id uuid, p_new_vehicle_id uuid)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE b rental_bookings%ROWTYPE; v_old_category uuid; v_new_category uuid; v_new_owner varchar;
BEGIN
  SELECT * INTO b FROM rental_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  IF b.status NOT IN ('accepted', 'in_progress') THEN RAISE EXCEPTION 'This booking can no longer be swapped.' USING ERRCODE = 'P0001'; END IF;
  IF NOT is_vehicle_operator(b.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this booking''s vehicle.' USING ERRCODE = 'P0001'; END IF;
  IF NOT is_vehicle_operator(p_new_vehicle_id) THEN RAISE EXCEPTION 'You do not manage the replacement vehicle.' USING ERRCODE = 'P0001'; END IF;
  IF p_new_vehicle_id = b.vehicle_id THEN RAISE EXCEPTION 'That is already this booking''s vehicle.' USING ERRCODE = 'P0001'; END IF;

  SELECT category_id INTO v_old_category FROM vehicles WHERE id = b.vehicle_id;
  SELECT category_id, owner_name INTO v_new_category, v_new_owner FROM vehicles WHERE id = p_new_vehicle_id AND is_active;
  IF v_new_owner IS NULL THEN RAISE EXCEPTION 'Pick an active vehicle.' USING ERRCODE = 'P0001'; END IF;
  IF v_old_category IS DISTINCT FROM v_new_category THEN RAISE EXCEPTION 'Pick a vehicle in the same category.' USING ERRCODE = 'P0001'; END IF;

  UPDATE rental_bookings SET vehicle_id = p_new_vehicle_id WHERE id = p_booking_id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (b.portal_user_id, 'rental_vehicle_swapped', 'Your rental vehicle was replaced',
    'A different vehicle (' || v_new_owner || ') of the same category will now fulfil your booking.', '/portal/marketplace/trips');
END;
$function$;

-- S5 (found while reviewing this family, not in the original S5 list):
-- respond_rental_booking / start_rental_trip's already-assigned-vehicle
-- branch used bare current_admin_permission('manage_parties') -- an
-- admin of ANY village could accept/start a rental booking on a vehicle
-- in a different village. Same bug class as S2/S6; fixed the same way.
create or replace function public.respond_rental_booking(p_booking_id uuid, p_accept boolean, p_reason text DEFAULT NULL::text)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  b rental_bookings%ROWTYPE; v vehicles%ROWTYPE; g rental_tier_fare_guides%ROWTYPE;
  v_offer_id uuid; v_home_lat decimal; v_home_lng decimal; v_return_per_km decimal;
BEGIN
  SELECT * INTO b FROM rental_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;

  IF b.vehicle_id IS NULL THEN
    IF NOT p_accept THEN RAISE EXCEPTION 'This request is open to every matching driver — there is nothing to decline, just leave it to someone else.' USING ERRCODE = 'P0001'; END IF;
    IF b.status <> 'requested' THEN RAISE EXCEPTION 'Someone else already accepted this request.' USING ERRCODE = 'P0001'; END IF;
    SELECT * INTO v FROM vehicles WHERE portal_user_id = current_portal_user_id() AND rental_tier = b.rental_tier AND is_active AND offers_rental;
    IF NOT FOUND THEN RAISE EXCEPTION 'This request is not for your vehicle category.' USING ERRCODE = 'P0001'; END IF;
    IF EXISTS (SELECT 1 FROM route_runs rr JOIN vehicle_routes vr ON vr.id = rr.route_id WHERE vr.vehicle_id = v.id AND rr.ended_at IS NULL) THEN
      RAISE EXCEPTION 'Your vehicle is currently out on its scheduled route — accept once it finishes.' USING ERRCODE = 'P0001';
    END IF;

    UPDATE rental_bookings SET vehicle_id = v.id, status = 'accepted', responded_at = now(), pin = lpad(floor(random() * 10000)::text, 4, '0')
    WHERE id = p_booking_id AND vehicle_id IS NULL AND status = 'requested';
    IF NOT FOUND THEN RAISE EXCEPTION 'Someone else already accepted this request.' USING ERRCODE = 'P0001'; END IF;

    PERFORM ensure_booking_thread('rental_booking', p_booking_id, v.id, b.portal_user_id, trim(coalesce(v.model, v.vehicle_type)) || ' — ' || b.to_address);
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (b.portal_user_id, 'rental_booking_accepted', 'Booking accepted', v.owner_name || ' will pick you up.', '/portal/marketplace');

    IF b.trip_type = 'one' AND b.is_out_of_city THEN
      SELECT * INTO g FROM rental_tier_fare_guides WHERE tier_key = b.rental_tier AND tenant_id = v.tenant_id;
      v_return_per_km := COALESCE(g.out_of_city_per_km_pkr, g.rental_per_km_pkr, 0);
      INSERT INTO rental_return_offers (
        source_booking_id, vehicle_id, tenant_id, rental_tier, from_address, from_lat, from_lng,
        to_address, to_lat, to_lng, km, per_seat_fare_pkr, total_seats, expected_arrival_at
      ) VALUES (
        b.id, v.id, v.tenant_id, b.rental_tier, b.to_address, b.to_lat, b.to_lng,
        b.from_address, b.from_lat, b.from_lng, b.km, round(v_return_per_km * b.km),
        rental_tier_seat_capacity(b.rental_tier), now() + (b.km / 45.0) * interval '1 hour'
      ) RETURNING id INTO v_offer_id;

      SELECT lat, lng INTO v_home_lat, v_home_lng FROM cities WHERE tenant_id = v.tenant_id AND is_home_city LIMIT 1;
      IF v_home_lat IS NOT NULL THEN
        INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
        SELECT DISTINCT r.initiator_portal_user_id, 'rental_return_offer_available',
          '🔄 A vehicle is heading your way', 'A ' || b.rental_tier || ' will reach ' || b.to_address || ' around ' ||
          to_char(now() + (b.km / 45.0) * interval '1 hour', 'HH12:MI AM') || ' — book a discounted ride back.',
          '/portal/marketplace/travel?goHomeOffer=' || v_offer_id
        FROM ride_dispatch_requests r
        WHERE r.status = 'open' AND r.is_out_of_city
          AND haversine_km(r.pickup_lat, r.pickup_lng, b.to_lat, b.to_lng) < 15
          AND haversine_km(r.dropoff_lat, r.dropoff_lng, v_home_lat, v_home_lng) < 15
        LIMIT 20;
      END IF;
    END IF;
    RETURN;
  END IF;

  SELECT * INTO v FROM vehicles WHERE id = b.vehicle_id;
  IF NOT (is_vehicle_operator(b.vehicle_id) OR is_admin_of_vehicle_village(b.vehicle_id)) THEN
    RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001';
  END IF;
  IF b.status <> 'requested' THEN RAISE EXCEPTION 'This booking has already been responded to.' USING ERRCODE = 'P0001'; END IF;

  UPDATE rental_bookings SET status = CASE WHEN p_accept THEN 'accepted' ELSE 'declined' END,
    responded_at = now(), decline_reason = CASE WHEN p_accept THEN NULL ELSE p_reason END
  WHERE id = p_booking_id;
  IF NOT p_accept THEN PERFORM close_booking_thread('rental_booking', p_booking_id, 'declined'); END IF;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (b.portal_user_id, CASE WHEN p_accept THEN 'rental_booking_accepted' ELSE 'rental_booking_declined' END,
    CASE WHEN p_accept THEN 'Booking accepted' ELSE 'Booking declined' END,
    CASE WHEN p_accept THEN v.owner_name || ' will pick you up.'
      ELSE 'This vehicle is not available for your booking.' || COALESCE(' — ' || p_reason, '') END,
    '/portal/marketplace');
END;
$function$;

create or replace function public.start_rental_trip(p_booking_id uuid, p_pin character varying)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE b rental_bookings%ROWTYPE; v vehicles%ROWTYPE;
BEGIN
  SELECT * INTO b FROM rental_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v FROM vehicles WHERE id = b.vehicle_id;
  IF NOT (is_vehicle_operator(b.vehicle_id) OR is_admin_of_vehicle_village(b.vehicle_id)) THEN
    RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001';
  END IF;
  IF b.status <> 'accepted' THEN RAISE EXCEPTION 'This booking is not ready to start.' USING ERRCODE = 'P0001'; END IF;
  IF EXISTS (SELECT 1 FROM rental_bookings other WHERE other.vehicle_id = b.vehicle_id AND other.id <> b.id AND other.status = 'in_progress') THEN
    RAISE EXCEPTION 'This vehicle is already on another trip — end that one first.' USING ERRCODE = 'P0001';
  END IF;
  IF EXISTS (SELECT 1 FROM hourly_bookings WHERE vehicle_id = b.vehicle_id AND status = 'in_progress') THEN
    RAISE EXCEPTION 'This vehicle is already on an hourly trip — end that one first.' USING ERRCODE = 'P0001';
  END IF;
  IF EXISTS (SELECT 1 FROM route_runs rr JOIN vehicle_routes vr ON vr.id = rr.route_id WHERE vr.vehicle_id = b.vehicle_id AND rr.ended_at IS NULL) THEN
    RAISE EXCEPTION 'This vehicle is currently out on its scheduled route — end that run first.' USING ERRCODE = 'P0001';
  END IF;
  IF trim(COALESCE(p_pin, '')) <> b.pin THEN
    RAISE EXCEPTION 'Incorrect PIN — ask the rider for the 4-digit code shown in their app.' USING ERRCODE = 'P0001';
  END IF;
  UPDATE rental_bookings SET status = 'in_progress', started_at = now() WHERE id = p_booking_id;
END;
$function$;

-- S10: route_departure_chalan / route_manual_bookings_today -- show the
-- WHOLE route's manifest (names/mobiles/payment methods across every
-- counter) to any fleet_staff. Restrict to the people actually dispatching
-- THIS run: owner/fleet_manager, the operating driver, or the origin
-- terminal's own in-charge staff -- not a terminal_staff member posted at
-- a different, non-origin counter on the same route, and not a bare
-- accountant.
create or replace function public.route_departure_chalan(p_route_id uuid, p_travel_date date DEFAULT NULL::date, p_direction character varying DEFAULT NULL::character varying)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE
  v_date date := COALESCE(p_travel_date, (now() AT TIME ZONE 'Asia/Karachi')::date);
  v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
  v_run route_runs%ROWTYPE;
  v_result jsonb;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;
  IF NOT (is_route_administrator(p_route_id) OR is_route_operator(p_route_id) OR is_terminal_incharge_or_admin(route_origin_counter_id(p_route_id))) THEN
    RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_run FROM route_runs WHERE route_id = p_route_id AND direction = COALESCE(p_direction, 'outbound') AND (started_at AT TIME ZONE 'Asia/Karachi')::date = v_date ORDER BY started_at DESC LIMIT 1;

  WITH rows AS (
    SELECT
      mb.id, 'manual'::varchar AS source, mb.passenger_name, mb.passenger_mobile, mb.seats, mb.total_amount_pkr AS amount,
      mb.payment_method, mb.status = 'confirmed' AS is_confirmed, mb.board_stop_id, mb.counter_id,
      mb.boarded_at, mb.dropped_off_at, mb.status,
      (SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.manual_ride_booking_id = mb.id) AS seat_numbers
    FROM manual_ride_bookings mb
    WHERE mb.route_id = p_route_id AND mb.travel_date = v_date AND mb.status IN ('confirmed', 'no_show')
      AND (p_direction IS NULL OR mb.direction = p_direction)
    UNION ALL
    SELECT
      rb.id, 'app'::varchar AS source, COALESCE(rb.passenger_name, pu.full_name) AS passenger_name, COALESCE(rb.passenger_mobile, pu.mobile) AS passenger_mobile, rb.seats, rb.total_amount_pkr AS amount,
      rb.announced_method, rb.status = 'confirmed' AS is_confirmed, rb.board_stop_id, NULL::uuid AS counter_id,
      rb.boarded_at, rb.dropped_off_at, rb.status,
      (SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.ride_booking_id = rb.id) AS seat_numbers
    FROM ride_bookings rb JOIN portal_users pu ON pu.id = rb.portal_user_id
    WHERE rb.route_id = p_route_id AND rb.travel_date = v_date AND rb.status IN ('announced', 'confirmed') AND NOT rb.is_mid_route_catch
      AND (p_direction IS NULL OR rb.direction = p_direction)
  ),
  onboard AS (
    SELECT jsonb_build_object('id', id, 'source', source, 'passenger_name', passenger_name, 'passenger_mobile', passenger_mobile,
      'seats', seats, 'seat_numbers', seat_numbers, 'amount', amount, 'payment_method', payment_method, 'is_confirmed', is_confirmed,
      'boarded_at', boarded_at, 'dropped_off_at', dropped_off_at, 'status', status, 'counter_id', counter_id) AS row
    FROM rows WHERE board_stop_id IS NULL
  ),
  next_stop AS (
    SELECT rs.label, rs.stop_order, jsonb_build_object('id', rows.id, 'source', rows.source, 'passenger_name', rows.passenger_name, 'passenger_mobile', rows.passenger_mobile,
      'seats', rows.seats, 'seat_numbers', rows.seat_numbers, 'amount', rows.amount, 'payment_method', rows.payment_method, 'is_confirmed', rows.is_confirmed,
      'boarded_at', rows.boarded_at, 'dropped_off_at', rows.dropped_off_at, 'status', rows.status, 'counter_id', rows.counter_id) AS row
    FROM rows JOIN route_stops rs ON rs.id = rows.board_stop_id
  )
  SELECT jsonb_build_object(
    'route_id', p_route_id, 'origin', v_route.origin, 'destination', v_route.destination, 'travel_date', v_date,
    'owner_name', v_vehicle.owner_name, 'vehicle_type', v_vehicle.vehicle_type, 'vehicle_number', v_vehicle.vehicle_number,
    'run_started_at', v_run.started_at, 'run_ended_at', v_run.ended_at,
    'onboard_now', (SELECT COALESCE(jsonb_agg(row), '[]'::jsonb) FROM onboard),
    'next_stops', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('label', label, 'passengers', passengers) ORDER BY stop_order), '[]'::jsonb)
      FROM (SELECT label, stop_order, jsonb_agg(row) AS passengers FROM next_stop GROUP BY label, stop_order) g
    ),
    'total_confirmed_count', (SELECT COALESCE(SUM(seats), 0) FROM rows WHERE is_confirmed),
    'total_unconfirmed_count', (SELECT COALESCE(SUM(seats), 0) FROM rows WHERE NOT is_confirmed),
    'cash_collected_pkr', (SELECT COALESCE(SUM(amount), 0) FROM rows WHERE is_confirmed AND payment_method = 'cash'),
    'by_source', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('source', source, 'seats', total_seats) ORDER BY source), '[]'::jsonb)
      FROM (SELECT source, SUM(seats) AS total_seats FROM rows WHERE is_confirmed GROUP BY source) g
    ),
    'by_counter', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'counter_id', counter_id, 'counter_name', counter_name, 'city', city, 'seats', total_seats
      ) ORDER BY total_seats DESC), '[]'::jsonb)
      FROM (
        SELECT r.counter_id, c.name AS counter_name, c.city, SUM(r.seats) AS total_seats
        FROM rows r LEFT JOIN fleet_counters c ON c.id = r.counter_id
        WHERE r.is_confirmed AND r.source = 'manual'
        GROUP BY r.counter_id, c.name, c.city
      ) g
    )
  ) INTO v_result;

  RETURN v_result;
END;
$function$;

create or replace function public.route_manual_bookings_today(p_route_id uuid)
 returns jsonb language sql stable security definer set search_path to 'public'
as $function$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', mb.id, 'passenger_name', mb.passenger_name, 'seats', mb.seats, 'total_amount_pkr', mb.total_amount_pkr,
    'payment_method', mb.payment_method, 'counter_id', mb.counter_id, 'created_at', mb.created_at
  ) ORDER BY mb.created_at DESC), '[]'::jsonb)
  FROM manual_ride_bookings mb
  WHERE mb.route_id = p_route_id AND mb.travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date AND mb.status = 'confirmed'
    AND (is_route_administrator(p_route_id) OR is_route_operator(p_route_id) OR is_terminal_incharge_or_admin(route_origin_counter_id(p_route_id)));
$function$;

-- S10: vehicle_search_bookings -- same shape as fleet_search_bookings
-- before its own S10 fix: a terminal_staff member could search every
-- counter's manual bookings and every app booking on the vehicle, not
-- just their own counter.
create or replace function public.vehicle_search_bookings(p_vehicle_id uuid, p_query text DEFAULT NULL::text, p_travel_date date DEFAULT NULL::date)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE v_result jsonb; v_q text := nullif(trim(coalesce(p_query, '')), ''); v_role varchar; v_my_counter_id uuid;
BEGIN
  IF NOT can_manage_vehicle(p_vehicle_id) THEN RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001'; END IF;

  SELECT fs.role, fs.counter_id INTO v_role, v_my_counter_id
  FROM vehicles v JOIN fleet_staff fs ON fs.fleet_id = v.fleet_id
  WHERE v.id = p_vehicle_id AND fs.portal_user_id = current_portal_user_id();

  SELECT COALESCE(jsonb_agg(row ORDER BY row->>'travel_date' DESC), '[]'::jsonb) INTO v_result FROM (
    SELECT jsonb_build_object(
      'id', mb.id, 'source', 'manual', 'passenger_name', mb.passenger_name, 'passenger_mobile', mb.passenger_mobile,
      'route_id', mb.route_id, 'origin', vr.origin, 'destination', vr.destination, 'owner_name', v.owner_name,
      'travel_date', mb.travel_date, 'seats', mb.seats, 'amount_pkr', mb.total_amount_pkr,
      'status', mb.status, 'payment_method', mb.payment_method, 'counter_id', mb.counter_id,
      'vehicle_id', v.id, 'is_van_kind', vc.vehicle_kind = 'van', 'total_seats', v.total_seats, 'is_sleeper', v.is_sleeper,
      'seat_numbers', (SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.manual_ride_booking_id = mb.id),
      'ticket_no', mb.ticket_no, 'boarded_at', mb.boarded_at, 'vehicle_number', v.vehicle_number, 'service_code', vr.service_code,
      'emergency_contact_phone', mb.emergency_contact_phone, 'luggage_note', mb.luggage_note
    ) AS row
    FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
    LEFT JOIN vehicle_categories vc ON vc.id = v.category_id
    WHERE v.id = p_vehicle_id AND mb.status = 'confirmed'
      AND (p_travel_date IS NULL OR mb.travel_date = p_travel_date)
      AND (v_q IS NULL OR mb.passenger_name ILIKE '%' || v_q || '%' OR mb.passenger_mobile ILIKE '%' || v_q || '%' OR mb.ticket_no ILIKE '%' || v_q || '%')
      AND (v_role IS DISTINCT FROM 'terminal_staff' OR v_my_counter_id IS NULL OR mb.counter_id = v_my_counter_id)

    UNION ALL

    SELECT jsonb_build_object(
      'id', rb.id, 'source', 'app', 'passenger_name', pu.full_name, 'passenger_mobile', pu.mobile,
      'route_id', rb.route_id, 'origin', vr.origin, 'destination', vr.destination, 'owner_name', v.owner_name,
      'travel_date', rb.travel_date, 'seats', rb.seats, 'amount_pkr', rb.total_amount_pkr,
      'status', rb.status, 'payment_method', rb.announced_method,
      'vehicle_id', v.id, 'is_van_kind', vc.vehicle_kind = 'van', 'total_seats', v.total_seats, 'is_sleeper', v.is_sleeper,
      'seat_numbers', (SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.ride_booking_id = rb.id),
      'ticket_no', NULL, 'boarded_at', rb.boarded_at, 'vehicle_number', v.vehicle_number, 'service_code', vr.service_code,
      'emergency_contact_phone', NULL, 'luggage_note', rb.luggage_note
    ) AS row
    FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
    LEFT JOIN vehicle_categories vc ON vc.id = v.category_id
    JOIN portal_users pu ON pu.id = rb.portal_user_id
    WHERE v.id = p_vehicle_id AND rb.status IN ('announced', 'confirmed')
      AND v_role IS DISTINCT FROM 'terminal_staff'
      AND (p_travel_date IS NULL OR rb.travel_date = p_travel_date)
      AND (v_q IS NULL OR pu.full_name ILIKE '%' || v_q || '%' OR pu.mobile ILIKE '%' || v_q || '%')
  ) rows;
  RETURN v_result;
END;
$function$;
