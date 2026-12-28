-- H1, overnight order Dec 28: reserved_unpaid (pay-at-boarding hold,
-- A1/1287-1291) was wired into booking and cancellation, but never
-- plugged into seat-availability counting or shown consistently across
-- the booking-list/ticket/chalan surfaces that still only recognized
-- ['announced', 'confirmed'].
--
-- Two real backend gaps found while fixing this:
--
-- 1. route_seats_available / return_seats_available (1229) summed only
--    announced/confirmed bookings. A reserved_unpaid hold occupies a
--    real seat (place_ride_booking already blocks a second hold on the
--    same seat via ride_booking_seat_numbers for seat-numbered
--    vehicles) but was invisible to the plain seat-count check used by
--    non-seat-numbered vehicles -- undercounting "seats left" and
--    letting a route oversell past physical capacity while a hold was
--    outstanding.
--
-- 2. run_unpaid_hold_release_sweep (1291) auto-cancels an unpaid hold
--    30 minutes before departure by flipping ride_bookings.status, but
--    never deleted the matching ride_booking_seat_numbers row. Since
--    assert_seat_segment_free checks that table directly with no join
--    back to booking status, a released hold's seat stayed permanently
--    locked out for the rest of that travel date -- the opposite of
--    the sweep's own purpose (freeing the seat for someone who'll
--    actually pay).
--
-- cancel_ride_booking (1247) already handles a rider-initiated cancel
-- of a reserved_unpaid booking correctly: v_had_payment is false for
-- an uncollected pay_at_boarding fare, so refund_pct/refund_amount_pkr
-- come back NULL (never 0) -- the frontend's job is to render that
-- NULL as "nothing was ever paid, nothing to refund," distinct from a
-- 0% refund on a late confirmed cancellation. No backend change needed
-- there.

create or replace function public.route_seats_available(p_route_id uuid, p_travel_date date)
 returns integer language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE v_seats int; v_booked int; v_manual int; v_monthly_riding int; v_is_monthly boolean;
BEGIN
  SELECT is_monthly_fixed INTO v_is_monthly FROM vehicle_routes WHERE id = p_route_id;
  v_seats := route_effective_seats_for_date(p_route_id, p_travel_date);

  SELECT COALESCE(SUM(rb.seats)::int, 0) INTO v_booked FROM ride_bookings rb
    WHERE rb.route_id = p_route_id AND rb.travel_date = p_travel_date AND rb.status IN ('announced', 'confirmed', 'reserved_unpaid') AND rb.direction = 'outbound';

  SELECT COALESCE(SUM(mb.seats)::int, 0) INTO v_manual FROM manual_ride_bookings mb
    WHERE mb.route_id = p_route_id AND mb.travel_date = p_travel_date AND mb.status = 'confirmed' AND mb.direction = 'outbound';

  IF v_is_monthly THEN
    SELECT count(*) INTO v_monthly_riding FROM route_subscriptions rs
      WHERE rs.route_id = p_route_id AND rs.status IN ('active', 'pending')
        AND NOT EXISTS (SELECT 1 FROM route_subscription_leave_days ld WHERE ld.subscription_id = rs.id AND ld.leave_date = p_travel_date);
  ELSE
    v_monthly_riding := 0;
  END IF;

  RETURN v_seats - v_booked - v_manual - v_monthly_riding;
END;
$function$;

create or replace function public.return_seats_available(p_route_id uuid, p_travel_date date)
 returns integer language sql stable security definer set search_path to 'public'
as $function$
  SELECT route_effective_seats_for_date(p_route_id, p_travel_date)
    - COALESCE((
        SELECT SUM(rb.seats)::int FROM ride_bookings rb
        WHERE rb.route_id = p_route_id AND rb.travel_date = p_travel_date AND rb.status IN ('announced', 'confirmed', 'reserved_unpaid') AND rb.direction = 'return'
          AND NOT EXISTS (SELECT 1 FROM route_run_offboards o WHERE o.ride_booking_id = rb.id)
      ), 0)
    - COALESCE((
        SELECT SUM(mb.seats)::int FROM manual_ride_bookings mb
        WHERE mb.route_id = p_route_id AND mb.travel_date = p_travel_date AND mb.status = 'confirmed' AND mb.direction = 'return'
      ), 0);
$function$;

