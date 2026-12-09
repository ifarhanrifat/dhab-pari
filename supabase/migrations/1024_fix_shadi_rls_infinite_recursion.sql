-- Real bug found while testing the shadi fixes above (not reported by
-- a user yet -- the app itself never hits this, since every shadi read
-- already goes through a SECURITY DEFINER RPC, which bypasses RLS
-- entirely): a plain authenticated SELECT against either shadi_events
-- or shadi_vehicle_requests errors out with "infinite recursion
-- detected in policy" (42P17). Confirmed directly: even
-- `SELECT count(*) FROM shadi_vehicle_requests` as an authenticated
-- role fails this way.
--
-- Root cause: the two tables' own read policies check each other.
-- shadi_vehicle_requests_parties_read checks "does shadi_events say I
-- own this event" (queries shadi_events, itself RLS-protected) and
-- shadi_events_parties_read checks "does shadi_vehicle_requests say I
-- own one of its vehicles" (queries shadi_vehicle_requests, itself
-- RLS-protected) -- evaluating either policy requires evaluating the
-- other, forever.
--
-- Fix: move each cross-table check into its own small SECURITY
-- DEFINER helper function. A SECURITY DEFINER function runs as its
-- owner for the duration of its body, bypassing RLS on the tables it
-- queries internally (the same reason current_admin_permission() etc.
-- never recurse) -- so a policy calling the helper no longer re-enters
-- the other table's own RLS evaluation. Every other condition in both
-- policies (tenant_id, current_admin_permission, the vehicles-only
-- check) is untouched -- vehicles' own policy doesn't reference either
-- of these two tables, so that part was never actually recursive.

CREATE OR REPLACE FUNCTION shadi_event_owned_by_me(p_event_id uuid) RETURNS boolean AS $$
  SELECT EXISTS (SELECT 1 FROM shadi_events e WHERE e.id = p_event_id AND e.portal_user_id = current_portal_user_id());
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION shadi_event_owned_by_me(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION shadi_event_owned_by_me(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION shadi_event_has_my_vehicle_request(p_event_id uuid) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM shadi_vehicle_requests r JOIN vehicles v ON v.id = r.vehicle_id
    WHERE r.event_id = p_event_id AND v.portal_user_id = current_portal_user_id()
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION shadi_event_has_my_vehicle_request(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION shadi_event_has_my_vehicle_request(uuid) TO authenticated;

ALTER POLICY "shadi_vehicle_requests_parties_read" ON shadi_vehicle_requests
  USING (
    (tenant_id = my_tenant_id()) AND (
      current_admin_permission('manage_parties')
      OR EXISTS (SELECT 1 FROM vehicles v WHERE v.id = shadi_vehicle_requests.vehicle_id AND v.portal_user_id = current_portal_user_id())
      OR shadi_event_owned_by_me(shadi_vehicle_requests.event_id)
    )
  );

ALTER POLICY "shadi_events_parties_read" ON shadi_events
  USING (
    (tenant_id = my_tenant_id()) AND (
      current_admin_permission('manage_parties')
      OR portal_user_id = current_portal_user_id()
      OR shadi_event_has_my_vehicle_request(shadi_events.id)
    )
  );
