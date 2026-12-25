-- Dec 24 review, Plan 3, item 3.6 (handover half): "terminal staff
-- confirm each handover with a receipt number."
--
-- route_driver_cash_handovers already has a full submit/confirm flow
-- (submit_route_driver_handover / confirm_route_driver_handover) but
-- no receipt number anywhere -- confirming a driver's cash handover
-- left no slip either side could point to later if a dispute came up.
-- A receipt number only means something once the cash is actually
-- confirmed received, so it's generated at confirm time, not submit
-- time, and handed back to the confirming screen to show/print.

ALTER TABLE route_driver_cash_handovers ADD COLUMN IF NOT EXISTS receipt_no varchar;
CREATE SEQUENCE IF NOT EXISTS route_driver_handover_receipt_seq;

-- Return type changes from void to varchar, so the old signature has
-- to be dropped first (same-name/same-args, but Postgres won't
-- CREATE OR REPLACE across a return-type change).
DROP FUNCTION IF EXISTS confirm_route_driver_handover(uuid);
CREATE FUNCTION confirm_route_driver_handover(p_id uuid)
 RETURNS varchar
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_route_id uuid; v_fleet_id uuid; v_portal_user_id uuid := current_portal_user_id();
  v_received_by_counter_id uuid; v_role varchar; v_my_counter_id uuid; v_receipt_no varchar;
BEGIN
  SELECT route_id, received_by_counter_id INTO v_route_id, v_received_by_counter_id
    FROM route_driver_cash_handovers WHERE id = p_id AND status = 'pending' FOR UPDATE;
  IF v_route_id IS NULL THEN RAISE EXCEPTION 'Handover not found or already confirmed.' USING ERRCODE = 'P0001'; END IF;

  SELECT v.fleet_id INTO v_fleet_id FROM vehicle_routes vr JOIN vehicles v ON v.id = vr.vehicle_id WHERE vr.id = v_route_id;
  SELECT fs.role, fs.counter_id INTO v_role, v_my_counter_id FROM fleet_staff fs WHERE fs.fleet_id = v_fleet_id AND fs.portal_user_id = v_portal_user_id;

  IF NOT (
    EXISTS (SELECT 1 FROM vehicle_routes vr JOIN vehicles v ON v.id = vr.vehicle_id JOIN fleets f ON f.id = v.fleet_id
      WHERE vr.id = v_route_id AND f.owning_portal_user_id = v_portal_user_id)
    OR v_role = 'accountant'
    OR (v_fleet_id IS NOT NULL AND fleet_staff_role_has_permission(v_fleet_id, v_role, 'cash') AND v_my_counter_id = v_received_by_counter_id)
  ) THEN
    RAISE EXCEPTION 'You do not have cash access on this route''s fleet.' USING ERRCODE = 'P0001';
  END IF;

  v_receipt_no := 'HR-' || to_char(nextval('route_driver_handover_receipt_seq'), 'FM000000');
  UPDATE route_driver_cash_handovers SET status = 'confirmed', confirmed_by = v_portal_user_id, confirmed_at = now(), receipt_no = v_receipt_no WHERE id = p_id;
  IF v_fleet_id IS NOT NULL THEN
    PERFORM log_fleet_action(v_fleet_id, 'driver_handover_confirmed', jsonb_build_object('handover_id', p_id, 'route_id', v_route_id, 'receipt_no', v_receipt_no));
  END IF;
  RETURN v_receipt_no;
END;
$function$;
REVOKE ALL ON FUNCTION confirm_route_driver_handover(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION confirm_route_driver_handover(uuid) TO authenticated;