-- H4, overnight order Dec 28: fleet_driver_roster/fleet_driver_profile
-- (1183) only ever checked "is this caller ANY fleet_staff row in this
-- fleet at all" -- terminal_staff and accountant passed that just as
-- easily as the owner or a fleet_manager, so any terminal's staff
-- could open the full driver roster for the whole fleet and any other
-- driver's profile. set_fleet_driver_profile (the write side, same
-- migration) already correctly required fleet_viewer_is_owner_or_
-- fleet_manager -- only the two READ RPCs needed tightening. A driver
-- can now also read their own profile (not anyone else's, and not the
-- roster list), matching what the detail page's Edit button is about
-- to be hidden for everyone else anyway.
CREATE OR REPLACE FUNCTION public.fleet_driver_roster(p_fleet_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $function$
DECLARE v_result jsonb;
BEGIN
  IF NOT fleet_viewer_is_owner_or_fleet_manager(p_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or manager can view the driver roster.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(row ORDER BY row->>'vehicle_number'), '[]'::jsonb) INTO v_result FROM (
    SELECT jsonb_build_object(
      'vehicle_id', v.id, 'vehicle_number', v.vehicle_number, 'owner_name', v.owner_name, 'owner_mobile', v.owner_mobile, 'vehicle_type', v.vehicle_type,
      'fleet_staff_id', fs.id,
      'status', CASE WHEN active.id IS NOT NULL THEN 'on_trip' ELSE 'free' END,
      'active_route', CASE WHEN active.id IS NOT NULL THEN jsonb_build_object('origin', avr.origin, 'destination', avr.destination, 'started_at', active.started_at) ELSE NULL END,
      'free_at_station', CASE WHEN active.id IS NULL THEN COALESCE(last_run.city, home.origin) ELSE NULL END
    ) AS row
    FROM vehicles v
    LEFT JOIN fleet_staff fs ON fs.portal_user_id = v.portal_user_id AND fs.fleet_id = p_fleet_id
    LEFT JOIN LATERAL (
      SELECT rr.id, rr.started_at, rr.route_id FROM route_runs rr JOIN vehicle_routes vr2 ON vr2.id = rr.route_id
      WHERE vr2.vehicle_id = v.id AND rr.ended_at IS NULL ORDER BY rr.started_at DESC LIMIT 1
    ) active ON true
    LEFT JOIN vehicle_routes avr ON avr.id = active.route_id
    LEFT JOIN LATERAL (
      SELECT CASE WHEN rr.direction = 'outbound' THEN vr3.destination ELSE vr3.origin END AS city
      FROM route_runs rr JOIN vehicle_routes vr3 ON vr3.id = rr.route_id
      WHERE vr3.vehicle_id = v.id AND rr.ended_at IS NOT NULL ORDER BY rr.ended_at DESC LIMIT 1
    ) last_run ON true
    LEFT JOIN LATERAL (
      SELECT origin FROM vehicle_routes WHERE vehicle_id = v.id AND is_active ORDER BY created_at LIMIT 1
    ) home ON true
    WHERE v.fleet_id = p_fleet_id
  ) rows;
  RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.fleet_driver_profile(p_fleet_staff_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_fleet_id uuid; v_portal_user_id uuid; v_is_owner boolean; v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_result jsonb;
BEGIN
  SELECT fleet_id, portal_user_id INTO v_fleet_id, v_portal_user_id FROM fleet_staff WHERE id = p_fleet_staff_id;
  IF v_fleet_id IS NULL THEN RAISE EXCEPTION 'Driver not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT (fleet_viewer_is_owner_or_fleet_manager(v_fleet_id) OR v_portal_user_id = current_portal_user_id()) THEN
    RAISE EXCEPTION 'You can only view your own driver profile.' USING ERRCODE = 'P0001';
  END IF;
  v_is_owner := EXISTS (SELECT 1 FROM fleets f WHERE f.id = v_fleet_id AND f.owning_portal_user_id = current_portal_user_id());

  SELECT jsonb_build_object(
    'full_name', pu.full_name, 'mobile', pu.mobile, 'photo_url', fs.photo_url,
    'license_number', fs.license_number, 'license_expiry', fs.license_expiry,
    'license_status', CASE
      WHEN fs.license_expiry IS NULL THEN 'none'
      WHEN fs.license_expiry < v_today THEN 'expired'
      WHEN fs.license_expiry <= v_today + 30 THEN 'expiring_soon'
      ELSE 'valid' END,
    'cnic_number', CASE WHEN v_is_owner THEN fs.cnic_number ELSE NULL END,
    'home_terminal', (SELECT jsonb_build_object('id', fc.id, 'name', fc.name, 'city', fc.city) FROM fleet_counters fc WHERE fc.id = fs.home_terminal_id),
    'rating', (SELECT jsonb_build_object('average', round(avg(stars), 1), 'count', count(*)) FROM ratings WHERE target_party_type = 'portal_user' AND target_party_id = v_portal_user_id),
    'duty_shifts', COALESCE((SELECT jsonb_agg(jsonb_build_object(
      'vehicle_number', v.vehicle_number, 'route_label', vr.origin || ' → ' || vr.destination,
      'shift_start', ds.shift_start, 'shift_end', ds.shift_end
    ) ORDER BY ds.shift_start DESC) FROM (
      SELECT * FROM driver_duty_shifts WHERE fleet_staff_id = p_fleet_staff_id ORDER BY shift_start DESC LIMIT 15
    ) ds LEFT JOIN vehicles v ON v.id = ds.vehicle_id LEFT JOIN vehicle_routes vr ON vr.id = ds.route_id), '[]'::jsonb),
    'duty_hours_this_month', COALESCE((
      SELECT round(sum(extract(epoch FROM (COALESCE(shift_end, now()) - shift_start)) / 3600)::numeric, 1)
      FROM driver_duty_shifts WHERE fleet_staff_id = p_fleet_staff_id AND shift_start >= date_trunc('month', v_today)
    ), 0),
    'trips_count', (SELECT count(*) FROM driver_duty_shifts WHERE fleet_staff_id = p_fleet_staff_id AND shift_end IS NOT NULL)
  ) INTO v_result
  FROM fleet_staff fs JOIN portal_users pu ON pu.id = fs.portal_user_id
  WHERE fs.id = p_fleet_staff_id;

  RETURN v_result;
END;
$$;

-- H2, overnight order Dec 28: lookup_ride_booking_by_ticket/cancel_
-- ride_booking_by_ticket (1257) only ever matched ride_bookings.
-- passenger_mobile, which place_ride_booking only ever populates for a
-- THIRD-PARTY passenger (p_passenger_mobile explicitly passed) -- a
-- rider's own self-booking leaves that column NULL (their identity is
-- already known via portal_user_id while signed in). Typing your own
-- correct mobile number into the account-less lookup therefore always
-- came back "not found." Falls back to the booking's own portal_user's
-- profile mobile whenever passenger_mobile is NULL; no backfill of
-- existing rows needed since this re-derives it live on every call.
CREATE OR REPLACE FUNCTION public.lookup_ride_booking_by_ticket(p_ticket_no text, p_mobile text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  b ride_bookings%ROWTYPE; r vehicle_routes%ROWTYPE; v vehicles%ROWTYPE;
  v_has_tiers boolean; v_refund_pct_if_cancelled_now numeric := 100;
  v_departure timestamptz; v_hours_before numeric;
BEGIN
  SELECT rb.* INTO b FROM ride_bookings rb LEFT JOIN portal_users pu ON pu.id = rb.portal_user_id
  WHERE rb.ticket_no = trim(p_ticket_no)
    AND (rb.passenger_mobile = trim(p_mobile) OR (rb.passenger_mobile IS NULL AND pu.mobile = trim(p_mobile)));
  IF NOT FOUND THEN RAISE EXCEPTION 'No booking found for that ticket number and mobile number.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM vehicle_routes WHERE id = b.route_id;
  SELECT * INTO v FROM vehicles WHERE id = r.vehicle_id;

  IF b.status = 'confirmed' THEN
    v_departure := (b.travel_date + COALESCE(CASE WHEN b.direction = 'return' THEN r.return_departure_time ELSE r.departure_time END, '00:00'::time)) AT TIME ZONE 'Asia/Karachi';
    SELECT EXISTS(SELECT 1 FROM route_refund_tiers WHERE route_id = r.id) INTO v_has_tiers;
    IF v_has_tiers THEN
      v_hours_before := extract(epoch FROM (v_departure - now())) / 3600;
      v_refund_pct_if_cancelled_now := COALESCE(
        (SELECT refund_pct FROM route_refund_tiers WHERE route_id = r.id AND min_hours_before_departure <= v_hours_before ORDER BY min_hours_before_departure DESC LIMIT 1),
        0
      );
    ELSE
      v_refund_pct_if_cancelled_now := CASE WHEN r.departure_time IS NOT NULL AND v_departure - now() < interval '2 hours' THEN 0 ELSE 100 END;
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'booking_id', b.id, 'ticket_no', b.ticket_no, 'status', b.status, 'direction', b.direction,
    'origin', CASE WHEN b.direction = 'return' THEN r.destination ELSE r.origin END,
    'origin_ur', CASE WHEN b.direction = 'return' THEN r.destination_ur ELSE r.origin_ur END,
    'destination', CASE WHEN b.direction = 'return' THEN r.origin ELSE r.destination END,
    'destination_ur', CASE WHEN b.direction = 'return' THEN r.origin_ur ELSE r.destination_ur END,
    'departure_time', CASE WHEN b.direction = 'return' THEN r.return_departure_time ELSE r.departure_time END,
    'travel_date', b.travel_date, 'seats', b.seats, 'amount_pkr', b.total_amount_pkr,
    'passenger_name', b.passenger_name, 'boarded_at', b.boarded_at, 'dropped_off_at', b.dropped_off_at,
    'can_cancel', b.status NOT IN ('cancelled', 'rejected') AND b.boarded_at IS NULL,
    'refund_pct_if_cancelled_now', CASE WHEN b.status = 'confirmed' THEN v_refund_pct_if_cancelled_now ELSE NULL END,
    'refund_pct', b.refund_pct, 'refund_amount_pkr', b.refund_amount_pkr, 'cancellation_reason', b.cancellation_reason,
    'has_refund_tiers', COALESCE(v_has_tiers, false)
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_ride_booking_by_ticket(p_ticket_no text, p_mobile text, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  b ride_bookings%ROWTYPE; r vehicle_routes%ROWTYPE; v vehicles%ROWTYPE;
  v_departure timestamptz; v_within_cutoff boolean; v_late boolean := false; v_is_ghost boolean := false;
  v_escalation_min numeric; v_reversal_id uuid; v_refund_pct numeric := 100; v_hours_before numeric;
  v_has_tiers boolean; v_had_payment boolean;
BEGIN
  SELECT rb.* INTO b FROM ride_bookings rb LEFT JOIN portal_users pu ON pu.id = rb.portal_user_id
  WHERE rb.ticket_no = trim(p_ticket_no)
    AND (rb.passenger_mobile = trim(p_mobile) OR (rb.passenger_mobile IS NULL AND pu.mobile = trim(p_mobile)))
  FOR UPDATE OF rb;
  IF NOT FOUND THEN RAISE EXCEPTION 'No booking found for that ticket number and mobile number.' USING ERRCODE = 'P0001'; END IF;
  IF b.status = 'cancelled' THEN RAISE EXCEPTION 'This booking is already cancelled.' USING ERRCODE = 'P0001'; END IF;
  IF b.status = 'rejected' THEN RAISE EXCEPTION 'This booking was already declined.' USING ERRCODE = 'P0001'; END IF;
  IF b.boarded_at IS NOT NULL THEN RAISE EXCEPTION 'This booking has already boarded and can''t be cancelled.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM vehicle_routes WHERE id = b.route_id;
  SELECT * INTO v FROM vehicles WHERE id = r.vehicle_id;

  v_had_payment := NOT (b.announced_method = 'pay_at_boarding' AND b.fare_collected_at IS NULL);

  IF b.route_id IS NOT NULL AND b.direction = 'outbound' THEN
    SELECT COALESCE(value::numeric, 45) INTO v_escalation_min FROM site_settings WHERE key = 'ghost_departure_escalation_minutes' LIMIT 1;
    SELECT true INTO v_is_ghost FROM route_day_delays
      WHERE route_id = b.route_id AND travel_date = b.travel_date AND direction = 'outbound'
        AND auto_detected AND pre_departure AND delay_minutes >= v_escalation_min
      LIMIT 1;
  END IF;

  IF b.status = 'confirmed' AND NOT COALESCE(v_is_ghost, false) THEN
    v_departure := (b.travel_date + COALESCE(CASE WHEN b.direction = 'return' THEN r.return_departure_time ELSE r.departure_time END, '00:00'::time)) AT TIME ZONE 'Asia/Karachi';
    SELECT EXISTS(SELECT 1 FROM route_refund_tiers WHERE route_id = r.id) INTO v_has_tiers;
    IF v_has_tiers THEN
      v_hours_before := extract(epoch FROM (v_departure - now())) / 3600;
      v_refund_pct := COALESCE(
        (SELECT refund_pct FROM route_refund_tiers WHERE route_id = r.id AND min_hours_before_departure <= v_hours_before ORDER BY min_hours_before_departure DESC LIMIT 1),
        0
      );
      v_late := v_refund_pct < 100;
    ELSE
      v_within_cutoff := r.departure_time IS NOT NULL AND v_departure - now() < interval '2 hours';
      v_late := v_within_cutoff;
      v_refund_pct := CASE WHEN v_late THEN 0 ELSE 100 END;
    END IF;
  END IF;

  IF b.status = 'confirmed' AND v_refund_pct > 0 THEN
    IF b.commission_voucher_id IS NOT NULL THEN
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name, reverses_voucher_id, reversal_reason)
      SELECT system, voucher_type, (now() AT TIME ZONE 'Asia/Karachi')::date,
        (CASE WHEN v_refund_pct < 100 THEN round(v_refund_pct) || '% reversal of ' ELSE 'Reversal of ' END) || voucher_no || ' — ride booking cancelled (ticket lookup): ' || COALESCE(trim(p_reason), 'no reason given'),
        round(amount_pkr * v_refund_pct / 100, 2), to_account_id, from_account_id, party_name, id,
        COALESCE(trim(p_reason), 'Ride booking cancelled') || CASE WHEN v_refund_pct < 100 THEN ' (' || round(v_refund_pct) || '% refund)' ELSE '' END
      FROM vouchers WHERE id = b.commission_voucher_id
      RETURNING id INTO v_reversal_id;
      IF v_refund_pct = 100 THEN
        UPDATE vouchers SET reversed_by_voucher_id = v_reversal_id WHERE id = b.commission_voucher_id;
      END IF;
    END IF;
    IF b.gross_voucher_id IS NOT NULL THEN
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name, reverses_voucher_id, reversal_reason)
      SELECT system, voucher_type, (now() AT TIME ZONE 'Asia/Karachi')::date,
        (CASE WHEN v_refund_pct < 100 THEN round(v_refund_pct) || '% reversal of ' ELSE 'Reversal of ' END) || voucher_no || ' — ride booking cancelled (ticket lookup): ' || COALESCE(trim(p_reason), 'no reason given'),
        round(amount_pkr * v_refund_pct / 100, 2), to_account_id, from_account_id, party_name, id,
        COALESCE(trim(p_reason), 'Ride booking cancelled') || CASE WHEN v_refund_pct < 100 THEN ' (' || round(v_refund_pct) || '% refund)' ELSE '' END
      FROM vouchers WHERE id = b.gross_voucher_id
      RETURNING id INTO v_reversal_id;
      IF v_refund_pct = 100 THEN
        UPDATE vouchers SET reversed_by_voucher_id = v_reversal_id WHERE id = b.gross_voucher_id;
      END IF;
    END IF;
  END IF;

  UPDATE ride_bookings SET status = 'cancelled', cancelled_at = now(), cancelled_by_portal_user_id = NULL,
    cancellation_reason = COALESCE(trim(p_reason), CASE WHEN v_is_ghost THEN 'Bus never departed' ELSE NULL END), is_late_cancellation = v_had_payment AND v_late,
    refund_pct = CASE WHEN b.status = 'confirmed' AND v_had_payment THEN v_refund_pct ELSE NULL END,
    refund_amount_pkr = CASE WHEN b.status = 'confirmed' AND v_had_payment THEN round(b.total_amount_pkr * v_refund_pct / 100, 2) ELSE NULL END
  WHERE id = b.id;
  DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = b.id;
  DELETE FROM ride_booking_catch_locations WHERE ride_booking_id = b.id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
  SELECT rec.portal_user_id, 'ride_booking_cancelled', 'A rider cancelled', 'ایک مسافر نے بکنگ منسوخ کر دی',
    'A seat booking for ' || r.origin || ' → ' || r.destination || ' on ' || to_char(b.travel_date, 'DD Mon YYYY') || ' was cancelled (via ticket lookup)'
      || (CASE WHEN NOT v_had_payment THEN ' (nothing had been paid — no refund).' WHEN v_is_ghost THEN ' (the route never departed).' WHEN v_late AND v_refund_pct = 0 THEN ' (late — no refund).' WHEN v_late THEN ' (late — ' || round(v_refund_pct) || '% refund).' ELSE '.' END),
    to_char(b.travel_date, 'DD Mon YYYY') || ' کو ' || COALESCE(r.origin_ur, r.origin) || ' سے ' || COALESCE(r.destination_ur, r.destination) || ' کی ایک نشست کی بکنگ منسوخ کر دی گئی (ٹکٹ تلاش کے ذریعے)'
      || (CASE WHEN NOT v_had_payment THEN ' (کچھ ادا نہیں کیا گیا تھا — کوئی واپسی نہیں)۔' WHEN v_is_ghost THEN ' (سفر کبھی روانہ نہیں ہوا)۔' WHEN v_late AND v_refund_pct = 0 THEN ' (تاخیر سے — کوئی واپسی نہیں)۔' WHEN v_late THEN ' (تاخیر سے — ' || round(v_refund_pct) || '% واپسی)۔' ELSE '۔' END),
    '/portal/fleet/bookings?route=' || r.id, v.tenant_id
  FROM fleet_ops_recipients(r.id) rec;

  RETURN jsonb_build_object('status', 'cancelled', 'was_late', v_had_payment AND v_late, 'refund_pct', CASE WHEN v_had_payment THEN v_refund_pct ELSE NULL END, 'reversed', b.status = 'confirmed' AND v_refund_pct > 0 AND v_had_payment);
END;
$function$;

-- route_departure_chalan (latest: 1285) never listed a reserved_unpaid
-- rider on the manifest at all -- they'd be standing at the terminal
-- with a real ticket and staff would have no record of them. Only the
-- app-booking passenger-list arm (rb.status) changes; the cash-
-- collected sum below it is untouched -- it already correctly counts
-- a pay-at-boarding fare only once fare_collected_at is actually set,
-- so an unpaid hold already contributes zero there, as it should.
create or replace function route_departure_chalan(p_route_id uuid, p_travel_date date default null::date, p_direction character varying default null::character varying)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
DECLARE
  v_date date := COALESCE(p_travel_date, (now() AT TIME ZONE 'Asia/Karachi')::date);
  v_direction varchar := COALESCE(p_direction, 'outbound');
  v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE;
  v_run route_runs%ROWTYPE;
  v_result jsonb;
  v_cash_collected numeric;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;
  IF NOT (is_route_administrator(p_route_id) OR is_route_operator(p_route_id) OR is_terminal_incharge_or_admin(route_origin_counter_id(p_route_id))) THEN
    RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_run FROM route_runs WHERE route_id = p_route_id AND direction = v_direction AND (started_at AT TIME ZONE 'Asia/Karachi')::date = v_date ORDER BY started_at DESC LIMIT 1;

  SELECT COALESCE(SUM(amt), 0) INTO v_cash_collected FROM (
    SELECT CASE WHEN mb.payment_method = 'cash' THEN mb.total_amount_pkr ELSE 0 END AS amt
    FROM manual_ride_bookings mb
    WHERE mb.route_id = p_route_id AND mb.travel_date = v_date AND mb.direction = v_direction AND mb.status IN ('confirmed', 'no_show')
    UNION ALL
    SELECT CASE
      WHEN rb.announced_method = 'cash' THEN rb.total_amount_pkr
      WHEN rb.announced_method = 'pay_at_boarding' AND rb.fare_collected_at IS NOT NULL THEN rb.total_amount_pkr
      ELSE 0
    END AS amt
    FROM ride_bookings rb
    WHERE rb.route_id = p_route_id AND rb.travel_date = v_date AND rb.direction = v_direction AND NOT rb.is_mid_route_catch
      AND rb.status IN ('confirmed', 'no_show')
  ) cash;

  WITH rows AS (
    SELECT
      mb.id, 'manual'::varchar AS source, mb.passenger_name, mb.passenger_mobile, mb.seats, mb.total_amount_pkr AS amount,
      mb.payment_method, mb.status = 'confirmed' AS is_confirmed, mb.board_stop_id, mb.counter_id,
      mb.boarded_at, mb.dropped_off_at, mb.status,
      (SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.manual_ride_booking_id = mb.id) AS seat_numbers,
      (SELECT array_agg(coalesce(sn.gender, mbp.gender) ORDER BY sn.seat_number)
         FROM ride_booking_seat_numbers sn LEFT JOIN manual_ride_booking_passengers mbp ON mbp.manual_ride_booking_id = sn.manual_ride_booking_id AND mbp.seat_number = sn.seat_number
         WHERE sn.manual_ride_booking_id = mb.id) AS seat_genders
    FROM manual_ride_bookings mb
    WHERE mb.route_id = p_route_id AND mb.travel_date = v_date AND mb.status IN ('confirmed', 'no_show')
      AND mb.direction = v_direction
    UNION ALL
    SELECT
      rb.id, 'app'::varchar AS source, COALESCE(rb.passenger_name, pu.full_name) AS passenger_name, COALESCE(rb.passenger_mobile, pu.mobile) AS passenger_mobile, rb.seats, rb.total_amount_pkr AS amount,
      rb.announced_method, rb.status = 'confirmed' AS is_confirmed, rb.board_stop_id, NULL::uuid AS counter_id,
      rb.boarded_at, rb.dropped_off_at, rb.status,
      (SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.ride_booking_id = rb.id) AS seat_numbers,
      (SELECT array_agg(sn.gender ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.ride_booking_id = rb.id) AS seat_genders
    FROM ride_bookings rb JOIN portal_users pu ON pu.id = rb.portal_user_id
    WHERE rb.route_id = p_route_id AND rb.travel_date = v_date AND rb.status IN ('announced', 'confirmed', 'reserved_unpaid') AND NOT rb.is_mid_route_catch
      AND rb.direction = v_direction
  ),
  onboard AS (
    SELECT jsonb_build_object('id', id, 'source', source, 'passenger_name', passenger_name, 'passenger_mobile', passenger_mobile,
      'seats', seats, 'seat_numbers', seat_numbers, 'seat_genders', seat_genders, 'amount', amount, 'payment_method', payment_method, 'is_confirmed', is_confirmed,
      'boarded_at', boarded_at, 'dropped_off_at', dropped_off_at, 'status', status, 'counter_id', counter_id) AS row
    FROM rows WHERE board_stop_id IS NULL
  ),
  next_stop AS (
    SELECT rs.label, rs.stop_order, jsonb_build_object('id', rows.id, 'source', rows.source, 'passenger_name', rows.passenger_name, 'passenger_mobile', rows.passenger_mobile,
      'seats', rows.seats, 'seat_numbers', rows.seat_numbers, 'seat_genders', rows.seat_genders, 'amount', rows.amount, 'payment_method', rows.payment_method, 'is_confirmed', rows.is_confirmed,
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
    'cash_collected_pkr', v_cash_collected,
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
    ),
    'adjacency_warnings', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('seat_a', LEAST(seat_number, other_seat_number), 'seat_b', GREATEST(seat_number, other_seat_number))), '[]'::jsonb)
      FROM route_seat_adjacency_conflicts(p_route_id, v_date, v_direction)
    )
  ) INTO v_result;

  RETURN v_result;
