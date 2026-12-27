-- Dec 27 signed-in test run, L18 (MEDIUM): QA Peshawar-Karachi's own
-- cash/staff pages, driver cash form, departures board and owner
-- floating card variously showed counters/routes from Chakwal,
-- Faisalabad, Kalar Kahar, Multan, Talagang and Lahore fleets.
--
-- Every one of those pages already scopes its own data correctly by
-- the single fleet_id a shared my_managed_fleet() call resolves
-- (my_fleet_counters/fleet_counter_cash_positions/etc. all take and
-- honour p_fleet_id) -- the bug is in my_managed_fleet() itself: for
-- any account that is fleet_staff (not owner) on more than one fleet,
-- its ORDER BY only breaks the tie on "do I own this one", so among
-- several non-owned fleets the pick is whichever row the query planner
-- happens to return first -- not stable, and can differ between calls
-- on the very same account. qalahoreaccountant is exactly such an
-- account (accountant on both QA Peshawar-Karachi and QA
-- Lahore-Multan), which is why reloading the same screen during the
-- test run kept landing on a different one of this account's real
-- fleets each time.
--
-- This app has no fleet-switcher at all today -- every page calls
-- my_managed_fleet() fresh and trusts its single result, so a genuine
-- multi-fleet staff member has no way to pick which fleet they're
-- viewing. A real switcher (a persisted "current fleet" choice) is a
-- separate, larger feature left open; this closes the immediate bug by
-- making the pick deterministic, so the same account always lands on
-- the same fleet instead of a different one on every reload.
create or replace function public.my_managed_fleet()
 returns jsonb language sql stable security definer set search_path to 'public'
as $function$
  SELECT jsonb_build_object(
    'fleet_id', f.id, 'name', f.name, 'is_owner', f.owning_portal_user_id = current_portal_user_id(),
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
