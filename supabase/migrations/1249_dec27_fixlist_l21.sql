-- L21, Dec 27 fix order: drivers assigned to a vehicle with no home
-- terminal set silently have check-in tracking off for their route --
-- the fleet dashboard only showed a passive note about it (no action).
-- set_vehicle_primary_driver is where a driver actually becomes "the"
-- driver for a vehicle/route, so this is where a sensible default
-- belongs: if the driver has no home_terminal_id yet, default it to
-- the vehicle's own (first) active route's origin counter -- an owner
-- can still change it later from the staff page's existing picker.
create or replace function public.set_vehicle_primary_driver(p_vehicle_id uuid, p_fleet_staff_id uuid)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  v_fleet_id uuid; v_driver_portal_user_id uuid; v_home_terminal_id uuid; v_had_no_home_terminal boolean;
BEGIN
  IF NOT can_administer_vehicle(p_vehicle_id) THEN RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001'; END IF;
  SELECT fleet_id INTO v_fleet_id FROM vehicles WHERE id = p_vehicle_id;
  IF v_fleet_id IS NULL THEN RAISE EXCEPTION 'This vehicle does not belong to a fleet.' USING ERRCODE = 'P0001'; END IF;

  SELECT portal_user_id INTO v_driver_portal_user_id FROM fleet_staff WHERE id = p_fleet_staff_id AND fleet_id = v_fleet_id AND role = 'driver';
  IF v_driver_portal_user_id IS NULL THEN RAISE EXCEPTION 'That driver is not part of this fleet.' USING ERRCODE = 'P0001'; END IF;

  PERFORM assert_vehicle_driver_no_conflict(p_vehicle_id, p_fleet_staff_id);

  UPDATE vehicles SET portal_user_id = v_driver_portal_user_id WHERE id = p_vehicle_id;

  SELECT home_terminal_id IS NULL INTO v_had_no_home_terminal FROM fleet_staff WHERE id = p_fleet_staff_id;
  IF v_had_no_home_terminal THEN
    SELECT rs.counter_id INTO v_home_terminal_id
    FROM route_stops rs
    WHERE rs.route_id = (SELECT id FROM vehicle_routes WHERE vehicle_id = p_vehicle_id AND is_active ORDER BY created_at ASC LIMIT 1)
      AND rs.counter_id IS NOT NULL
    ORDER BY rs.stop_order ASC LIMIT 1;
    IF v_home_terminal_id IS NOT NULL THEN
      UPDATE fleet_staff SET home_terminal_id = v_home_terminal_id WHERE id = p_fleet_staff_id;
    END IF;
  END IF;

  PERFORM log_fleet_action(v_fleet_id, 'vehicle_driver_reassigned', jsonb_build_object('vehicle_id', p_vehicle_id, 'fleet_staff_id', p_fleet_staff_id));
END;
$function$;

-- One-time backfill for drivers already assigned to a vehicle before
-- this fix existed (the real QA Driver Bus One/Two case this item
-- reported) -- same default-to-first-counter rule, applied retroactively.
update fleet_staff fs
set home_terminal_id = (
  select rs.counter_id
  from route_stops rs
  where rs.route_id = (
    select vr.id from vehicle_routes vr join vehicles v on v.id = vr.vehicle_id
    where v.portal_user_id = fs.portal_user_id and vr.is_active order by vr.created_at asc limit 1
  )
  and rs.counter_id is not null
  order by rs.stop_order asc limit 1
)
where fs.role = 'driver' and fs.home_terminal_id is null
  and exists (select 1 from vehicles v where v.portal_user_id = fs.portal_user_id);