END;
$function$;

-- my_vehicle_route_bookings (922) never returned direction/departure
-- time at all -- the owner/staff "Bookings" list had no way to compute
-- a reserved_unpaid hold's "expires <time>" without it.
CREATE OR REPLACE FUNCTION my_vehicle_route_bookings(p_vehicle_id uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', rb.id, 'status', rb.status, 'total_amount_pkr', rb.total_amount_pkr, 'seats', rb.seats,
    'travel_date', rb.travel_date, 'rejected_reason', rb.rejected_reason, 'seat_accepted_at', rb.seat_accepted_at,
    'passenger_name', COALESCE(pu.display_name, pu.full_name),
    'passenger_mobile', pu.mobile,
    'origin', vr.origin, 'origin_ur', vr.origin_ur, 'destination', vr.destination, 'destination_ur', vr.destination_ur,
    'direction', rb.direction, 'departure_time', vr.departure_time, 'return_departure_time', vr.return_departure_time
  ) ORDER BY rb.created_at DESC), '[]'::jsonb)
  FROM ride_bookings rb
  JOIN vehicle_routes vr ON vr.id = rb.route_id
  LEFT JOIN portal_users pu ON pu.id = rb.portal_user_id
  WHERE vr.vehicle_id = p_vehicle_id AND can_manage_vehicle(p_vehicle_id)
  LIMIT 20;
