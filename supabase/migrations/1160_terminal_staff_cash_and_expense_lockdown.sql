-- Terminal-staff cash & expense lockdown (fixes 1 & 2 from Rizwan's live
-- test of qastaffpeshawar, 2026-12-24).
--
-- Fix 1 (cash page): terminal_staff was granted the fleet's 'cash'
-- permission so they could record their OWN counter's handover, but every
-- RPC behind /portal/fleet/cash checked only "does this role have cash
-- permission at all" -- never which counter -- so a terminal_staff
-- account saw and could remit EVERY counter and EVERY driver's cash
-- fleet-wide, plus the fleet's bank/Easypaisa details (via a raw
-- `.from('fleets').select(...)`, which fleets_owner_read's own
-- fleet_viewer_has_cash_permission(id) branch allowed for the same
-- reason). Real ask: terminal_staff sees and remits only their own
-- counter; driver cash and the payment-details banner are owner/
-- accountant only.
--
-- Fix 2 (expenses page): record_vehicle_expense and the
-- vehicle_expenses_manager_read RLS policy both gate on can_manage_vehicle
-- (p_vehicle_id), which grants true to ANY fleet_staff row regardless of
-- role -- can_manage_vehicle is reused by ~20 other functions/policies
-- (manual bookings, route-day assignments, inspections, incidents...)
-- that terminal_staff legitimately needs, so narrowing that shared helper
-- would break all of those. This migration instead adds a narrow
-- terminal_staff carve-out directly on the two things actually in
-- question (every record_vehicle_expense overload + the read policy),
-- leaving can_manage_vehicle itself untouched.

-- ---------------------------------------------------------------------
-- Fix 1: cash page
-- ---------------------------------------------------------------------

-- Counter cash: owner/accountant still see every counter; anyone else
-- with cash permission (terminal_staff) sees only the counter their own
-- fleet_staff row is assigned to.
CREATE OR REPLACE FUNCTION public.fleet_counter_cash_positions(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_result jsonb;
  v_is_owner boolean;
  v_role varchar;
  v_my_counter_id uuid;
BEGIN
  v_is_owner := EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id());
  SELECT fs.role, fs.counter_id INTO v_role, v_my_counter_id FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();

  IF NOT (
    v_is_owner
    OR fleet_staff_role_has_permission(p_fleet_id, v_role, 'cash')
    OR current_admin_permission('manage_parties')
  ) THEN
    RAISE EXCEPTION 'You do not have cash access on this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'counter_id', c.id, 'city', c.city, 'name', c.name,
    'total_collected_pkr', COALESCE(collected.amt, 0), 'total_remitted_pkr', COALESCE(remitted.amt, 0),
    'cash_in_hand_pkr', COALESCE(collected.amt, 0) - COALESCE(remitted.amt, 0)
  ) ORDER BY c.city), '[]'::jsonb) INTO v_result
  FROM fleet_counters c
  LEFT JOIN LATERAL (
    SELECT SUM(mb.total_amount_pkr) AS amt FROM manual_ride_bookings mb
    WHERE mb.counter_id = c.id AND mb.payment_method = 'cash' AND mb.status = 'confirmed'
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r.amount_pkr) AS amt FROM fleet_counter_remittances r WHERE r.counter_id = c.id) remitted ON true
  WHERE c.fleet_id = p_fleet_id
    AND (v_is_owner OR current_admin_permission('manage_parties') OR v_role = 'accountant' OR c.id = v_my_counter_id);
  RETURN v_result;
END;
$function$;

