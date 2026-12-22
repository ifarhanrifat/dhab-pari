-- 2026-12-23: Section 3 of the live-review fix list — reduce fleet_staff
-- from 7 roles to 4 (plus the owner, who isn't a role value at all):
--   staff, manager            -> fleet_manager   (buses, drivers, routes,
--                                                  trips, bookings,
--                                                  counters, schedules; no
--                                                  payouts/bank/salaries/
--                                                  staff invites/deleting
--                                                  the fleet)
--   booking_officer,
--   terminal_manager, other   -> terminal_staff  (tied to one counter;
--                                                  sells/boards seats,
--                                                  counter cash; no fleet
--                                                  reports, no bus/driver
--                                                  changes, no "Add bus")
--   accountant                -> accountant      (unchanged name; cash,
--                                                  remittances, expenses,
--                                                  salaries, reports; can
--                                                  view but not change
--                                                  bookings; no buses/bus
--                                                  settings/driver changes)
--   driver                    -> driver          (unchanged)
-- Permission ticks (fleet_role_permissions) stay exactly as before —
-- extras the owner grants on top of the baseline, never a default — only
-- the configurable role set shrinks from 4 to 2 (terminal_staff,
-- accountant), since fleet_manager/driver get no extras by design, same
-- as before. "Other"'s own granted extras are intentionally dropped on
-- merge ("Other to terminal staff with no extras"); booking_officer's and
-- terminal_manager's extras carry forward (OR'd together per module).

-- ---------------------------------------------------------------------
-- 1. Data migration (before touching any CHECK constraint, so old and
--    new values are both valid mid-migration).
-- ---------------------------------------------------------------------

ALTER TABLE public.fleet_staff DROP CONSTRAINT IF EXISTS fleet_staff_role_check;
ALTER TABLE public.fleet_staff_invites DROP CONSTRAINT IF EXISTS fleet_staff_invites_role_check;
ALTER TABLE public.fleet_role_permissions DROP CONSTRAINT IF EXISTS fleet_role_permissions_role_check;

UPDATE public.fleet_staff SET role = CASE role
  WHEN 'staff' THEN 'fleet_manager' WHEN 'manager' THEN 'fleet_manager'
  WHEN 'booking_officer' THEN 'terminal_staff' WHEN 'terminal_manager' THEN 'terminal_staff' WHEN 'other' THEN 'terminal_staff'
  ELSE role END
WHERE role IN ('staff', 'manager', 'booking_officer', 'terminal_manager', 'other');

UPDATE public.fleet_staff_invites SET role = CASE role
  WHEN 'staff' THEN 'fleet_manager' WHEN 'manager' THEN 'fleet_manager'
  WHEN 'booking_officer' THEN 'terminal_staff' WHEN 'terminal_manager' THEN 'terminal_staff' WHEN 'other' THEN 'terminal_staff'
  ELSE role END
WHERE role IN ('staff', 'manager', 'booking_officer', 'terminal_manager', 'other');

-- fleet_role_permissions: drop Other's (and any Staff's) extras entirely,
-- merge Booking Officer + Terminal Manager into one terminal_staff row
-- per fleet/module (true if either had it granted).
DELETE FROM public.fleet_role_permissions WHERE role IN ('staff', 'other');

CREATE TEMP TABLE merged_terminal_staff_perms AS
SELECT fleet_id, 'terminal_staff'::varchar AS role, module, bool_or(can_edit) AS can_edit,
       (array_agg(granted_by_portal_user_id ORDER BY granted_at DESC))[1] AS granted_by_portal_user_id
FROM public.fleet_role_permissions
WHERE role IN ('booking_officer', 'terminal_manager')
GROUP BY fleet_id, module;

DELETE FROM public.fleet_role_permissions WHERE role IN ('booking_officer', 'terminal_manager');

INSERT INTO public.fleet_role_permissions (fleet_id, role, module, can_edit, granted_by_portal_user_id)
SELECT fleet_id, role, module, can_edit, granted_by_portal_user_id FROM merged_terminal_staff_perms;

DROP TABLE merged_terminal_staff_perms;

