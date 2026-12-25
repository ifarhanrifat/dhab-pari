-- Dec 24 review, Plan 3, item 3.6 (advances half): "advances need
-- owner approval." A driver (or counter staff closing on their
-- behalf) could type any driver_advance_pkr amount when closing a
-- stop, with zero oversight — close_route_stop_challan just recorded
-- it. Per the user's own choice: flag for owner/accountant review
-- rather than block the stop-close itself — cash handling mid-route
-- can't wait on the owner being reachable, so this adds a pending
-- review queue (same pattern as payment claims/counter remittances),
-- not a gate in front of closing the stop.
--
-- close_route_stop_challan keeps its exact existing signature, so
-- CREATE OR REPLACE in place -- no DROP needed.

ALTER TABLE route_stop_challans ADD COLUMN IF NOT EXISTS advance_approval_status varchar;
ALTER TABLE route_stop_challans ADD COLUMN IF NOT EXISTS advance_reviewed_by uuid REFERENCES portal_users(id);
ALTER TABLE route_stop_challans ADD COLUMN IF NOT EXISTS advance_reviewed_at timestamptz;
ALTER TABLE route_stop_challans ADD COLUMN IF NOT EXISTS advance_review_note text;

CREATE OR REPLACE FUNCTION public.close_route_stop_challan(p_route_id uuid, p_travel_date date, p_direction character varying, p_stop_id uuid DEFAULT NULL::uuid, p_driver_advance_pkr numeric DEFAULT 0, p_other_cash_pkr numeric DEFAULT 0, p_note text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_route vehicle_routes%ROWTYPE; v_stop route_stops%ROWTYPE; v_counter_id uuid;
  v_expected int; v_boarded int; v_no_show int; v_cash decimal; v_digital decimal;
  v_id uuid; v_board_filter_null boolean := p_stop_id IS NULL;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_manage_vehicle(v_route.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001'; END IF;
  IF fleet_staff_accountant_blocked(v_route.vehicle_id) THEN RAISE EXCEPTION 'Accountants do not handle bookings on this fleet.' USING ERRCODE = 'P0001'; END IF;
  IF p_direction NOT IN ('outbound', 'return') THEN RAISE EXCEPTION 'Invalid direction.' USING ERRCODE = 'P0001'; END IF;

  IF p_stop_id IS NOT NULL THEN
    SELECT * INTO v_stop FROM route_stops WHERE id = p_stop_id AND route_id = p_route_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'That stop does not belong to this route.' USING ERRCODE = 'P0001'; END IF;
    v_counter_id := v_stop.counter_id;
  ELSE
    v_counter_id := route_origin_counter_id(p_route_id);
  END IF;

  IF NOT is_my_counter_or_admin(v_counter_id) THEN
    RAISE EXCEPTION 'You can only close boarding for your own assigned terminal.' USING ERRCODE = 'P0001';
  END IF;
  IF driver_blocked_from_staffed_counter(p_route_id, v_counter_id) THEN
    RAISE EXCEPTION 'This stop has its own terminal staff — only they can close boarding here.' USING ERRCODE = 'P0001';
  END IF;

  IF EXISTS (SELECT 1 FROM route_stop_challans WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction
      AND ((p_stop_id IS NULL AND stop_id IS NULL) OR stop_id = p_stop_id)) THEN
    RAISE EXCEPTION 'This stop has already been closed for this departure.' USING ERRCODE = 'P0001';
  END IF;

  UPDATE manual_ride_bookings mb SET status = 'no_show'
  WHERE mb.route_id = p_route_id AND mb.travel_date = p_travel_date AND mb.direction = p_direction
    AND mb.status = 'confirmed' AND mb.boarded_at IS NULL
    AND ((v_board_filter_null AND mb.board_stop_id IS NULL) OR mb.board_stop_id = p_stop_id);
  UPDATE fleet_staff_commissions fsc SET status = 'reversed', reversed_at = now()
  WHERE fsc.status = 'earned' AND fsc.manual_ride_booking_id IN (
    SELECT id FROM manual_ride_bookings WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction AND status = 'no_show'
      AND ((v_board_filter_null AND board_stop_id IS NULL) OR board_stop_id = p_stop_id)
  );
  DELETE FROM ride_booking_seat_numbers sn WHERE sn.manual_ride_booking_id IN (
    SELECT id FROM manual_ride_bookings WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction AND status = 'no_show'
      AND ((v_board_filter_null AND board_stop_id IS NULL) OR board_stop_id = p_stop_id)
  );

  SELECT
    COUNT(*) FILTER (WHERE boarded_at IS NOT NULL) AS boarded,
    COUNT(*) FILTER (WHERE status = 'no_show') AS no_show,
    COUNT(*) AS expected
  INTO v_boarded, v_no_show, v_expected
  FROM (
    SELECT boarded_at, status FROM manual_ride_bookings
    WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction
      AND ((v_board_filter_null AND board_stop_id IS NULL) OR board_stop_id = p_stop_id)
      AND status != 'cancelled'
    UNION ALL
    SELECT boarded_at, CASE WHEN status = 'announced' THEN 'confirmed' ELSE status END FROM ride_bookings
    WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction AND NOT is_mid_route_catch
      AND ((v_board_filter_null AND board_stop_id IS NULL) OR board_stop_id = p_stop_id)
      AND status IN ('announced', 'confirmed')
  ) combined;

  SELECT
    COALESCE(SUM(total_amount_pkr) FILTER (WHERE payment_method = 'cash'), 0),
    COALESCE(SUM(total_amount_pkr) FILTER (WHERE payment_method != 'cash'), 0)
  INTO v_cash, v_digital
  FROM manual_ride_bookings
  WHERE route_id = p_route_id AND travel_date = p_travel_date AND direction = p_direction
    AND status IN ('confirmed', 'no_show') AND counter_id IS NOT DISTINCT FROM v_counter_id;

  INSERT INTO route_stop_challans (
    route_id, travel_date, direction, stop_id, expected_count, boarded_count, no_show_count,
    cash_collected_pkr, digital_collected_pkr, driver_advance_pkr, other_cash_pkr, note, closed_by, advance_approval_status
  ) VALUES (
    p_route_id, p_travel_date, p_direction, p_stop_id, v_expected, v_boarded, v_no_show,
    v_cash, v_digital, COALESCE(p_driver_advance_pkr, 0), COALESCE(p_other_cash_pkr, 0), nullif(trim(coalesce(p_note, '')), ''), current_portal_user_id(),
    CASE WHEN COALESCE(p_driver_advance_pkr, 0) > 0 THEN 'pending' ELSE NULL END
  ) RETURNING id INTO v_id;

  RETURN v_id;
END;
$function$;

-- Owner/accountant-gated read, same shape as fleet_pending_counter_remittances.
CREATE OR REPLACE FUNCTION public.fleet_pending_driver_advances(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', sc.id, 'amount_pkr', sc.driver_advance_pkr, 'note', sc.note, 'created_at', sc.closed_at,
    'route_label', vr.origin || ' → ' || vr.destination, 'travel_date', sc.travel_date,
    'closed_by_name', pu.full_name
  ) ORDER BY sc.closed_at), '[]'::jsonb)
  FROM route_stop_challans sc
  JOIN vehicle_routes vr ON vr.id = sc.route_id
  JOIN vehicles v ON v.id = vr.vehicle_id
  LEFT JOIN portal_users pu ON pu.id = sc.closed_by
  WHERE v.fleet_id = p_fleet_id AND sc.advance_approval_status = 'pending'
    AND fleet_viewer_is_owner_or_accountant(p_fleet_id);
