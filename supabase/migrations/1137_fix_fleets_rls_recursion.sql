-- Fixes a bug introduced by migration 1136, caught immediately via live RLS
-- impersonation testing before any real traffic hit it: the new
-- fleets_owner_read policy ran a bare subquery against fleet_staff inline,
-- which triggers fleet_staff's own RLS (itself referencing fleets),
-- producing 42P17 infinite recursion for any non-owner caller. The old
-- is_fleet_staff_of(id) avoided this by being a SECURITY DEFINER function
-- (runs as the function owner, bypassing RLS on the tables it queries) —
-- same fix here: wrap the cash-permission check in its own SECURITY
-- DEFINER function instead of inlining it into the policy.

CREATE OR REPLACE FUNCTION public.fleet_viewer_has_cash_permission(p_fleet_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT fleet_staff_role_has_permission(
    p_fleet_id,
    (SELECT fs.role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id()),
    'cash'
  );
$$;

REVOKE ALL ON FUNCTION public.fleet_viewer_has_cash_permission(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fleet_viewer_has_cash_permission(uuid) TO authenticated;

DROP POLICY IF EXISTS fleets_owner_read ON public.fleets;
CREATE POLICY fleets_owner_read ON public.fleets FOR SELECT
USING (
  (owning_portal_user_id = current_portal_user_id())
  OR current_admin_permission('manage_parties'::character varying)
  OR fleet_viewer_has_cash_permission(id)
);