$$;
REVOKE ALL ON FUNCTION my_vehicle_route_bookings(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION my_vehicle_route_bookings(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.run_unpaid_hold_release_sweep()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE r record;
BEGIN
  -- 60-minute warning, once per booking.
  FOR r IN
    SELECT b.id, b.ticket_no, b.portal_user_id,
      (CASE WHEN b.direction = 'return' THEN (b.travel_date + vr.return_departure_time) ELSE (b.travel_date + vr.departure_time) END) AT TIME ZONE 'Asia/Karachi' AS departure_ts
    FROM ride_bookings b JOIN vehicle_routes vr ON vr.id = b.route_id
    WHERE b.status = 'reserved_unpaid' AND b.unpaid_hold_reminder_sent_at IS NULL
  LOOP
    IF r.departure_ts IS NOT NULL AND now() >= r.departure_ts - interval '60 minutes' AND now() < r.departure_ts - interval '30 minutes' THEN
      UPDATE ride_bookings SET unpaid_hold_reminder_sent_at = now() WHERE id = r.id;
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
      VALUES (r.portal_user_id, 'ride_booking_unpaid_hold_expiring',
        'Pay now — your seat hold expires soon', 'ابھی ادائیگی کریں — آپ کی نشست کی مہلت جلد ختم ہو رہی ہے',
        'Ticket ' || r.ticket_no || ': this seat releases in 30 minutes unless you pay at boarding or the driver marks it collected.',
        'ٹکٹ ' || r.ticket_no || ': اگر سوار ہوتے وقت ادائیگی نہ ہوئی یا ڈرائیور نے وصولی کا نشان نہ لگایا تو یہ نشست 30 منٹ میں خالی ہو جائے گی۔',
        '/portal/marketplace/trips');
    END IF;
  END LOOP;

  -- Release at 30 minutes before departure.
  FOR r IN
    SELECT b.id, b.ticket_no, b.portal_user_id, b.route_id, b.seats, vr.tenant_id, vr.origin, vr.destination,
      (CASE WHEN b.direction = 'return' THEN (b.travel_date + vr.return_departure_time) ELSE (b.travel_date + vr.departure_time) END) AT TIME ZONE 'Asia/Karachi' AS departure_ts
    FROM ride_bookings b JOIN vehicle_routes vr ON vr.id = b.route_id
    WHERE b.status = 'reserved_unpaid'
  LOOP
    IF r.departure_ts IS NOT NULL AND now() >= r.departure_ts - interval '30 minutes' THEN
      UPDATE ride_bookings SET status = 'cancelled', cancelled_at = now(), cancellation_reason = 'Unpaid pay-at-boarding hold auto-released 30 minutes before departure'
      WHERE id = r.id;
      -- H1 fix: free the seat lock -- assert_seat_segment_free checks
      -- this table directly, with no join back to booking status, so
      -- leaving the row behind kept the seat unavailable forever.
      DELETE FROM ride_booking_seat_numbers WHERE ride_booking_id = r.id;
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
      VALUES (r.portal_user_id, 'ride_booking_unpaid_hold_released',
        'Unpaid seat hold released', 'غیر ادا شدہ نشست خالی کر دی گئی',
        'Ticket ' || r.ticket_no || ' on ' || r.origin || ' → ' || r.destination || ' was released because it was never paid.',
        'ٹکٹ ' || r.ticket_no || ' (' || r.origin || ' → ' || r.destination || ') خالی کر دیا گیا کیونکہ ادائیگی نہیں ہوئی۔',
        '/portal/marketplace/trips');
      INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link, tenant_id)
      SELECT rec.portal_user_id, 'route_unpaid_hold_released', 'Unpaid hold released', 'غیر ادا شدہ نشست خالی',
        r.seats || ' seat(s), ticket ' || r.ticket_no || ', released unpaid 30 minutes before departure.',
        r.seats || ' نشست(یں)، ٹکٹ ' || r.ticket_no || '، ادائیگی نہ ہونے پر روانگی سے 30 منٹ پہلے خالی کر دی گئیں۔',
        '/portal/fleet/bookings?route=' || r.route_id, r.tenant_id
      FROM fleet_ops_recipients(r.route_id) rec;
    END IF;
  END LOOP;
END;
$function$;
REVOKE ALL ON FUNCTION public.run_unpaid_hold_release_sweep() FROM PUBLIC, anon, authenticated;

-- H5, overnight order Dec 28: route_onboard_roster hardcoded
-- rb.direction = 'outbound' / mb.direction = 'outbound' in both UNION
-- arms, with no direction parameter at all -- on a return-leg trip the
-- drive app's "onboard now" roster always read empty/undercounted no
-- matter who had actually boarded, while the Trip tab's own
-- Confirmed/Unconfirmed stat (route_departure_chalan, called with the
-- real p_direction) correctly reflected the return-leg bookings. Adds
-- p_direction with an 'outbound' default so every existing caller that
-- doesn't pass it keeps today's exact behavior.
CREATE OR REPLACE FUNCTION route_onboard_roster(p_route_id uuid, p_direction text DEFAULT 'outbound') RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
BEGIN
  IF NOT (is_route_owner(p_route_id) OR is_route_operator(p_route_id)) THEN RETURN '[]'::jsonb; END IF;
  RETURN (
    SELECT COALESCE(jsonb_agg(row ORDER BY row->>'name'), '[]'::jsonb) FROM (
      SELECT jsonb_build_object(
        'source', 'ride_booking', 'id', rb.id, 'name', pu.full_name, 'mobile', pu.mobile, 'seats', rb.seats,
        'alight_stop_id', rb.alight_stop_id,
        'alight_label', CASE WHEN s.counter_id IS NOT NULL THEN fc.name || ' · ' || fc.city ELSE s.label END,
        'alight_lat', s.lat, 'alight_lng', s.lng,
        'alight_request_lat', rb.alight_request_lat, 'alight_request_lng', rb.alight_request_lng, 'alight_requested_at', rb.alight_requested_at,
        'is_mid_route_catch', rb.is_mid_route_catch, 'boarded_at', rb.boarded_at,
        'announced_method', rb.announced_method, 'fare_collected_at', rb.fare_collected_at, 'total_amount_pkr', rb.total_amount_pkr
      ) AS row
      FROM ride_bookings rb
      JOIN portal_users pu ON pu.id = rb.portal_user_id
      LEFT JOIN route_stops s ON s.id = rb.alight_stop_id
      LEFT JOIN fleet_counters fc ON fc.id = s.counter_id
      WHERE rb.route_id = p_route_id AND rb.travel_date = v_today AND rb.direction = p_direction
        AND rb.status IN ('announced', 'confirmed') AND rb.boarded_at IS NOT NULL AND rb.dropped_off_at IS NULL

      UNION ALL

      SELECT jsonb_build_object(
        'source', 'manual', 'id', mb.id, 'name', mb.passenger_name, 'mobile', mb.passenger_mobile, 'seats', mb.seats,
        'alight_stop_id', mb.alight_stop_id,
        'alight_label', CASE WHEN s2.counter_id IS NOT NULL THEN fc2.name || ' · ' || fc2.city ELSE s2.label END,
        'alight_lat', s2.lat, 'alight_lng', s2.lng,
        'alight_request_lat', NULL, 'alight_request_lng', NULL, 'alight_requested_at', NULL,
        'is_mid_route_catch', false, 'boarded_at', mb.boarded_at,
        'announced_method', NULL, 'fare_collected_at', NULL, 'total_amount_pkr', NULL
      ) AS row
      FROM manual_ride_bookings mb
      LEFT JOIN route_stops s2 ON s2.id = mb.alight_stop_id
      LEFT JOIN fleet_counters fc2 ON fc2.id = s2.counter_id
      WHERE mb.route_id = p_route_id AND mb.travel_date = v_today AND mb.direction = p_direction
        AND mb.status = 'confirmed' AND mb.boarded_at IS NOT NULL AND mb.dropped_off_at IS NULL
    ) combined
  );
END;
$$;

-- H8, overnight order Dec 28: "0/4 stops" showed with only 3 stops
-- actually listed. route_stops has carried an explicit stop_order=0
-- bookend row for the route's own origin since before this COUNT(*)+1
-- was written (chalan/page.tsx's own 5.9/Dec-24-review S7 comment
-- confirms route_stops "always carries the origin itself as a
-- stop_order=0 bookend row" and filters it out of sequencedStops for
-- exactly that reason) -- COUNT(*) already counts that bookend row,
-- so the +1 double-counted the origin, always reporting one more
-- total stop than this route actually has.
CREATE OR REPLACE FUNCTION route_master_trip_challan(p_route_id uuid, p_travel_date date, p_direction varchar DEFAULT 'outbound') RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_route vehicle_routes%ROWTYPE; v_run route_runs%ROWTYPE;
  v_revenue decimal; v_expenses decimal; v_advances decimal; v_handovers decimal;
  v_result jsonb;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_manage_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v_run FROM route_runs WHERE route_id = p_route_id AND direction = p_direction
    AND (started_at AT TIME ZONE 'Asia/Karachi')::date = p_travel_date ORDER BY started_at DESC LIMIT 1;

  SELECT
    COALESCE((SELECT SUM(total_amount_pkr) FROM manual_ride_bookings
      WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction AND status IN ('confirmed', 'no_show')), 0)
    + COALESCE((SELECT SUM(total_amount_pkr) FROM ride_bookings
      WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction AND status IN ('announced', 'confirmed') AND NOT is_mid_route_catch), 0)
  INTO v_revenue;

  SELECT COALESCE(SUM(amount_pkr), 0) INTO v_expenses FROM vehicle_expenses WHERE route_run_id = v_run.id;
  SELECT COALESCE(SUM(driver_advance_pkr), 0) INTO v_advances FROM route_stop_challans WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction;
  SELECT COALESCE(SUM(amount_pkr), 0) INTO v_handovers FROM route_driver_cash_handovers WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction AND status = 'confirmed';

  SELECT jsonb_build_object(
    'route_id', p_route_id, 'travel_date', p_travel_date, 'direction', p_direction,
    'origin', v_route.origin, 'destination', v_route.destination,
    'run_started_at', v_run.started_at, 'run_ended_at', v_run.ended_at,
    'stop_challans', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'id', sc.id, 'stop_id', sc.stop_id, 'stop_label', rs.label, 'terminal_city', fc.city, 'terminal_name', fc.name,
        'expected_count', sc.expected_count, 'boarded_count', sc.boarded_count, 'no_show_count', sc.no_show_count,
        'cash_collected_pkr', sc.cash_collected_pkr, 'digital_collected_pkr', sc.digital_collected_pkr,
        'driver_advance_pkr', sc.driver_advance_pkr, 'other_cash_pkr', sc.other_cash_pkr, 'note', sc.note, 'closed_at', sc.closed_at
      ) ORDER BY COALESCE(rs.stop_order, -1)), '[]'::jsonb)
      FROM route_stop_challans sc
      LEFT JOIN route_stops rs ON rs.id = sc.stop_id
      LEFT JOIN fleet_counters fc ON fc.id = rs.counter_id
      WHERE sc.route_id = p_route_id AND sc.travel_date = p_travel_date AND sc.direction = p_direction
    ),
    'total_stops', (SELECT COUNT(*) FROM route_stops WHERE route_id = p_route_id),
    'closed_stops', (SELECT COUNT(*) FROM route_stop_challans WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction),
    'revenue_pkr', v_revenue,
    'expenses_pkr', v_expenses,
    'driver_advances_pkr', v_advances,
    'driver_handovers_pkr', v_handovers,
    'driver_cash_float_pkr', v_advances - v_handovers,
    'net_result_pkr', v_revenue - v_expenses,
    'handovers', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('id', h.id, 'amount_pkr', h.amount_pkr, 'received_by_counter_id', h.received_by_counter_id,
        'counter_city', fc.city, 'note', h.note, 'status', h.status, 'created_at', h.created_at) ORDER BY h.created_at), '[]'::jsonb)
      FROM route_driver_cash_handovers h LEFT JOIN fleet_counters fc ON fc.id = h.received_by_counter_id
      WHERE h.route_id = p_route_id AND h.travel_date = p_travel_date AND h.direction = p_direction
    )
  ) INTO v_result;

  RETURN v_result;
