-- Round 6 live check, item 2 (money): driver's own cash tab always
-- showed ₨0 for "cash in hand" even when the owner/accountant screens
-- correctly showed a real balance for that same vehicle (confirmed
-- live: QA-BUS-01's own driver held ₨7,000 per fleet_vehicle_cash_
-- positions as seen by the owner, but the identical RPC call raises
-- "You do not have cash access on this fleet" when made by the driver
-- themselves -- that function is deliberately owner/accountant-only,
-- see 1136/1156/1160/1213/1214/1225/1231/1233's own financial-
-- exclusion audits. The frontend (drive/page.tsx line ~670) doesn't
-- check the RPC error and silently defaults to 0, which is how a real
-- denial read on screen as "the driver is holding no cash" -- exactly
-- backwards for a driver who needs to know their own float.
--
-- Not loosening fleet_vehicle_cash_positions itself -- that function
-- was deliberately locked down across several past migrations to keep
-- fleet-wide money owner/accountant-only, and a driver seeing every
-- other vehicle's cash position would reopen that. Instead: a new,
-- inherently self-scoped function -- no fleet-wide parameter at all,
-- just "the vehicle this caller personally drives" -- mirroring the
-- same formula.
create or replace function my_vehicle_cash_position() returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
DECLARE v_result jsonb;
BEGIN
  SELECT jsonb_build_object(
    'vehicle_id', v.id,
    'total_collected_pkr', COALESCE(collected.amt, 0), 'total_remitted_pkr', COALESCE(remitted.amt, 0),
    'cash_in_hand_pkr', COALESCE(collected.amt, 0) - COALESCE(remitted.amt, 0)
  ) INTO v_result
  FROM vehicles v
  LEFT JOIN LATERAL (
    SELECT
      COALESCE((SELECT SUM(rb.total_amount_pkr) FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id
        WHERE vr.vehicle_id = v.id AND rb.announced_method = 'cash' AND rb.status = 'confirmed'), 0)
      + COALESCE((SELECT SUM(CASE
          WHEN mb.status = 'confirmed' OR mb.status = 'no_show' THEN mb.total_amount_pkr
          WHEN mb.status = 'cancelled' THEN mb.total_amount_pkr - COALESCE(mb.refund_amount_pkr, mb.total_amount_pkr)
          ELSE 0
        END) FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id
        WHERE vr.vehicle_id = v.id AND mb.payment_method = 'cash' AND mb.status IN ('confirmed', 'no_show', 'cancelled') AND mb.counter_id IS NULL), 0)
    AS amt
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r.amount_pkr) AS amt FROM vehicle_cash_remittances r WHERE r.vehicle_id = v.id) remitted ON true
  WHERE v.portal_user_id = current_portal_user_id();
  RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION public.my_vehicle_cash_position() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.my_vehicle_cash_position() TO authenticated;