-- Column default was 'staff' (now invalid) — add_fleet_staff's quick-add
-- path (phone already has an account, no role picked yet) relies on it.
ALTER TABLE public.fleet_staff ALTER COLUMN role SET DEFAULT 'fleet_manager';

ALTER TABLE public.fleet_staff ADD CONSTRAINT fleet_staff_role_check
  CHECK (role IN ('fleet_manager', 'terminal_staff', 'accountant', 'driver'));
ALTER TABLE public.fleet_staff_invites ADD CONSTRAINT fleet_staff_invites_role_check
  CHECK (role IN ('fleet_manager', 'terminal_staff', 'accountant', 'driver'));
ALTER TABLE public.fleet_role_permissions ADD CONSTRAINT fleet_role_permissions_role_check
  CHECK (role IN ('terminal_staff', 'accountant'));

-- ---------------------------------------------------------------------
-- 2. Terminal staff must have a counter — enforced at invite time below;
--    fleet_staff_invites needs somewhere to carry that counter through
--    to redemption.
-- ---------------------------------------------------------------------
ALTER TABLE public.fleet_staff_invites ADD COLUMN IF NOT EXISTS counter_id uuid REFERENCES public.fleet_counters(id) ON DELETE SET NULL;

-- ---------------------------------------------------------------------
-- 3. Functions referencing the old role list or old role literals.
-- ---------------------------------------------------------------------

-- Adding a new trailing DEFAULT param to an existing function needs an
-- explicit drop of the old exact signature first, or Postgres keeps both
-- as separate overloads — any caller passing exactly the original 3 named
-- params (as the frontend does today) becomes ambiguous between them.
DROP FUNCTION IF EXISTS public.invite_fleet_staff(uuid, character varying, character varying);

CREATE OR REPLACE FUNCTION public.invite_fleet_staff(p_fleet_id uuid, p_phone character varying, p_role character varying, p_counter_id uuid DEFAULT NULL::uuid)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'public'
AS $function$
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
  IF p_role NOT IN ('fleet_manager', 'terminal_staff', 'accountant', 'driver') THEN
    RAISE EXCEPTION 'Unknown role.' USING ERRCODE = 'P0001';
  END IF;
  IF p_role = 'terminal_staff' AND p_counter_id IS NULL THEN
    RAISE EXCEPTION 'Terminal staff must have a counter.' USING ERRCODE = 'P0001';
  END IF;
  IF p_counter_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM fleet_counters WHERE id = p_counter_id AND fleet_id = p_fleet_id) THEN
    RAISE EXCEPTION 'That counter is not part of this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_found FROM find_portal_user_by_mobile(v_phone);
  IF v_found.id IS NOT NULL THEN
    INSERT INTO fleet_staff (fleet_id, portal_user_id, role, counter_id) VALUES (p_fleet_id, v_found.id, p_role, p_counter_id)
      ON CONFLICT (fleet_id, portal_user_id) DO UPDATE SET role = EXCLUDED.role, counter_id = EXCLUDED.counter_id;
    INSERT INTO fleet_staff_invites (fleet_id, invited_phone, role, counter_id, code, invited_by_portal_user_id, expires_at, redeemed_by_portal_user_id, redeemed_at)
    VALUES (p_fleet_id, v_phone, p_role, p_counter_id, 'N/A', current_portal_user_id(), now(), v_found.id, now());
    PERFORM log_fleet_action(p_fleet_id, 'staff_invited_and_added', jsonb_build_object('portal_user_id', v_found.id, 'role', p_role));
    RETURN jsonb_build_object('status', 'added', 'full_name', v_found.full_name);
  END IF;

  DELETE FROM fleet_staff_invites WHERE fleet_id = p_fleet_id AND invited_phone = v_phone AND redeemed_at IS NULL;

  LOOP
    v_code := lpad(floor(random() * 1000000)::text, 6, '0');
    BEGIN
      INSERT INTO fleet_staff_invites (fleet_id, invited_phone, role, counter_id, code, invited_by_portal_user_id, expires_at)
      VALUES (p_fleet_id, v_phone, p_role, p_counter_id, v_code, current_portal_user_id(), now() + interval '7 days');
      EXIT;
    EXCEPTION WHEN unique_violation THEN
      v_attempt := v_attempt + 1;
      IF v_attempt >= 8 THEN RAISE EXCEPTION 'Could not generate a unique invite code — try again.' USING ERRCODE = 'P0001'; END IF;
    END;
  END LOOP;

  PERFORM log_fleet_action(p_fleet_id, 'staff_invited', jsonb_build_object('phone', v_phone, 'role', p_role));
  RETURN jsonb_build_object('status', 'invited', 'code', v_code);