END;
$$;

-- Part I (removal list), overnight order Dec 28: "move amenities off
-- routes onto the bus record itself". vehicle_routes.amenities (886)
-- predates vehicles' own, richer amenity model (has_ac/has_wifi/
-- has_charging/has_toilet/is_sleeper/seat_layout/other_features,
-- 1206) which BusDetailView/RiderBusProfileView already edit and
-- display live -- amenities are a fact about the physical bus, not
-- about any one scheduled route it happens to run, and a bus running
-- two routes could disagree with itself under the old model. Backfill
-- only the 4 exact matches (ac/wifi/charging/toilet) from any route
-- the vehicle runs, OR'd in (never turning an existing true back to
-- false). meal/tv/water have no equivalent in vehicles' own
-- FEATURE_KEYS other_features list (reading_light/cctv/curtains/
-- blanket/water_bottle/entertainment_screen/music_system/
-- first_aid_kit) -- forcing them in as raw strings would render as an
-- untranslated key forever, worse than not showing them; left for an
-- owner to re-tick by hand, noted in the morning report.
UPDATE vehicles v SET
  has_ac = v.has_ac OR EXISTS (SELECT 1 FROM vehicle_routes r WHERE r.vehicle_id = v.id AND 'ac' = ANY(r.amenities)),
  has_wifi = v.has_wifi OR EXISTS (SELECT 1 FROM vehicle_routes r WHERE r.vehicle_id = v.id AND 'wifi' = ANY(r.amenities)),
  has_charging = v.has_charging OR EXISTS (SELECT 1 FROM vehicle_routes r WHERE r.vehicle_id = v.id AND 'charging' = ANY(r.amenities)),
  has_toilet = v.has_toilet OR EXISTS (SELECT 1 FROM vehicle_routes r WHERE r.vehicle_id = v.id AND 'toilet' = ANY(r.amenities))
