-- Dec 27 fix order, D3 (design/wording): the sidebar's fleet-name
-- entry always showed fleets.name (English) even in Urdu mode --
-- fleets.name_ur already exists as a column, but my_managed_fleet()
-- never returned it.
create or replace function public.my_managed_fleet()
 returns jsonb language sql stable security definer set search_path to 'public'
as $function$
  SELECT jsonb_build_object(
    'fleet_id', f.id, 'name', f.name, 'name_ur', f.name_ur, 'is_owner', f.owning_portal_user_id = current_portal_user_id(),
    'role', (SELECT fs.role FROM fleet_staff fs WHERE fs.fleet_id = f.id AND fs.portal_user_id = current_portal_user_id() LIMIT 1),
    'can_edit_cash', f.owning_portal_user_id = current_portal_user_id()
      OR fleet_staff_role_has_permission(f.id, (SELECT fs.role FROM fleet_staff fs WHERE fs.fleet_id = f.id AND fs.portal_user_id = current_portal_user_id() LIMIT 1), 'cash'),
    'can_edit_expenses', f.owning_portal_user_id = current_portal_user_id()
      OR fleet_staff_role_has_permission(f.id, (SELECT fs.role FROM fleet_staff fs WHERE fs.fleet_id = f.id AND fs.portal_user_id = current_portal_user_id() LIMIT 1), 'expenses')
  )
  FROM fleets f
  WHERE f.owning_portal_user_id = current_portal_user_id()
     OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = f.id AND fs.portal_user_id = current_portal_user_id() AND fs.role != 'driver')
  ORDER BY (f.owning_portal_user_id = current_portal_user_id()) DESC, f.id ASC
  LIMIT 1;
$function$;