END;
$function$;

-- The DROP FUNCTION above also dropped any grants tied to the old
-- signature — reapply them for the new one.
REVOKE ALL ON FUNCTION public.invite_fleet_staff(uuid, character varying, character varying, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.invite_fleet_staff(uuid, character varying, character varying, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.set_fleet_staff_role(p_fleet_staff_id uuid, p_role character varying)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE v_fleet_id uuid;
BEGIN
  SELECT fs.fleet_id INTO v_fleet_id FROM fleet_staff fs JOIN fleets f ON f.id = fs.fleet_id WHERE fs.id = p_fleet_staff_id AND f.owning_portal_user_id = current_portal_user_id();
  IF v_fleet_id IS NULL THEN
    RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF p_role NOT IN ('fleet_manager', 'terminal_staff', 'accountant', 'driver') THEN
    RAISE EXCEPTION 'Unknown role.' USING ERRCODE = 'P0001';
  END IF;
  UPDATE fleet_staff SET role = p_role WHERE id = p_fleet_staff_id;
  PERFORM log_fleet_action(v_fleet_id, 'staff_role_set', jsonb_build_object('fleet_staff_id', p_fleet_staff_id, 'role', p_role));
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_fleet_role_permission(p_fleet_id uuid, p_role character varying, p_module character varying, p_can_edit boolean)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'public'
AS $function$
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
END;
$function$;

CREATE OR REPLACE FUNCTION public.fleet_role_permissions_matrix(p_fleet_id uuid)
RETURNS TABLE(role character varying, module character varying, can_edit boolean)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT r.role, m.module, COALESCE(p.can_edit, false)
  FROM (VALUES ('terminal_staff'), ('accountant')) AS r(role)
  CROSS JOIN (VALUES ('staff_payroll'), ('cash'), ('bookings'), ('schedule')) AS m(module)
  LEFT JOIN fleet_role_permissions p ON p.fleet_id = p_fleet_id AND p.role = r.role AND p.module = m.module
  WHERE EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id());
$function$;

CREATE OR REPLACE FUNCTION public.redeem_fleet_staff_invite(p_code character varying)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE v_portal_user_id uuid := current_portal_user_id(); inv fleet_staff_invites%ROWTYPE; v_fleet_name varchar;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO inv FROM fleet_staff_invites WHERE code = trim(coalesce(p_code, '')) AND redeemed_at IS NULL AND expires_at > now() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That code is invalid or has expired.' USING ERRCODE = 'P0001'; END IF;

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

-- my_fleet_staff: add mobile/username so two staff sharing a display
-- name can be told apart on the directory card.
CREATE OR REPLACE FUNCTION public.my_fleet_staff(p_fleet_id uuid)
RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', fs.id, 'portal_user_id', fs.portal_user_id, 'full_name', pu.full_name, 'mobile', pu.mobile, 'username', pu.username, 'added_at', fs.added_at,
    'counter_id', fs.counter_id, 'counter_city', c.city, 'counter_name', c.name,
    'home_terminal_id', fs.home_terminal_id, 'home_terminal_city', ht.city, 'home_terminal_name', ht.name,
    'role', fs.role, 'commission_amount_pkr', fs.commission_amount_pkr,
    'commission_this_month_pkr', (
      SELECT COALESCE(SUM(fc.amount_pkr), 0) FROM fleet_staff_commissions fc
      WHERE fc.fleet_staff_id = fs.id AND fc.status = 'earned'
        AND date_trunc('month', fc.created_at AT TIME ZONE 'Asia/Karachi') = date_trunc('month', now() AT TIME ZONE 'Asia/Karachi')
    ),
    'overtime_this_month_pkr', (
      SELECT COALESCE(SUM(oe.amount_pkr), 0) FROM fleet_staff_overtime_entries oe
      WHERE oe.fleet_staff_id = fs.id
        AND date_trunc('month', oe.work_date) = date_trunc('month', (now() AT TIME ZONE 'Asia/Karachi')::date)
    ),
    'current_monthly_salary_pkr', (
      SELECT fss.monthly_salary_pkr FROM fleet_staff_salaries fss
      WHERE fss.fleet_staff_id = fs.id ORDER BY fss.effective_from DESC, fss.created_at DESC LIMIT 1
    ),
    'license_number', fs.license_number, 'license_expiry', fs.license_expiry, 'cnic_number', fs.cnic_number,
    'date_of_birth', fs.date_of_birth, 'blood_group', fs.blood_group, 'medical_report_url', fs.medical_report_url, 'photo_url', fs.photo_url
  ) ORDER BY fs.added_at), '[]'::jsonb)
  FROM fleet_staff fs JOIN portal_users pu ON pu.id = fs.portal_user_id
  LEFT JOIN fleet_counters c ON c.id = fs.counter_id
  LEFT JOIN fleet_counters ht ON ht.id = fs.home_terminal_id
  WHERE fs.fleet_id = p_fleet_id AND EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id());