$function$;
REVOKE ALL ON FUNCTION public.fleet_pending_driver_advances(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fleet_pending_driver_advances(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.approve_driver_advance(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_fleet_id uuid;
BEGIN
  SELECT v.fleet_id INTO v_fleet_id FROM route_stop_challans sc
    JOIN vehicle_routes vr ON vr.id = sc.route_id JOIN vehicles v ON v.id = vr.vehicle_id
    WHERE sc.id = p_id AND sc.advance_approval_status = 'pending' FOR UPDATE OF sc;
  IF v_fleet_id IS NULL THEN RAISE EXCEPTION 'Advance not found or already reviewed.' USING ERRCODE = 'P0001'; END IF;
  IF NOT fleet_viewer_is_owner_or_accountant(v_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can review a driver advance.' USING ERRCODE = 'P0001';
  END IF;
  UPDATE route_stop_challans SET advance_approval_status = 'approved', advance_reviewed_by = current_portal_user_id(), advance_reviewed_at = now() WHERE id = p_id;
END;
$function$;
REVOKE ALL ON FUNCTION public.approve_driver_advance(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.approve_driver_advance(uuid) TO authenticated;

-- "Flag" doesn't undo the advance -- the driver already has the cash
-- in hand by the time anyone reviews this -- it just marks it for a
-- real follow-up conversation with the driver, same spirit as a
-- needs-attention flag rather than a hard reject.
CREATE OR REPLACE FUNCTION public.flag_driver_advance(p_id uuid, p_note text DEFAULT NULL)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_fleet_id uuid;
BEGIN
  SELECT v.fleet_id INTO v_fleet_id FROM route_stop_challans sc
    JOIN vehicle_routes vr ON vr.id = sc.route_id JOIN vehicles v ON v.id = vr.vehicle_id
    WHERE sc.id = p_id AND sc.advance_approval_status = 'pending' FOR UPDATE OF sc;
  IF v_fleet_id IS NULL THEN RAISE EXCEPTION 'Advance not found or already reviewed.' USING ERRCODE = 'P0001'; END IF;
  IF NOT fleet_viewer_is_owner_or_accountant(v_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can review a driver advance.' USING ERRCODE = 'P0001';
  END IF;
  UPDATE route_stop_challans SET advance_approval_status = 'flagged', advance_reviewed_by = current_portal_user_id(), advance_reviewed_at = now(),
    advance_review_note = nullif(trim(coalesce(p_note, '')), '') WHERE id = p_id;
END;
$function$;
REVOKE ALL ON FUNCTION public.flag_driver_advance(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.flag_driver_advance(uuid, text) TO authenticated;
