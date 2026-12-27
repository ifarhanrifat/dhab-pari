-- Dec 27 signed-in test run, L1 (CRITICAL): admin console showed every
-- village's vehicles, with Block/Unblock live on each -- an admin of
-- "QA Test Village" could see and toggle a vehicle belonging to another
-- village's fleet. Root cause split across two layers:
--
-- 1. The `vehicles` table carries a leftover, unconditional SELECT
--    policy (`vehicles_read_authenticated`, USING (true)) alongside the
--    correctly-scoped `vehicles_authenticated_read`
--    (tenant_id = my_tenant_id()) -- RLS policies for the same command
--    are OR'd, so the permissive one nullifies the scoped one. Left
--    alone deliberately: many legitimate rider/driver screens read a
--    SPECIFIC vehicle by id for a route/booking/rental that can
--    legitimately belong to a different village's fleet than the
--    reader's own home tenant (RouteDetailPanel, OwnReturnLegSheet,
--    fleet/bookings, fleet/chalan, drive/page.tsx and others all do
--    this) -- narrowing that policy to tenant_id = my_tenant_id() would
--    break those live, working cross-village lookups. Fixed instead at
--    the two places that actually need village scoping:
--
-- 2. admin_toggle_vehicle_active/admin_archive_vehicle checked only
--    current_admin_permission(...), the same bare, unscoped pattern as
--    S2/S5/S6/S10/S17 -- any admin with the permission flag set could
--    act on any village's vehicle regardless of which village they
--    administer. Tightened to is_admin_of_vehicle_village(...), which
--    both checks the permission AND that the vehicle's own tenant_id
--    matches the calling admin's.
--
-- New admin_vehicles_list() RPC gives the two admin console pages a
-- tenant-scoped read that can't be broken by a future page forgetting a
-- client-side filter, replacing their raw vehicles_masked/vehicles
-- selects.

create or replace function public.admin_toggle_vehicle_active(p_vehicle_id uuid)
 returns boolean language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_vehicle vehicles%ROWTYPE; v_new_state boolean;
BEGIN
  IF NOT is_admin_of_vehicle_village(p_vehicle_id, 'manage_parties') THEN RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = p_vehicle_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found.' USING ERRCODE = 'P0001'; END IF;
  v_new_state := NOT v_vehicle.is_active;
  UPDATE vehicles SET is_active = v_new_state WHERE id = p_vehicle_id;
  INSERT INTO audit_log (table_name, record_id, action, record_data, old_data, system, summary, actor_id, actor_name, tenant_id)
  VALUES ('vehicles', p_vehicle_id, CASE WHEN v_new_state THEN 'unblock' ELSE 'block' END,
    jsonb_build_object('is_active', v_new_state), jsonb_build_object('is_active', v_vehicle.is_active), 'donors_projects',
    (CASE WHEN v_new_state THEN 'Unblocked vehicle ' ELSE 'Blocked vehicle ' END) || COALESCE(v_vehicle.vehicle_number, v_vehicle.vehicle_type) || ' — ' || v_vehicle.owner_name,
    current_admin_user_id(), current_admin_name(), v_vehicle.tenant_id);
  IF v_vehicle.fleet_id IS NOT NULL THEN
    PERFORM log_fleet_action(v_vehicle.fleet_id, CASE WHEN v_new_state THEN 'vehicle_unblocked_by_admin' ELSE 'vehicle_blocked_by_admin' END,
      jsonb_build_object('vehicle_id', p_vehicle_id, 'admin_name', current_admin_name()));
  END IF;
  RETURN v_new_state;
END;
$function$;

create or replace function public.admin_archive_vehicle(p_vehicle_id uuid)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_vehicle vehicles%ROWTYPE;
BEGIN
  IF NOT is_admin_of_vehicle_village(p_vehicle_id, 'delete_transactions') THEN RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = p_vehicle_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found.' USING ERRCODE = 'P0001'; END IF;
  IF v_vehicle.archived_at IS NOT NULL THEN RAISE EXCEPTION 'This vehicle is already archived.' USING ERRCODE = 'P0001'; END IF;
  UPDATE vehicles SET archived_at = now(), archived_by = current_admin_user_id(), is_active = false WHERE id = p_vehicle_id;
  INSERT INTO audit_log (table_name, record_id, action, record_data, system, summary, actor_id, actor_name, tenant_id)
  VALUES ('vehicles', p_vehicle_id, 'archive', to_jsonb(v_vehicle), 'donors_projects',
    'Archived vehicle ' || COALESCE(v_vehicle.vehicle_number, v_vehicle.vehicle_type) || ' — ' || v_vehicle.owner_name,
    current_admin_user_id(), current_admin_name(), v_vehicle.tenant_id);
  IF v_vehicle.fleet_id IS NOT NULL THEN
    PERFORM log_fleet_action(v_vehicle.fleet_id, 'vehicle_archived_by_admin', jsonb_build_object('vehicle_id', p_vehicle_id, 'admin_name', current_admin_name()));
  END IF;
END;
$function$;

create or replace function public.admin_vehicles_list()
 returns setof vehicles_masked language sql stable security definer set search_path to 'public'
as $function$
  select * from vehicles_masked
  where current_admin_permission('manage_parties') and tenant_id = my_tenant_id()
  order by owner_name;
$function$;