$function$;

-- my_fleet_staff_invites: real bug — this showed the role the person was
-- INVITED as (i.role, frozen at invite time) even after the owner later
-- changed their actual role in the directory via set_fleet_staff_role,
-- so a redeemed invite could show a stale role that no longer matches
-- fleet_staff.role. Now shows the live current role for anyone redeemed.
CREATE OR REPLACE FUNCTION public.my_fleet_staff_invites(p_fleet_id uuid)
RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', i.id, 'invited_phone', i.invited_phone, 'role', COALESCE(fs.role, i.role), 'code', i.code, 'created_at', i.created_at, 'expires_at', i.expires_at,
    'redeemed_at', i.redeemed_at, 'redeemed_full_name', pu.full_name
  ) ORDER BY i.created_at DESC), '[]'::jsonb)
  FROM fleet_staff_invites i
  LEFT JOIN portal_users pu ON pu.id = i.redeemed_by_portal_user_id
  LEFT JOIN fleet_staff fs ON fs.fleet_id = i.fleet_id AND fs.portal_user_id = i.redeemed_by_portal_user_id
  WHERE i.fleet_id = p_fleet_id AND EXISTS (SELECT 1 FROM fleets f WHERE f.id = i.fleet_id AND f.owning_portal_user_id = current_portal_user_id());
$function$;

