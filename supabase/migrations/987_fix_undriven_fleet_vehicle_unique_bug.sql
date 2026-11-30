-- 987: real bug found while testing the machinery default-image picker —
-- a fleet owner can only ever have ONE vehicle with no driver assigned
-- across their entire fleet (bus or machinery). create_fleet_vehicle_direct
-- (980's final body) defaulted a brand-new, undriven vehicle's
-- portal_user_id to the OWNER'S OWN id, but vehicles_portal_user_id_unique
-- (406) is a real unique index on that column — so a second self-added
-- vehicle with no driver yet collides with the first and fails with a
-- confusing "this already exists" error, even though it's a completely
-- different vehicle. The partial index (`WHERE portal_user_id IS NOT
-- NULL`) was clearly designed to let many vehicles sit driverless at once
-- — the bug is that this function never used that NULL path for fleet
-- vehicles, only ever defaulting to the owner.
--
-- Fix: leave portal_user_id NULL when no driver is picked yet (passenger
-- and machinery/tractor/loader alike), and only bind it once a real
-- fleet_staff driver is assigned via this same function or
-- set_vehicle_primary_driver later. owner_name must NOT go null along
-- with it though — it's shown directly to customers as the contact name
-- on every marketplace listing (order pages, dispatch, nearby, commute —
-- confirmed via grep, all read vehicles.owner_name as a plain stored
-- column, never joined live off portal_user_id) — so it's now sourced
-- from the fleet OWNER unconditionally, not from whichever portal_user_id
-- happens to be bound as driver.
CREATE OR REPLACE FUNCTION create_fleet_vehicle_direct(
  p_fleet_id uuid, p_category_id uuid, p_model varchar DEFAULT NULL, p_color varchar DEFAULT NULL,
  p_vehicle_number varchar DEFAULT NULL, p_total_seats int DEFAULT 0, p_has_ac boolean DEFAULT false,
  p_model_year int DEFAULT NULL, p_primary_driver_fleet_staff_id uuid DEFAULT NULL,
  p_offers_machinery boolean DEFAULT false, p_machinery_hourly_rate_pkr decimal DEFAULT NULL,
  p_machinery_min_hours int DEFAULT NULL, p_machinery_mobilization_fee_pkr decimal DEFAULT NULL,
  p_offers_tractor boolean DEFAULT false, p_offers_loader boolean DEFAULT false, p_loader_trip_rate_pkr decimal DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_portal_user_id uuid := current_portal_user_id(); v_driver_portal_user_id uuid; v_owner_name varchar;
  v_vehicle_type varchar; v_category_key varchar; v_is_machinery_kind boolean; v_id uuid; v_commission_mode varchar;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM fleets WHERE id = p_fleet_id AND owning_portal_user_id = v_portal_user_id) THEN
    RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT name, key INTO v_vehicle_type, v_category_key FROM vehicle_categories WHERE id = p_category_id;
  IF v_vehicle_type IS NULL THEN RAISE EXCEPTION 'Unknown vehicle category.' USING ERRCODE = 'P0001'; END IF;
  v_is_machinery_kind := v_category_key IN ('machinery', 'tractor', 'loader');

  -- Seats are meaningless for a bulldozer — only passenger categories
  -- need a real count, same as every booking RPC already assumes.
  IF v_is_machinery_kind THEN
    p_total_seats := 1;
  ELSIF p_total_seats IS NULL OR p_total_seats <= 0 THEN
    RAISE EXCEPTION 'Enter a real seat count.' USING ERRCODE = 'P0001';
  END IF;
  IF p_model_year IS NOT NULL AND (p_model_year < 1980 OR p_model_year > extract(year FROM now())::int + 1) THEN
    RAISE EXCEPTION 'Enter a real model year.' USING ERRCODE = 'P0001';
  END IF;
  IF v_is_machinery_kind AND p_offers_machinery AND (p_machinery_hourly_rate_pkr IS NULL OR p_machinery_hourly_rate_pkr <= 0) THEN
    RAISE EXCEPTION 'Enter an hourly rate for this machine.' USING ERRCODE = 'P0001';
  END IF;
  IF v_is_machinery_kind AND p_offers_loader AND (p_loader_trip_rate_pkr IS NULL OR p_loader_trip_rate_pkr <= 0) THEN
    RAISE EXCEPTION 'Enter a per-trip rate for this loader.' USING ERRCODE = 'P0001';
  END IF;

  -- NULL by default — a brand-new fleet vehicle has no bound driver yet,
  -- and vehicles_portal_user_id_unique's own partial-index design
  -- (WHERE portal_user_id IS NOT NULL) exists precisely so many vehicles
  -- can sit in this state at once. Only a real, explicitly chosen driver
  -- occupies the slot.
  v_driver_portal_user_id := NULL;
  IF p_primary_driver_fleet_staff_id IS NOT NULL THEN
    SELECT fs.portal_user_id INTO v_driver_portal_user_id FROM fleet_staff fs WHERE fs.id = p_primary_driver_fleet_staff_id AND fs.fleet_id = p_fleet_id AND fs.role = 'driver';
    IF v_driver_portal_user_id IS NULL THEN RAISE EXCEPTION 'That driver is not part of this fleet.' USING ERRCODE = 'P0001'; END IF;
  END IF;

  -- Always the fleet owner's own name — this is what every marketplace
  -- listing shows the customer as the contact, regardless of whether a
  -- driver has been bound to the vehicle yet.
  SELECT full_name INTO v_owner_name FROM portal_users WHERE id = v_portal_user_id;

  -- Machinery needs per_order so the committee's own category commission
  -- (vehicle_categories.intercity_commission_pct, already read by
  -- confirm_equipment_booking) actually fires — unlike a self-added bus,
  -- which 928 deliberately defaults to monthly_lumpsum.
  v_commission_mode := CASE WHEN v_is_machinery_kind THEN 'per_order' ELSE 'monthly_lumpsum' END;

  INSERT INTO vehicles (
    owner_name, vehicle_type, vehicle_number, total_seats, portal_user_id, fleet_id, category_id, model, color, has_ac, model_year, commission_mode,
    offers_machinery, machinery_hourly_rate_pkr, machinery_min_hours, machinery_mobilization_fee_pkr, offers_tractor, offers_loader, loader_trip_rate_pkr
  )
  VALUES (
    v_owner_name, v_vehicle_type, nullif(trim(coalesce(p_vehicle_number, '')), ''), p_total_seats, v_driver_portal_user_id, p_fleet_id, p_category_id,
    nullif(trim(coalesce(p_model, '')), ''), nullif(trim(coalesce(p_color, '')), ''), p_has_ac, p_model_year, v_commission_mode,
    v_is_machinery_kind AND p_offers_machinery, p_machinery_hourly_rate_pkr, p_machinery_min_hours, p_machinery_mobilization_fee_pkr,
    v_is_machinery_kind AND p_offers_tractor, v_is_machinery_kind AND p_offers_loader, p_loader_trip_rate_pkr
  )
  RETURNING id INTO v_id;

  PERFORM log_fleet_action(p_fleet_id, 'vehicle_added', jsonb_build_object('vehicle_id', v_id, 'vehicle_number', p_vehicle_number));
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION create_fleet_vehicle_direct(uuid, uuid, varchar, varchar, varchar, int, boolean, int, uuid, boolean, decimal, int, decimal, boolean, boolean, decimal) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION create_fleet_vehicle_direct(uuid, uuid, varchar, varchar, varchar, int, boolean, int, uuid, boolean, decimal, int, decimal, boolean, boolean, decimal) TO authenticated;
