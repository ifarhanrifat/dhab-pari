-- Items 7, 8 of the deferred 15-item fix list (Dec 24).
--
-- Item 7: the booking list already had seat numbers, status, boarding
-- stop, and ticket numbers in its data (fleet_search_bookings already
-- selected all of it) -- the gaps were in the render (bookings/page.tsx,
-- this migration's frontend half) and in fleet_search_bookings itself
-- having no way to scope to one trip at all, so staff viewing a specific
-- departure's bookings saw every other bus's bookings for the day too.
--
-- Item 8: covered mostly in the ManualTicketDocument frontend rewrite
-- (Urdu via the shared docTranslations system, bus plate not driver
-- name, payment-method mapping, no-seconds time, one support number).
-- This migration adds discount_pct/discount_value to
-- fleet_search_bookings' manual-source rows so a reprint can show the
-- same discount a fresh ticket would.
--
-- Found applying this (twice over): fleet_search_bookings already had
-- the exact same overload problem migration 1165 caused and then fixed
-- for record_manual_booking -- two live versions (3-param and 4-param),
-- left over from whenever p_status was added. The frontend always sends
-- p_status so it was never ambiguous in practice. Dropped the stale
-- 3-param signature below -- then, verifying this migration live,
-- caught that adding p_route_id as a 5th parameter to the 4-param
-- version via plain CREATE OR REPLACE made the exact same mistake all
-- over again: it left the old 4-param version in place and added a
-- third overload next to it, instead of replacing it. Both old
-- signatures are dropped now.

DROP FUNCTION IF EXISTS public.fleet_search_bookings(uuid, text, date);
DROP FUNCTION IF EXISTS public.fleet_search_bookings(uuid, text, date, text);

CREATE OR REPLACE FUNCTION public.fleet_search_bookings(p_fleet_id uuid, p_query text DEFAULT NULL::text, p_travel_date date DEFAULT NULL::date, p_status text DEFAULT NULL::text, p_route_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_result jsonb; v_q text := nullif(trim(coalesce(p_query, '')), '');
BEGIN
  IF NOT (EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id())) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(row ORDER BY row->>'travel_date' DESC), '[]'::jsonb) INTO v_result FROM (
    SELECT jsonb_build_object(
      'id', mb.id, 'source', 'manual', 'passenger_name', mb.passenger_name, 'passenger_mobile', mb.passenger_mobile,
      'route_id', mb.route_id, 'origin', vr.origin, 'destination', vr.destination, 'owner_name', v.owner_name,
      'travel_date', mb.travel_date, 'seats', mb.seats, 'amount_pkr', mb.total_amount_pkr,
      'status', mb.status, 'payment_method', mb.payment_method, 'counter_id', mb.counter_id,
      'vehicle_id', v.id, 'is_van_kind', vc.vehicle_kind = 'van', 'total_seats', v.total_seats, 'is_sleeper', v.is_sleeper,
      'seat_numbers', (SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.manual_ride_booking_id = mb.id),
      'ticket_no', mb.ticket_no, 'boarded_at', mb.boarded_at, 'vehicle_number', v.vehicle_number, 'service_code', vr.service_code,
      'emergency_contact_phone', mb.emergency_contact_phone, 'luggage_note', mb.luggage_note,
      'seat_accepted_at', NULL::timestamptz, 'dropped_off_at', mb.dropped_off_at,
      'board_stop_id', mb.board_stop_id, 'board_stop_label', bs.label, 'alight_stop_id', mb.alight_stop_id, 'alight_stop_label', als.label,
      'discount_pct', mb.discount_pct, 'discount_value', mb.discount_value
    ) AS row
    FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
    LEFT JOIN vehicle_categories vc ON vc.id = v.category_id
    LEFT JOIN route_stops bs ON bs.id = mb.board_stop_id
    LEFT JOIN route_stops als ON als.id = mb.alight_stop_id
    WHERE v.fleet_id = p_fleet_id
      AND (p_travel_date IS NULL OR mb.travel_date = p_travel_date)
      AND (p_route_id IS NULL OR mb.route_id = p_route_id)
      AND (v_q IS NULL OR mb.passenger_name ILIKE '%' || v_q || '%' OR mb.passenger_mobile ILIKE '%' || v_q || '%' OR mb.ticket_no ILIKE '%' || v_q || '%')
      AND (
        (p_status IS NULL AND mb.status = 'confirmed')
        OR p_status = 'all'
        OR (p_status = 'confirmed' AND mb.status = 'confirmed')
        OR (p_status = 'cancelled' AND mb.status = 'cancelled')
        OR (p_status = 'no_show' AND mb.status = 'no_show')
      )

    UNION ALL

    SELECT jsonb_build_object(
      'id', rb.id, 'source', 'app', 'passenger_name', pu.full_name, 'passenger_mobile', pu.mobile,
      'route_id', rb.route_id, 'origin', vr.origin, 'destination', vr.destination, 'owner_name', v.owner_name,
      'travel_date', rb.travel_date, 'seats', rb.seats, 'amount_pkr', rb.total_amount_pkr,
      'status', rb.status, 'payment_method', rb.announced_method, 'counter_id', NULL,
      'vehicle_id', v.id, 'is_van_kind', vc.vehicle_kind = 'van', 'total_seats', v.total_seats, 'is_sleeper', v.is_sleeper,
      'seat_numbers', (SELECT array_agg(sn.seat_number ORDER BY sn.seat_number) FROM ride_booking_seat_numbers sn WHERE sn.ride_booking_id = rb.id),
      'ticket_no', rb.ticket_no, 'boarded_at', rb.boarded_at, 'vehicle_number', v.vehicle_number, 'service_code', vr.service_code,
      'emergency_contact_phone', NULL, 'luggage_note', rb.luggage_note,
      'seat_accepted_at', rb.seat_accepted_at, 'dropped_off_at', rb.dropped_off_at,
      'board_stop_id', rb.board_stop_id, 'board_stop_label', bs.label, 'alight_stop_id', rb.alight_stop_id, 'alight_stop_label', als.label,
      'discount_pct', NULL::numeric, 'discount_value', NULL::numeric
    ) AS row
    FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
    LEFT JOIN vehicle_categories vc ON vc.id = v.category_id
    JOIN portal_users pu ON pu.id = rb.portal_user_id
    LEFT JOIN route_stops bs ON bs.id = rb.board_stop_id
    LEFT JOIN route_stops als ON als.id = rb.alight_stop_id
    WHERE v.fleet_id = p_fleet_id
      AND (p_travel_date IS NULL OR rb.travel_date = p_travel_date)
      AND (p_route_id IS NULL OR rb.route_id = p_route_id)
      AND (v_q IS NULL OR pu.full_name ILIKE '%' || v_q || '%' OR pu.mobile ILIKE '%' || v_q || '%' OR rb.ticket_no ILIKE '%' || v_q || '%')
      AND (
        (p_status IS NULL AND rb.status IN ('announced', 'confirmed'))
        OR p_status = 'all'
        OR (p_status = 'confirmed' AND rb.status = 'confirmed')
        OR (p_status = 'pending' AND rb.status = 'announced')
        OR (p_status = 'cancelled' AND rb.status IN ('cancelled', 'rejected'))
        OR (p_status = 'no_show' AND rb.status = 'no_show')
      )
  ) rows;
  RETURN v_result;
END;
$function$;
