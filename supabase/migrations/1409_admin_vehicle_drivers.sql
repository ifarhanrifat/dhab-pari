-- Part E Stage E8, D8.2 (AD-2, Dec 28 design order): the new admin
-- Buses table wants a "driver" column. admin_vehicles_list() (1218)
-- already gives everything else this table needs (vehicle_number,
-- vehicle_type, model, fleet_id, is_active, current_lat/lng/updated_at
-- -- all already on vehicles_masked), fleet name is a plain client-side
-- join against `fleets` (same RLS-scoped read admin/transport/page.tsx
-- already does), documents come from the existing admin_vehicle_documents()
-- (1143), and the cover photo from the existing vehicle_cover_photos()
-- batch RPC (1206) -- driver name was the one real gap.
--
-- First draft of this joined through a primary_driver_fleet_staff_id
-- column that doesn't exist -- caught before applying by checking
-- create_fleet_vehicle_direct (1310) and fleet/vehicles/page.tsx's own
-- driver picker: a fleet vehicle's assigned driver IS its own
-- vehicles.portal_user_id (the fleet itself is owned by
-- fleets.owning_portal_user_id; each vehicle's portal_user_id is
-- whoever actually drives/self-manages that one bus day to day), the
-- exact match fleet/vehicles/page.tsx's own driver dropdown already
-- uses (`drivers.find(d => d.portal_user_id === v.portal_user_id)`).
-- A plain join to portal_users, no fleet_staff involved.
create or replace function admin_vehicle_drivers()
returns table(vehicle_id uuid, driver_name varchar)
language sql stable security definer set search_path = public as $$
  select v.id, pu.full_name
  from vehicles v
  join portal_users pu on pu.id = v.portal_user_id
  where current_admin_permission('manage_parties') and v.tenant_id = my_tenant_id() and v.fleet_id is not null;
$$;

revoke all on function admin_vehicle_drivers() from public, anon;
grant execute on function admin_vehicle_drivers() to authenticated;
