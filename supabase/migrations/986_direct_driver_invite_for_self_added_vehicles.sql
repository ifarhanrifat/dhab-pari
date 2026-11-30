-- Migration 986: real gap found live, 2026-11-30 — a fleet owner who
-- self-adds their own vehicle (create_fleet_vehicle_direct, no admin
-- review — "Add a bus"/"Add a machine") had no committee-free way to
-- hand that vehicle to a hired operator. set_vehicle_primary_driver and
-- my_fleet_drivers() both require an existing fleet_staff row with
-- role='driver', and the ONLY path that ever created one was
-- admin_approve_vehicle_registration (893) — meaning the operator had to
-- submit and get a committee-approved vehicle registration of their own,
-- even though they'd never own a vehicle and would only ever operate the
-- owner's. invite_fleet_staff (946) explicitly rejected role='driver' for
-- exactly this reason, back when "driver" always meant "brings a new
-- vehicle." That assumption no longer holds once an owner can add a
-- vehicle themselves — this migration adds the missing direct path
-- alongside the existing vehicle-registration one, which stays
-- untouched for the case where a driver really is bringing their own
-- new vehicle into the fleet.

ALTER TABLE fleet_staff_invites DROP CONSTRAINT fleet_staff_invites_role_check;
ALTER TABLE fleet_staff_invites ADD CONSTRAINT fleet_staff_invites_role_check
  CHECK (role IN ('staff', 'booking_officer', 'terminal_manager', 'accountant', 'other', 'driver'));

-- invite_fleet_staff (final body: 946) — true-replace, same signature.
-- Only change: role='driver' is now accepted (fleet_staff.role and
-- fleet_staff_invites.role both already allow it) instead of rejected.
CREATE OR REPLACE FUNCTION invite_fleet_staff(p_fleet_id uuid, p_phone varchar, p_role varchar) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_phone varchar := trim(coalesce(p_phone, ''));
  v_found record;
  v_code varchar;
  v_attempt int := 0;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM fleets WHERE id = p_fleet_id AND owning_portal_user_id = current_portal_user_id()) THEN
    RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF v_phone = '' THEN RAISE EXCEPTION 'Enter a phone number.' USING ERRCODE = 'P0001'; END IF;
  IF p_role NOT IN ('staff', 'booking_officer', 'terminal_manager', 'accountant', 'other', 'driver') THEN
    RAISE EXCEPTION 'Unknown role.' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_found FROM find_portal_user_by_mobile(v_phone);
  IF v_found.id IS NOT NULL THEN
    INSERT INTO fleet_staff (fleet_id, portal_user_id, role) VALUES (p_fleet_id, v_found.id, p_role)
      ON CONFLICT (fleet_id, portal_user_id) DO UPDATE SET role = EXCLUDED.role;
    -- Recorded as an already-redeemed invite too, purely so the one
    -- unified list below shows every onboarding the same way, pending
    -- or not — not a second access grant (fleet_staff is what actually
    -- grants access, same row either branch touches).
    INSERT INTO fleet_staff_invites (fleet_id, invited_phone, role, code, invited_by_portal_user_id, expires_at, redeemed_by_portal_user_id, redeemed_at)
    VALUES (p_fleet_id, v_phone, p_role, 'N/A', current_portal_user_id(), now(), v_found.id, now());
    PERFORM log_fleet_action(p_fleet_id, 'staff_invited_and_added', jsonb_build_object('portal_user_id', v_found.id, 'role', p_role));
    RETURN jsonb_build_object('status', 'added', 'full_name', v_found.full_name);
  END IF;

  DELETE FROM fleet_staff_invites WHERE fleet_id = p_fleet_id AND invited_phone = v_phone AND redeemed_at IS NULL;

  LOOP
    v_code := lpad(floor(random() * 1000000)::text, 6, '0');
    BEGIN
      INSERT INTO fleet_staff_invites (fleet_id, invited_phone, role, code, invited_by_portal_user_id, expires_at)
      VALUES (p_fleet_id, v_phone, p_role, v_code, current_portal_user_id(), now() + interval '7 days');
      EXIT;
    EXCEPTION WHEN unique_violation THEN
      v_attempt := v_attempt + 1;
      IF v_attempt >= 8 THEN RAISE EXCEPTION 'Could not generate a unique invite code — try again.' USING ERRCODE = 'P0001'; END IF;
    END;
  END LOOP;

  PERFORM log_fleet_action(p_fleet_id, 'staff_invited', jsonb_build_object('phone', v_phone, 'role', p_role));
  RETURN jsonb_build_object('status', 'invited', 'code', v_code);
END;
$$;
