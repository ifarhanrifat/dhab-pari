-- D3.8, Dec 28 design order: My Bookings' own cancel sheet (R-8, via
-- RideTicketSheet) only ever showed the generic refund-tier policy
-- card at cancel time, never a real computed number for *this*
-- booking -- lookup_ride_booking_by_ticket (1305) already computes
-- exactly that (v_refund_pct_if_cancelled_now), but only for the
-- signed-out ticket+mobile lookup path; a signed-in rider cancelling
-- from their own My Bookings had no equivalent. Factored out as its
-- own function (not inlined into 1305's body a second time) so both
-- paths share one tier-lookup implementation; 1305 itself is
-- untouched, since it's a separate, already-proven call path and
-- duplicating the logic once more here is safer than risking its body.
CREATE OR REPLACE FUNCTION ride_booking_refund_pct_now(p_booking_id uuid) RETURNS numeric
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  b ride_bookings%ROWTYPE; r vehicle_routes%ROWTYPE;
  v_has_tiers boolean; v_pct numeric := 100;
  v_departure timestamptz; v_hours_before numeric;
BEGIN
  SELECT * INTO b FROM ride_bookings WHERE id = p_booking_id AND portal_user_id = current_portal_user_id();
  IF NOT FOUND OR b.status <> 'confirmed' THEN RETURN NULL; END IF;
  SELECT * INTO r FROM vehicle_routes WHERE id = b.route_id;

  v_departure := (b.travel_date + COALESCE(CASE WHEN b.direction = 'return' THEN r.return_departure_time ELSE r.departure_time END, '00:00'::time)) AT TIME ZONE 'Asia/Karachi';
  SELECT EXISTS(SELECT 1 FROM route_refund_tiers WHERE route_id = r.id) INTO v_has_tiers;
  IF v_has_tiers THEN
    v_hours_before := extract(epoch FROM (v_departure - now())) / 3600;
    v_pct := COALESCE(
      (SELECT refund_pct FROM route_refund_tiers WHERE route_id = r.id AND min_hours_before_departure <= v_hours_before ORDER BY min_hours_before_departure DESC LIMIT 1),
      0
    );
  ELSE
    v_pct := CASE WHEN r.departure_time IS NOT NULL AND v_departure - now() < interval '2 hours' THEN 0 ELSE 100 END;
  END IF;
  RETURN v_pct;
END;
$$;
REVOKE ALL ON FUNCTION ride_booking_refund_pct_now(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION ride_booking_refund_pct_now(uuid) TO authenticated;
