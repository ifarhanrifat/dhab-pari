-- Fix list, 2026-12-22, section 9: admin "Bookings: search by ticket/
-- phone/date with status/payment/refund actions" -- no admin-level
-- booking lookup exists anywhere; this is the first one. Unions app
-- bookings (ride_bookings) and counter bookings (manual_ride_bookings)
-- into one shape, scoped to the admin's own tenant, same
-- current_admin_permission('manage_parties') gate as
-- fleet_vehicle_documents/fleet_counter_cash_positions above.
CREATE OR REPLACE FUNCTION public.admin_search_bookings(p_query text DEFAULT NULL, p_date date DEFAULT NULL, p_status varchar DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_tenant_id uuid; v_q text := NULLIF(trim(p_query), '');
BEGIN
  IF NOT current_admin_permission('manage_parties') THEN
    RAISE EXCEPTION 'You do not have permission to view this.' USING ERRCODE = 'P0001';
  END IF;
  SELECT tenant_id INTO v_tenant_id FROM admin_users WHERE id = current_admin_user_id();

  RETURN COALESCE((
    SELECT jsonb_agg(row_to_json(x) ORDER BY x.travel_date DESC, x.created_at DESC)
    FROM (
      SELECT b.id, 'app'::text AS source, b.ticket_no, b.passenger_name, b.passenger_mobile,
        b.status, b.travel_date, b.created_at, b.seats, b.total_amount_pkr, b.announced_method AS payment_method,
        r.origin, r.destination, v.owner_name
      FROM ride_bookings b
      JOIN vehicle_routes r ON r.id = b.route_id
      JOIN vehicles v ON v.id = r.vehicle_id
      WHERE b.tenant_id = v_tenant_id
        AND (p_date IS NULL OR b.travel_date = p_date)
        AND (p_status IS NULL OR b.status = p_status)
        AND (v_q IS NULL OR b.ticket_no ILIKE '%'||v_q||'%' OR b.passenger_name ILIKE '%'||v_q||'%' OR b.passenger_mobile ILIKE '%'||v_q||'%')

      UNION ALL

      SELECT b.id, 'counter'::text AS source, b.ticket_no, b.passenger_name, b.passenger_mobile,
        b.status, b.travel_date, b.created_at, b.seats, b.total_amount_pkr, b.payment_method,
        r.origin, r.destination, v.owner_name
      FROM manual_ride_bookings b
      JOIN vehicle_routes r ON r.id = b.route_id
      JOIN vehicles v ON v.id = r.vehicle_id
      WHERE v.tenant_id = v_tenant_id
        AND (p_date IS NULL OR b.travel_date = p_date)
        AND (p_status IS NULL OR b.status = p_status)
        AND (v_q IS NULL OR b.ticket_no ILIKE '%'||v_q||'%' OR b.passenger_name ILIKE '%'||v_q||'%' OR b.passenger_mobile ILIKE '%'||v_q||'%')
    ) x
    LIMIT 200
  ), '[]'::jsonb);
END;
$function$;

REVOKE ALL ON FUNCTION public.admin_search_bookings(text, date, varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_search_bookings(text, date, varchar) TO authenticated;

-- cancel_ride_booking already has its own inline admin check
-- (current_admin_permission('post_transactions')) -- cancel_manual_booking
-- does not, since it was only ever called by a fleet's own
-- owner/staff via can_manage_vehicle. Same narrow addition
-- cancel_ride_booking already uses, not a change to can_manage_vehicle
-- itself (that helper is shared by too many RLS policies to widen
-- blind, overnight, for every caller at once).
CREATE OR REPLACE FUNCTION public.cancel_manual_booking(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_booking manual_ride_bookings%ROWTYPE;
  v_commission_voucher vouchers%ROWTYPE;
  v_reversal_id uuid;
BEGIN
  SELECT * INTO v_booking FROM manual_ride_bookings WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT (EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.id = v_booking.route_id AND can_manage_vehicle(vr.vehicle_id))
      OR current_admin_permission('manage_parties')) THEN
    RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001';
  END IF;
  UPDATE manual_ride_bookings SET status = 'cancelled' WHERE id = p_id;
  DELETE FROM ride_booking_seat_numbers WHERE manual_ride_booking_id = p_id;

  IF v_booking.commission_voucher_id IS NOT NULL THEN
    SELECT * INTO v_commission_voucher FROM vouchers WHERE id = v_booking.commission_voucher_id;
    IF FOUND AND v_commission_voucher.reversed_by_voucher_id IS NULL THEN
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name, reverses_voucher_id, reversal_reason)
      VALUES (v_commission_voucher.system, v_commission_voucher.voucher_type, (now() AT TIME ZONE 'Asia/Karachi')::date,
        'Reversal of ' || COALESCE(v_commission_voucher.voucher_no, 'voucher') || ' — counter booking cancelled',
        v_commission_voucher.amount_pkr, v_commission_voucher.to_account_id, v_commission_voucher.from_account_id, v_commission_voucher.party_name,
        v_commission_voucher.id, 'Counter booking cancelled')
      RETURNING id INTO v_reversal_id;
      UPDATE vouchers SET reversed_by_voucher_id = v_reversal_id WHERE id = v_commission_voucher.id;
    END IF;
  END IF;
END;
$function$;
