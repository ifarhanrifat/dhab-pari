-- Migration 988: 'manager' was added as a real fleet_staff role in 980
-- (table CHECK + set_fleet_staff_role both already accept it), but 986
-- — written after 980, to add role='driver' to the invite path — redid
-- fleet_staff_invites' own CHECK constraint and invite_fleet_staff's
-- validation list from scratch and never carried 'manager' over. Net
-- effect: a fleet owner could promote an EXISTING staff member to
-- manager (via set_fleet_staff_role), but could never invite someone
-- directly as a manager — invite_fleet_staff rejected it as an unknown
-- role. This is the direct backend fix for the frontend staff page now
-- offering "Manager" in its invite dropdown.

ALTER TABLE fleet_staff_invites DROP CONSTRAINT fleet_staff_invites_role_check;
ALTER TABLE fleet_staff_invites ADD CONSTRAINT fleet_staff_invites_role_check
  CHECK (role IN ('staff', 'booking_officer', 'terminal_manager', 'accountant', 'other', 'driver', 'manager'));

-- invite_fleet_staff (final body: 986) — true-replace, same signature.
-- Only change: role='manager' is now accepted.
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
  IF p_role NOT IN ('staff', 'booking_officer', 'terminal_manager', 'accountant', 'other', 'driver', 'manager') THEN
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