-- Driver/vehicle cash: owner or accountant only from here on -- the
-- generic "has cash permission" check let any cash-permitted staff role
-- (terminal_staff) see every driver's cash fleet-wide, which was never
-- the intent of granting them counter-level cash permission.
CREATE OR REPLACE FUNCTION public.fleet_vehicle_cash_positions(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_result jsonb; v_role varchar;
BEGIN
  SELECT fs.role INTO v_role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
  IF NOT (
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
    OR v_role = 'accountant'
    OR current_admin_permission('manage_parties')
  ) THEN
    RAISE EXCEPTION 'You do not have cash access on this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'vehicle_id', v.id, 'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type, 'vehicle_number', v.vehicle_number,
    'total_collected_pkr', COALESCE(collected.amt, 0), 'total_remitted_pkr', COALESCE(remitted.amt, 0),
    'cash_in_hand_pkr', COALESCE(collected.amt, 0) - COALESCE(remitted.amt, 0)
  ) ORDER BY v.owner_name), '[]'::jsonb) INTO v_result
  FROM vehicles v
  LEFT JOIN LATERAL (
    SELECT
      COALESCE((SELECT SUM(rb.total_amount_pkr) FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id
        WHERE vr.vehicle_id = v.id AND rb.announced_method = 'cash' AND rb.status = 'confirmed'), 0)
      + COALESCE((SELECT SUM(mb.total_amount_pkr) FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id
        WHERE vr.vehicle_id = v.id AND mb.payment_method = 'cash' AND mb.status IN ('confirmed', 'no_show') AND mb.counter_id IS NULL), 0)
    AS amt
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r.amount_pkr) AS amt FROM vehicle_cash_remittances r WHERE r.vehicle_id = v.id) remitted ON true
  WHERE v.fleet_id = p_fleet_id AND v.is_active;
  RETURN v_result;
END;
$function$;

-- Remittance recording: owner/accountant can still remit any counter;
-- anyone else with cash permission (terminal_staff) can only remit the
-- one counter their own fleet_staff row is assigned to.
CREATE OR REPLACE FUNCTION public.record_counter_remittance(p_counter_id uuid, p_amount_pkr numeric, p_note text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_id uuid;
  v_fleet_id uuid;
  v_is_owner boolean;
  v_role varchar;
  v_my_counter_id uuid;
BEGIN
  SELECT c.fleet_id INTO v_fleet_id FROM fleet_counters c WHERE c.id = p_counter_id;
  IF v_fleet_id IS NULL THEN RAISE EXCEPTION 'Counter not found.' USING ERRCODE = 'P0001'; END IF;

  v_is_owner := EXISTS (SELECT 1 FROM fleets f WHERE f.id = v_fleet_id AND f.owning_portal_user_id = v_portal_user_id);
  SELECT fs.role, fs.counter_id INTO v_role, v_my_counter_id FROM fleet_staff fs WHERE fs.fleet_id = v_fleet_id AND fs.portal_user_id = v_portal_user_id;

  IF NOT (
    v_is_owner
    OR v_role = 'accountant'
    OR (fleet_staff_role_has_permission(v_fleet_id, v_role, 'cash') AND v_my_counter_id = p_counter_id)
  ) THEN
    RAISE EXCEPTION 'You do not have remittance access on this counter.' USING ERRCODE = 'P0001';
  END IF;

  IF p_amount_pkr IS NULL OR p_amount_pkr <= 0 THEN RAISE EXCEPTION 'Enter a real amount.' USING ERRCODE = 'P0001'; END IF;
  INSERT INTO fleet_counter_remittances (counter_id, amount_pkr, note, recorded_by_portal_user_id)
  VALUES (p_counter_id, p_amount_pkr, nullif(trim(coalesce(p_note, '')), ''), v_portal_user_id)
  RETURNING id INTO v_id;
  PERFORM log_fleet_action(v_fleet_id, 'counter_remittance_recorded', jsonb_build_object('counter_id', p_counter_id, 'amount_pkr', p_amount_pkr));
  RETURN v_id;
END;
$function$;

-- Pending driver handovers: "record only their own handover" (Rizwan's
-- own words) -- same fleet-wide cash-permission check as counter cash
-- had, scoped the same way: owner/accountant see every pending handover,
-- anyone else with cash permission (terminal_staff) only sees handovers
-- destined for their own counter.
CREATE OR REPLACE FUNCTION public.fleet_pending_driver_handovers(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', h.id, 'amount_pkr', h.amount_pkr, 'travel_date', h.travel_date, 'direction', h.direction, 'note', h.note, 'created_at', h.created_at,
    'route_label', vr.origin || ' → ' || vr.destination, 'vehicle_number', v.vehicle_number,
    'driver_name', pu.full_name, 'counter_label', fc.city
  ) ORDER BY h.created_at), '[]'::jsonb)
  FROM route_driver_cash_handovers h
  JOIN vehicle_routes vr ON vr.id = h.route_id
  JOIN vehicles v ON v.id = vr.vehicle_id
  LEFT JOIN portal_users pu ON pu.id = h.recorded_by
  LEFT JOIN fleet_counters fc ON fc.id = h.received_by_counter_id
  WHERE v.fleet_id = p_fleet_id AND h.status = 'pending'
    AND (
      EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR (SELECT fs.role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id()) = 'accountant'
      OR (
        fleet_staff_role_has_permission(p_fleet_id, (SELECT fs.role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id()), 'cash')
        AND h.received_by_counter_id = (SELECT fs.counter_id FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id())
      )
    );