WHERE EXISTS (SELECT 1 FROM vehicle_routes r WHERE r.vehicle_id = v.id AND r.amenities != '{}');

DROP FUNCTION IF EXISTS set_route_amenities(uuid, varchar[]);
ALTER TABLE vehicle_routes DROP COLUMN IF EXISTS amenities;

-- Found live while verifying Part I (not part of the overnight order
-- itself, but a real counter-sale-blocking bug hit while re-running
-- the existing L2 test): route_fare_quote's own terminal_zone branch
-- was given a null-board/alight-stop fallback to the route's own
-- first/last stop in migration 1222 (to match place_ride_booking's
-- existing behavior for a normal full-route booking), but the
-- stop_pair branch right below it was never given the same fallback
-- -- it still hard-rejects with "Pick a real board stop on this
-- route." record_manual_booking's own EXCEPTION WHEN OTHERS swallows
-- that into a generic "usual fare couldn't be calculated", so a
-- counter-staff selling a normal, no-stops-picked full-route ticket
-- on any stop_pair-mode route (confirmed live: PK_ROUTE_PESHAWAR_KHI)
-- could never pass fare validation at all.
CREATE OR REPLACE FUNCTION public.route_fare_quote(p_route_id uuid, p_board_stop_id uuid, p_alight_stop_id uuid, p_seats integer, p_is_round_trip boolean DEFAULT false)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_route vehicle_routes%ROWTYPE; v_from route_stops%ROWTYPE; v_to route_stops%ROWTYPE;
  v_pair_fare numeric; v_fare_per_seat numeric; v_distance_km numeric; v_mid_rate numeric;
  v_discount_pct numeric := 0; v_total numeric;
  v_board_city varchar; v_alight_city varchar;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;

  IF v_route.fare_mode = 'terminal_zone' THEN
    v_board_city := CASE WHEN p_board_stop_id IS NOT NULL THEN (SELECT fc.city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.id = p_board_stop_id)
      ELSE (SELECT fc.city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.route_id = p_route_id ORDER BY rs.stop_order ASC LIMIT 1) END;
    v_alight_city := CASE WHEN p_alight_stop_id IS NOT NULL THEN (SELECT fc.city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.id = p_alight_stop_id)
      ELSE (SELECT fc.city FROM route_stops rs JOIN fleet_counters fc ON fc.id = rs.counter_id WHERE rs.route_id = p_route_id ORDER BY rs.stop_order DESC LIMIT 1) END;
    IF v_board_city IS NULL OR v_alight_city IS NULL THEN RAISE EXCEPTION 'Pick real terminal stops on this route.' USING ERRCODE = 'P0001'; END IF;
    v_fare_per_seat := route_zone_fare_by_city(p_route_id, v_board_city, v_alight_city);
  ELSIF v_route.fare_mode = 'fixed' THEN
    v_fare_per_seat := COALESCE(v_route.fare_per_seat_pkr, 0);
  ELSIF v_route.fare_mode = 'stop_pair' THEN
    IF p_board_stop_id IS NOT NULL THEN
      SELECT * INTO v_from FROM route_stops WHERE id = p_board_stop_id AND route_id = p_route_id;
      IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real board stop on this route.' USING ERRCODE = 'P0001'; END IF;
    ELSE
      SELECT * INTO v_from FROM route_stops WHERE route_id = p_route_id ORDER BY stop_order ASC LIMIT 1;
      IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real board stop on this route.' USING ERRCODE = 'P0001'; END IF;
    END IF;
    IF p_alight_stop_id IS NOT NULL THEN
      SELECT * INTO v_to FROM route_stops WHERE id = p_alight_stop_id AND route_id = p_route_id;
      IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real alight stop on this route.' USING ERRCODE = 'P0001'; END IF;
    ELSE
      SELECT * INTO v_to FROM route_stops WHERE route_id = p_route_id ORDER BY stop_order DESC LIMIT 1;
      IF NOT FOUND THEN RAISE EXCEPTION 'Pick a real alight stop on this route.' USING ERRCODE = 'P0001'; END IF;
    END IF;

    SELECT fare_pkr INTO v_pair_fare FROM route_stop_fares
      WHERE route_id = p_route_id AND from_stop_id = LEAST(v_from.id, v_to.id) AND to_stop_id = GREATEST(v_from.id, v_to.id);

    IF v_pair_fare IS NOT NULL THEN
      v_fare_per_seat := v_pair_fare;
    ELSE
      v_distance_km := haversine_km(v_from.lat, v_from.lng, v_to.lat, v_to.lng);
      v_mid_rate := (COALESCE(v_route.fare_per_km_min_pkr, 0) + COALESCE(v_route.fare_per_km_max_pkr, 0)) / 2;
      v_fare_per_seat := round(v_distance_km * v_mid_rate);
    END IF;
  ELSE
    RAISE EXCEPTION 'This route does not support a fare quote.' USING ERRCODE = 'P0001';
  END IF;

  IF p_is_round_trip THEN v_discount_pct := v_route.round_trip_discount_pct; END IF;
  v_total := round(p_seats * v_fare_per_seat * (1 - v_discount_pct / 100));

  RETURN jsonb_build_object('fare_per_seat_pkr', v_fare_per_seat, 'discount_pct', v_discount_pct, 'total_pkr', v_total);
END;
$function$;
