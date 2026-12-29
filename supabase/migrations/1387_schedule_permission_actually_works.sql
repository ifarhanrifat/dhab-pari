-- Migration 1387: Round 7, item A2 — "Staff permission 'شیڈول' does
-- nothing."
--
-- Three real, separate gaps found behind one complaint:
--
-- 1. my_fleet_staff_context (926) only ever computed bookings_unlocked
--    -- no page anywhere ever learns whether the current staff member's
--    role has been granted 'schedule'. /portal/my-vehicle/routes gates
--    its entire page on `isFleetOwner || fleetStaffRole === 'fleet_manager'`
--    (own file, 2026-12-24) and never consults the permission grant at
--    all, so granting 'schedule' to a role changes nothing on the page
--    a staff member actually sees, even though the RPC layer itself
--    (945's fleet_staff_schedule_blocked) already honors the grant
--    correctly. Added schedule_unlocked, computed from v_role (the
--    caller's own role) rather than bookings_unlocked's hardcoded
--    'accountant' -- 'schedule' is a WIDEN-style grantable permission
--    for any of the five roles, not an accountant-specific unlock.
--
-- 2. set_fleet_role_permission never logged anything at all -- but a
--    THIRD instance of the "stale-base regression" bug class found
--    this engagement (after route_departure_chalan in Round 6 and
--    my_fleet_staff in Round 7's own A1): migration 887 added exactly
--    this logging (confirmed via its own commit message: "885 claimed
--    permission grants get logged ... but the log_fleet_action call
--    was never actually added"), then 926, 945 AND 1138 each
--    true-replaced the function from an un-fixed body in turn,
--    silently dropping 887's fix three more times. Restored here, on
--    top of 1138's role list -- true-latest is 1138's ('terminal_staff',
--    'accountant'), the REAL fleet_staff.role taxonomy; 945's own
--    ('staff', 'booking_officer', 'terminal_manager', 'other') values
--    never existed as real fleet_staff rows post-1138's consolidation
--    migration, confirmed live (fleet_staff.role only ever contains
--    accountant/fleet_manager/driver/terminal_staff).
--
-- 3. The toggle's own save handler (fleet/staff/page.tsx) showed no
--    toast on success at all -- fixed in the same frontend commit as
--    this migration, not here (nothing to migrate).

CREATE OR REPLACE FUNCTION set_fleet_role_permission(p_fleet_id uuid, p_role varchar, p_module varchar, p_can_edit boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_portal_user_id uuid := current_portal_user_id();
BEGIN
  IF NOT EXISTS (SELECT 1 FROM fleets WHERE id = p_fleet_id AND owning_portal_user_id = v_portal_user_id) THEN
    RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF p_role NOT IN ('terminal_staff', 'accountant') THEN RAISE EXCEPTION 'Unknown role.' USING ERRCODE = 'P0001'; END IF;
  IF p_module NOT IN ('staff_payroll', 'cash', 'bookings', 'schedule') THEN RAISE EXCEPTION 'Unknown module.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO fleet_role_permissions (fleet_id, role, module, can_edit, granted_by_portal_user_id)
  VALUES (p_fleet_id, p_role, p_module, p_can_edit, v_portal_user_id)
  ON CONFLICT (fleet_id, role, module) DO UPDATE SET can_edit = EXCLUDED.can_edit, granted_at = now(), granted_by_portal_user_id = EXCLUDED.granted_by_portal_user_id;
  PERFORM log_fleet_action(p_fleet_id, 'role_permission_set', jsonb_build_object('role', p_role, 'module', p_module, 'can_edit', p_can_edit));
END;
$$;

CREATE OR REPLACE FUNCTION my_fleet_staff_context(p_fleet_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_is_owner boolean; v_role varchar; v_counter_id uuid;
BEGIN
  v_is_owner := EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id());
  SELECT role, counter_id INTO v_role, v_counter_id FROM fleet_staff WHERE fleet_id = p_fleet_id AND portal_user_id = current_portal_user_id();
  IF NOT v_is_owner AND v_role IS NULL THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;
  RETURN jsonb_build_object(
    'is_owner', v_is_owner, 'role', v_role, 'counter_id', v_counter_id,
    'bookings_unlocked', fleet_staff_role_has_permission(p_fleet_id, 'accountant', 'bookings'),
    'schedule_unlocked', v_is_owner OR v_role = 'fleet_manager' OR fleet_staff_role_has_permission(p_fleet_id, v_role, 'schedule')
  );
END;
$$;
