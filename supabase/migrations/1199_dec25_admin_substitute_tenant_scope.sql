-- Part 3 of the post-Plan-5 work order asked for a fix to
-- assign_route_substitute's "substitute driver never gets notified"
-- bug. Reproduced live (rolled back): the substitute vehicle's owner
-- DOES get a "You're covering a route today" notification today —
-- this one does not reproduce against the current code, so nothing
-- to fix here; not touched.
--
-- Investigating it surfaced a real, different, more serious bug in
-- the function the admin UI actually calls:
-- admin_assign_route_substitute had no tenant check at all — not
-- even the vehicle-id style check fixed across 9 other functions in
-- migration 1196, just a bare current_admin_permission('manage_parties')
-- with nothing else. Confirmed live (rolled back): a dhab-pari admin
-- assigned a vehicle belonging to an unrelated tenant's "QA Standalone
-- Machinery Fleet" as the substitute on a dhab-pari route, with no
-- error. Same fix pattern as 1196: scope to the route's own tenant
-- via is_admin_of_tenant.

create or replace function public.admin_assign_route_substitute(p_route_id uuid, p_substitute_vehicle_id uuid)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_tenant_id uuid;
begin
  select v.tenant_id into v_tenant_id from vehicle_routes vr join vehicles v on v.id = vr.vehicle_id where vr.id = p_route_id;
  if v_tenant_id is null then raise exception 'Route not found.' using errcode = 'P0001'; end if;
  if not is_admin_of_tenant(v_tenant_id) then raise exception 'Not authorized' using errcode = 'P0001'; end if;
  if not exists (select 1 from vehicles where id = p_substitute_vehicle_id and tenant_id = v_tenant_id) then
    raise exception 'Pick a vehicle from this same tenant.' using errcode = 'P0001';
  end if;
  perform assign_route_substitute(p_route_id, p_substitute_vehicle_id, 'admin_assigned');
end;
$function$;