$function$;

-- Confirming a handover: the read-side scoping above already keeps a
-- terminal_staff account from ever seeing another counter's pending
-- handover in the UI, but the RPC itself allowed confirming ANY handover
-- fleet-wide if called directly -- same own-counter-only scoping as the
-- read, for a role with cash permission that isn't owner/accountant.
CREATE OR REPLACE FUNCTION public.confirm_route_driver_handover(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_route_id uuid; v_fleet_id uuid; v_portal_user_id uuid := current_portal_user_id();
  v_received_by_counter_id uuid; v_role varchar; v_my_counter_id uuid;
BEGIN
  SELECT route_id, received_by_counter_id INTO v_route_id, v_received_by_counter_id
    FROM route_driver_cash_handovers WHERE id = p_id AND status = 'pending' FOR UPDATE;
  IF v_route_id IS NULL THEN RAISE EXCEPTION 'Handover not found or already confirmed.' USING ERRCODE = 'P0001'; END IF;

  SELECT v.fleet_id INTO v_fleet_id FROM vehicle_routes vr JOIN vehicles v ON v.id = vr.vehicle_id WHERE vr.id = v_route_id;
  SELECT fs.role, fs.counter_id INTO v_role, v_my_counter_id FROM fleet_staff fs WHERE fs.fleet_id = v_fleet_id AND fs.portal_user_id = v_portal_user_id;

  IF NOT (
    EXISTS (SELECT 1 FROM vehicle_routes vr JOIN vehicles v ON v.id = vr.vehicle_id JOIN fleets f ON f.id = v.fleet_id
      WHERE vr.id = v_route_id AND f.owning_portal_user_id = v_portal_user_id)
    OR v_role = 'accountant'
    OR (v_fleet_id IS NOT NULL AND fleet_staff_role_has_permission(v_fleet_id, v_role, 'cash') AND v_my_counter_id = v_received_by_counter_id)
  ) THEN
    RAISE EXCEPTION 'You do not have cash access on this route''s fleet.' USING ERRCODE = 'P0001';
  END IF;

  UPDATE route_driver_cash_handovers SET status = 'confirmed', confirmed_by = v_portal_user_id, confirmed_at = now() WHERE id = p_id;
  IF v_fleet_id IS NOT NULL THEN
    PERFORM log_fleet_action(v_fleet_id, 'driver_handover_confirmed', jsonb_build_object('handover_id', p_id, 'route_id', v_route_id));
  END IF;
END;
$function$;

-- Payment details (bank/Easypaisa): a new, narrow, owner/accountant-only
-- RPC replaces the cash page's raw `.from('fleets').select(bank_*...)`,
-- which rode in on the same broad cash-permission grant.
CREATE OR REPLACE FUNCTION public.fleet_payment_info(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_role varchar; v_result jsonb;
BEGIN
  SELECT fs.role INTO v_role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
  IF NOT (
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
    OR v_role = 'accountant'
    OR current_admin_permission('manage_parties')
  ) THEN
    RAISE EXCEPTION 'You do not have payment-details access on this fleet.' USING ERRCODE = 'P0001';
  END IF;
  SELECT jsonb_build_object(
    'name', f.name, 'logo_url', f.logo_url, 'bank_account_title', f.bank_account_title, 'bank_name', f.bank_name,
    'bank_account_number', f.bank_account_number, 'easypaisa_number', f.easypaisa_number, 'easypaisa_account_title', f.easypaisa_account_title
  ) INTO v_result FROM fleets f WHERE f.id = p_fleet_id;
  RETURN v_result;
END;
$function$;

GRANT EXECUTE ON FUNCTION public.fleet_payment_info(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.fleet_payment_info(uuid) FROM PUBLIC, anon;

-- The raw table-select path this replaces: fleets_owner_read's
-- fleet_viewer_has_cash_permission(id) branch existed only to support
-- that one `.from('fleets').select(...)` call (confirmed: no other
-- call site in the app selects fleets' bank/easypaisa columns). Dropping
-- it closes the row-level read entirely now that fleet_payment_info()
-- covers the legitimate owner/accountant case through a narrower,
-- role-checked path.
DROP POLICY IF EXISTS fleets_owner_read ON fleets;
CREATE POLICY fleets_owner_read ON fleets FOR SELECT
USING (
  owning_portal_user_id = current_portal_user_id()
  OR current_admin_permission('manage_parties')
);

-- ---------------------------------------------------------------------
-- Fix 2: expenses page -- terminal_staff blocked server-side
-- ---------------------------------------------------------------------

-- can_manage_vehicle() itself is shared by ~20 other functions/policies
-- (manual bookings, route-day assignments, inspections, incidents...)
-- that terminal_staff legitimately needs, so it stays untouched; the
-- terminal_staff carve-out is added directly on the three
-- record_vehicle_expense overloads and the read policy instead.

CREATE OR REPLACE FUNCTION public.record_vehicle_expense(p_vehicle_id uuid, p_category character varying, p_amount_pkr numeric, p_note text DEFAULT NULL::text, p_expense_date date DEFAULT NULL::date)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_portal_user_id uuid := current_portal_user_id(); v_id uuid;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_manage_vehicle(p_vehicle_id) THEN RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001'; END IF;
  IF (SELECT fs.role FROM vehicles v JOIN fleet_staff fs ON fs.fleet_id = v.fleet_id WHERE v.id = p_vehicle_id AND fs.portal_user_id = v_portal_user_id) = 'terminal_staff' THEN
    RAISE EXCEPTION 'Terminal staff cannot log vehicle expenses.' USING ERRCODE = 'P0001';
  END IF;
  IF p_category NOT IN ('fuel', 'maintenance', 'toll', 'other') THEN RAISE EXCEPTION 'Invalid expense category.' USING ERRCODE = 'P0001'; END IF;
  IF p_amount_pkr IS NULL OR p_amount_pkr <= 0 THEN RAISE EXCEPTION 'Enter a real amount.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO vehicle_expenses (vehicle_id, category, amount_pkr, note, expense_date, recorded_by_portal_user_id)
  VALUES (p_vehicle_id, p_category, p_amount_pkr, nullif(trim(coalesce(p_note, '')), ''), coalesce(p_expense_date, (now() AT TIME ZONE 'Asia/Karachi')::date), v_portal_user_id)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.record_vehicle_expense(p_vehicle_id uuid, p_category character varying, p_amount_pkr numeric, p_note text DEFAULT NULL::text, p_expense_date date DEFAULT NULL::date, p_route_run_id uuid DEFAULT NULL::uuid, p_station_name character varying DEFAULT NULL::character varying, p_lat double precision DEFAULT NULL::double precision, p_lng double precision DEFAULT NULL::double precision)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_portal_user_id uuid := current_portal_user_id(); v_id uuid;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_manage_vehicle(p_vehicle_id) THEN RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001'; END IF;
  IF (SELECT fs.role FROM vehicles v JOIN fleet_staff fs ON fs.fleet_id = v.fleet_id WHERE v.id = p_vehicle_id AND fs.portal_user_id = v_portal_user_id) = 'terminal_staff' THEN
    RAISE EXCEPTION 'Terminal staff cannot log vehicle expenses.' USING ERRCODE = 'P0001';
  END IF;
  IF p_category NOT IN ('fuel', 'maintenance', 'toll', 'other') THEN RAISE EXCEPTION 'Invalid expense category.' USING ERRCODE = 'P0001'; END IF;
  IF p_amount_pkr IS NULL OR p_amount_pkr <= 0 THEN RAISE EXCEPTION 'Enter a real amount.' USING ERRCODE = 'P0001'; END IF;
  IF p_route_run_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM route_runs rr JOIN vehicle_routes vr ON vr.id = rr.route_id WHERE rr.id = p_route_run_id AND vr.vehicle_id = p_vehicle_id
  ) THEN
    RAISE EXCEPTION 'That trip does not belong to this vehicle.' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO vehicle_expenses (vehicle_id, category, amount_pkr, note, expense_date, recorded_by_portal_user_id, route_run_id, station_name, lat, lng)
  VALUES (p_vehicle_id, p_category, p_amount_pkr, nullif(trim(coalesce(p_note, '')), ''), coalesce(p_expense_date, (now() AT TIME ZONE 'Asia/Karachi')::date), v_portal_user_id,
    p_route_run_id, nullif(trim(coalesce(p_station_name, '')), ''), p_lat, p_lng)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.record_vehicle_expense(p_vehicle_id uuid, p_category character varying, p_amount_pkr numeric, p_note text DEFAULT NULL::text, p_expense_date date DEFAULT NULL::date, p_route_run_id uuid DEFAULT NULL::uuid, p_station_name character varying DEFAULT NULL::character varying, p_lat double precision DEFAULT NULL::double precision, p_lng double precision DEFAULT NULL::double precision, p_receipt_url text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_portal_user_id uuid := current_portal_user_id(); v_id uuid;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_manage_vehicle(p_vehicle_id) THEN RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001'; END IF;
  IF (SELECT fs.role FROM vehicles v JOIN fleet_staff fs ON fs.fleet_id = v.fleet_id WHERE v.id = p_vehicle_id AND fs.portal_user_id = v_portal_user_id) = 'terminal_staff' THEN
    RAISE EXCEPTION 'Terminal staff cannot log vehicle expenses.' USING ERRCODE = 'P0001';
  END IF;
  IF p_category NOT IN ('fuel', 'maintenance', 'toll', 'other') THEN RAISE EXCEPTION 'Invalid expense category.' USING ERRCODE = 'P0001'; END IF;
  IF p_amount_pkr IS NULL OR p_amount_pkr <= 0 THEN RAISE EXCEPTION 'Enter a real amount.' USING ERRCODE = 'P0001'; END IF;
  IF p_route_run_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM route_runs rr JOIN vehicle_routes vr ON vr.id = rr.route_id WHERE rr.id = p_route_run_id AND vr.vehicle_id = p_vehicle_id
  ) THEN
    RAISE EXCEPTION 'That trip does not belong to this vehicle.' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO vehicle_expenses (vehicle_id, category, amount_pkr, note, expense_date, recorded_by_portal_user_id, route_run_id, station_name, lat, lng, receipt_url)
  VALUES (p_vehicle_id, p_category, p_amount_pkr, nullif(trim(coalesce(p_note, '')), ''), coalesce(p_expense_date, (now() AT TIME ZONE 'Asia/Karachi')::date), v_portal_user_id,
    p_route_run_id, nullif(trim(coalesce(p_station_name, '')), ''), p_lat, p_lng, nullif(trim(coalesce(p_receipt_url, '')), ''))
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

-- Expense history read: same can_manage_vehicle base, minus terminal_staff.
DROP POLICY IF EXISTS vehicle_expenses_manager_read ON vehicle_expenses;
CREATE POLICY vehicle_expenses_manager_read ON vehicle_expenses FOR SELECT
USING (
  (
    can_manage_vehicle(vehicle_id)
    AND NOT EXISTS (
      SELECT 1 FROM vehicles v JOIN fleet_staff fs ON fs.fleet_id = v.fleet_id
      WHERE v.id = vehicle_expenses.vehicle_id AND fs.portal_user_id = current_portal_user_id() AND fs.role = 'terminal_staff'
    )
  )
  OR current_admin_permission('manage_parties')
);
