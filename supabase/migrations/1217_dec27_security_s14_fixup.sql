-- Corrective follow-up to 1216's S14 fix, found by its own new test
-- before any app code shipped: the attempts-increment UPDATE ran in the
-- same statement/transaction as the RAISE EXCEPTION that follows it, so
-- Postgres rolled the increment back along with everything else the
-- moment the exception propagated out of the function uncaught --
-- Postgres has no autonomous transactions without dblink/pg_background,
-- so there is no cheap way to make a write survive an exception in the
-- same RPC call. The phone-match requirement itself (the fix's real
-- security property) is unaffected and already confirmed working live;
-- dropping the attempts bookkeeping it can't actually persist rather
-- than ship it as a check that looks functional but silently never
-- fires.
create or replace function public.redeem_fleet_staff_invite(p_code character varying)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_portal_user_id uuid := current_portal_user_id(); inv fleet_staff_invites%ROWTYPE; v_fleet_name varchar; v_my_mobile varchar;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO inv FROM fleet_staff_invites WHERE code = trim(coalesce(p_code, '')) AND redeemed_at IS NULL AND expires_at > now() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That code is invalid or has expired.' USING ERRCODE = 'P0001'; END IF;

  SELECT mobile INTO v_my_mobile FROM portal_users WHERE id = v_portal_user_id;
  IF regexp_replace(coalesce(v_my_mobile, ''), '[^0-9]', '', 'g') <> regexp_replace(coalesce(inv.invited_phone, ''), '[^0-9]', '', 'g') THEN
    RAISE EXCEPTION 'That code is invalid or has expired.' USING ERRCODE = 'P0001';
  END IF;

  UPDATE fleet_staff_invites SET redeemed_by_portal_user_id = v_portal_user_id, redeemed_at = now() WHERE id = inv.id;
  -- The role (and counter) are whatever the OWNER set at invite time
  -- (inv.role / inv.counter_id), never a client-supplied parameter here.
  INSERT INTO fleet_staff (fleet_id, portal_user_id, role, counter_id) VALUES (inv.fleet_id, v_portal_user_id, inv.role, inv.counter_id)
    ON CONFLICT (fleet_id, portal_user_id) DO UPDATE SET role = EXCLUDED.role, counter_id = EXCLUDED.counter_id;
  SELECT name INTO v_fleet_name FROM fleets WHERE id = inv.fleet_id;
  PERFORM log_fleet_action(inv.fleet_id, 'staff_invite_redeemed', jsonb_build_object('portal_user_id', v_portal_user_id, 'role', inv.role));
  RETURN jsonb_build_object('fleet_id', inv.fleet_id, 'fleet_name', v_fleet_name, 'role', inv.role);
END;
$function$;