-- fleet_staff_schedule_blocked: fleet_manager now has unconditional
-- schedule access per the new role spec (not a grantable extra), so it's
-- exempted from the "blocked unless granted" default the other roles
-- still get.
CREATE OR REPLACE FUNCTION public.fleet_staff_schedule_blocked(p_vehicle_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT EXISTS (
    SELECT 1 FROM vehicles v JOIN fleet_staff fs ON fs.fleet_id = v.fleet_id
    WHERE v.id = p_vehicle_id AND v.fleet_id IS NOT NULL AND fs.portal_user_id = current_portal_user_id() AND fs.role != 'fleet_manager'
  )
  AND NOT EXISTS (
    SELECT 1 FROM vehicles v JOIN fleets f ON f.id = v.fleet_id
    WHERE v.id = p_vehicle_id AND f.owning_portal_user_id = current_portal_user_id()
  )
  AND NOT fleet_staff_role_has_permission(
    (SELECT fleet_id FROM vehicles WHERE id = p_vehicle_id),
    (SELECT fs.role FROM vehicles v JOIN fleet_staff fs ON fs.fleet_id = v.fleet_id WHERE v.id = p_vehicle_id AND fs.portal_user_id = current_portal_user_id()),
    'schedule'
  );
$function$;

-- can_administer_vehicle: was "any non-driver staff" — now "owner, a solo
-- vehicle's own operator, or a fleet_manager" per the new spec (terminal
-- staff/accountant explicitly get no bus/driver changes, no "Add bus",
-- no bus Settings).
CREATE OR REPLACE FUNCTION public.can_administer_vehicle(p_vehicle_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT (
    EXISTS (SELECT 1 FROM vehicles v WHERE v.id = p_vehicle_id AND v.portal_user_id = current_portal_user_id())
    OR EXISTS (SELECT 1 FROM vehicles v JOIN fleets f ON f.id = v.fleet_id WHERE v.id = p_vehicle_id AND f.owning_portal_user_id = current_portal_user_id())
    OR EXISTS (SELECT 1 FROM vehicles v JOIN fleet_staff fs ON fs.fleet_id = v.fleet_id WHERE v.id = p_vehicle_id AND fs.portal_user_id = current_portal_user_id() AND fs.role = 'fleet_manager')
  ) AND NOT is_fleet_employee_driver(p_vehicle_id);
$function$;

-- create_fleet_counter / update_fleet_counter: fleet_manager now also
-- manages counters per the new spec ("buses, drivers, routes, trips,
-- bookings, counters and schedules") — was owner-only.
CREATE OR REPLACE FUNCTION public.fleet_viewer_is_owner_or_fleet_manager(p_fleet_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id() AND fs.role = 'fleet_manager');
$$;

REVOKE ALL ON FUNCTION public.fleet_viewer_is_owner_or_fleet_manager(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fleet_viewer_is_owner_or_fleet_manager(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.create_fleet_counter(p_fleet_id uuid, p_city character varying, p_name character varying DEFAULT NULL::character varying)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE v_id uuid;
BEGIN
  IF NOT fleet_viewer_is_owner_or_fleet_manager(p_fleet_id) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF trim(coalesce(p_city, '')) = '' THEN RAISE EXCEPTION 'Enter the counter''s city.' USING ERRCODE = 'P0001'; END IF;
  INSERT INTO fleet_counters (fleet_id, city, name) VALUES (p_fleet_id, trim(p_city), nullif(trim(coalesce(p_name, '')), ''))
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_fleet_counter(p_fleet_id uuid, p_city character varying, p_name character varying DEFAULT NULL::character varying, p_lat numeric DEFAULT NULL::numeric, p_lng numeric DEFAULT NULL::numeric, p_cash_office_code character varying DEFAULT NULL::character varying)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE v_id uuid;
BEGIN
  IF NOT fleet_viewer_is_owner_or_fleet_manager(p_fleet_id) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF trim(coalesce(p_city, '')) = '' THEN RAISE EXCEPTION 'Enter the counter''s city.' USING ERRCODE = 'P0001'; END IF;
  INSERT INTO fleet_counters (fleet_id, city, name, lat, lng, cash_office_code)
  VALUES (p_fleet_id, trim(p_city), nullif(trim(coalesce(p_name, '')), ''), p_lat, p_lng, nullif(trim(coalesce(p_cash_office_code, '')), ''))
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.update_fleet_counter(p_counter_id uuid, p_city character varying, p_name character varying DEFAULT NULL::character varying, p_lat numeric DEFAULT NULL::numeric, p_lng numeric DEFAULT NULL::numeric, p_cash_office_code character varying DEFAULT NULL::character varying)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE v_fleet_id uuid;
BEGIN
  SELECT c.fleet_id INTO v_fleet_id FROM fleet_counters c WHERE c.id = p_counter_id;
  IF v_fleet_id IS NULL OR NOT fleet_viewer_is_owner_or_fleet_manager(v_fleet_id) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF trim(coalesce(p_city, '')) = '' THEN RAISE EXCEPTION 'Enter the counter''s city.' USING ERRCODE = 'P0001'; END IF;

  UPDATE fleet_counters SET
    city = trim(p_city), name = nullif(trim(coalesce(p_name, '')), ''),
    lat = p_lat, lng = p_lng, cash_office_code = nullif(trim(coalesce(p_cash_office_code, '')), '')
  WHERE id = p_counter_id;
END;
$function$;
