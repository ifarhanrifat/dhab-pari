-- 2026-12-23: Security review found /portal/fleet/reports (P&L per bus,
-- booking summary, vehicle expenses, committee commission) readable by ANY
-- fleet_staff role (booking officers, terminal managers, etc.), because the
-- backing RPCs only checked "is this fleet's owner OR any fleet_staff row",
-- never the specific role. Same pattern leaked fleet bank/payout details via
-- direct `.from('fleets')` reads (fleets_owner_read RLS), and per-vehicle
-- cash positions via fleet_vehicle_cash_positions. This migration locks all
-- of these to the fleet owner or a fleet_staff member whose role is
-- 'accountant' (or, for cash positions/bank fields specifically, anyone the
-- owner has granted the 'cash' permission to — matching the existing
-- fleet_pending_driver_handovers/record_counter_remittance/
-- confirm_route_driver_handover pattern). fleet_dashboard_summary() itself
-- is left untouched (still used by the main /portal/fleet overview for every
-- role) — reports/page.tsx now calls the new fleet_pl_report() instead,
-- so the two pages' access rules can differ without one RPC serving two
-- masters.

CREATE OR REPLACE FUNCTION public.fleet_viewer_is_owner_or_accountant(p_fleet_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id() AND fs.role = 'accountant');
$$;

REVOKE ALL ON FUNCTION public.fleet_viewer_is_owner_or_accountant(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fleet_viewer_is_owner_or_accountant(uuid) TO authenticated;

-- New: the reports page's P&L table, split off fleet_dashboard_summary so
-- that RPC's broader (role-agnostic) audience for the main overview page is
-- untouched. Fleet-scoped (not "every vehicle I can see" like
-- fleet_dashboard_summary), since reports is always about one managed fleet.
CREATE OR REPLACE FUNCTION public.fleet_pl_report(p_fleet_id uuid)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_vehicles jsonb := '[]'::jsonb;
  v_fleet_today_profit decimal := 0; v_fleet_month_profit decimal := 0;
  r record; v_summary jsonb; v_today_exp decimal; v_month_exp decimal;
BEGIN
  IF NOT fleet_viewer_is_owner_or_accountant(p_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can view this report.' USING ERRCODE = 'P0001';
  END IF;

  FOR r IN SELECT v.id, v.owner_name, v.vehicle_type, v.vehicle_number FROM vehicles v WHERE v.fleet_id = p_fleet_id AND v.is_active
  LOOP
    v_summary := vehicle_dashboard_summary(r.id);

    SELECT COALESCE(SUM(amount_pkr) FILTER (WHERE expense_date = v_today), 0),
           COALESCE(SUM(amount_pkr) FILTER (WHERE date_trunc('month', expense_date) = date_trunc('month', v_today)), 0)
      INTO v_today_exp, v_month_exp FROM vehicle_expenses WHERE vehicle_id = r.id;

    v_vehicles := v_vehicles || jsonb_build_object(
      'vehicle_id', r.id, 'owner_name', r.owner_name, 'vehicle_type', r.vehicle_type, 'vehicle_number', r.vehicle_number,
      'today_earnings_pkr', v_summary->'today_earnings_pkr', 'today_expenses_pkr', v_today_exp,
      'today_profit_pkr', (v_summary->>'today_earnings_pkr')::decimal - v_today_exp,
      'month_earnings_pkr', v_summary->'month_earnings_pkr', 'month_expenses_pkr', v_month_exp,
      'month_profit_pkr', (v_summary->>'month_earnings_pkr')::decimal - v_month_exp,
      'wallet_balance_pkr', v_summary->'balance_pkr'
    );
    v_fleet_today_profit := v_fleet_today_profit + (v_summary->>'today_earnings_pkr')::decimal - v_today_exp;
    v_fleet_month_profit := v_fleet_month_profit + (v_summary->>'month_earnings_pkr')::decimal - v_month_exp;
  END LOOP;

  RETURN jsonb_build_object('vehicles', v_vehicles, 'fleet_today_profit_pkr', v_fleet_today_profit, 'fleet_month_profit_pkr', v_fleet_month_profit);
END;
$function$;

REVOKE ALL ON FUNCTION public.fleet_pl_report(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fleet_pl_report(uuid) TO authenticated;

-- fleet_expense_transactions: was LANGUAGE sql with a per-row
-- can_manage_vehicle() filter (true for any fleet_staff role, regardless of
-- role) instead of a real fleet-level owner/accountant gate.
CREATE OR REPLACE FUNCTION public.fleet_expense_transactions(p_fleet_id uuid)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE v_result jsonb;
BEGIN
  IF NOT fleet_viewer_is_owner_or_accountant(p_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can view this report.' USING ERRCODE = 'P0001';
  END IF;

  WITH numbered AS (
    SELECT e.id, e.expense_date, e.vehicle_id, v.owner_name, e.category, e.note, e.amount_pkr,
      row_number() OVER (ORDER BY e.expense_date, e.created_at) AS rn, e.created_at
    FROM vehicle_expenses e
    JOIN vehicles v ON v.id = e.vehicle_id
    WHERE v.fleet_id = p_fleet_id
  )
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'txn_no', 'EXP-' || to_char(n.created_at, 'YYMM') || '-' || lpad(n.rn::text, 4, '0'),
    'id', n.id, 'expense_date', n.expense_date, 'vehicle_id', n.vehicle_id, 'owner_name', n.owner_name,
    'category', n.category, 'note', n.note, 'amount_pkr', n.amount_pkr
  ) ORDER BY n.expense_date DESC, n.created_at DESC), '[]'::jsonb) INTO v_result
  FROM numbered n;

  RETURN v_result;
END;
$function$;

-- fleet_commission_ledger_lines: owner OR any-staff -> owner OR accountant.
CREATE OR REPLACE FUNCTION public.fleet_commission_ledger_lines(p_fleet_id uuid)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE v_result jsonb;
BEGIN
  IF NOT fleet_viewer_is_owner_or_accountant(p_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can view this report.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'txn_no', le.receipt_no, 'id', le.id, 'entry_date', le.entry_date, 'vehicle_id', v.id, 'owner_name', v.owner_name,
    'particular', le.particular, 'debit', le.debit, 'credit', le.credit
  ) ORDER BY le.entry_date DESC, le.created_at DESC), '[]'::jsonb) INTO v_result
  FROM vehicles v
  JOIN ledger_entries le ON le.account_id = ensure_vehicle_account(v.id)
  WHERE v.fleet_id = p_fleet_id AND v.is_active;
  RETURN v_result;
END;
$function$;

-- fleet_booking_summary: owner OR any-staff -> owner OR accountant.
CREATE OR REPLACE FUNCTION public.fleet_booking_summary(p_fleet_id uuid, p_from date, p_to date)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE v_result jsonb;
BEGIN
  IF NOT fleet_viewer_is_owner_or_accountant(p_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can view this report.' USING ERRCODE = 'P0001';
  END IF;

  WITH manual AS (
    SELECT mb.travel_date, COUNT(*) AS cnt, SUM(mb.total_amount_pkr) AS amt
    FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
    WHERE v.fleet_id = p_fleet_id AND mb.status = 'confirmed' AND mb.travel_date BETWEEN p_from AND p_to
    GROUP BY mb.travel_date
  ),
  online_confirmed AS (
    SELECT rb.travel_date, COUNT(*) AS cnt, SUM(rb.total_amount_pkr) AS amt
    FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
    WHERE v.fleet_id = p_fleet_id AND rb.status = 'confirmed' AND rb.travel_date BETWEEN p_from AND p_to
    GROUP BY rb.travel_date
  ),
  online_unconfirmed AS (
    SELECT rb.travel_date, COUNT(*) AS cnt, SUM(rb.total_amount_pkr) AS amt
    FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
    WHERE v.fleet_id = p_fleet_id AND rb.status = 'announced' AND rb.travel_date BETWEEN p_from AND p_to
    GROUP BY rb.travel_date
  ),
  days AS (
    SELECT generate_series(p_from, p_to, interval '1 day')::date AS travel_date
  )
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'travel_date', d.travel_date,
    'manual_count', COALESCE(m.cnt, 0), 'manual_amount_pkr', COALESCE(m.amt, 0),
    'online_confirmed_count', COALESCE(oc.cnt, 0), 'online_confirmed_amount_pkr', COALESCE(oc.amt, 0),
    'online_unconfirmed_count', COALESCE(ou.cnt, 0), 'online_unconfirmed_amount_pkr', COALESCE(ou.amt, 0)
  ) ORDER BY d.travel_date), '[]'::jsonb) INTO v_result
  FROM days d
  LEFT JOIN manual m ON m.travel_date = d.travel_date
  LEFT JOIN online_confirmed oc ON oc.travel_date = d.travel_date
  LEFT JOIN online_unconfirmed ou ON ou.travel_date = d.travel_date;

  RETURN v_result;
END;
$function$;

-- fleet_commission_settlements: same owner-or-any-staff gap (no current
-- frontend call site, but fixed for defense in depth).
CREATE OR REPLACE FUNCTION public.fleet_commission_settlements(p_fleet_id uuid)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE v_result jsonb;
BEGIN
  IF NOT fleet_viewer_is_owner_or_accountant(p_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can view this report.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(row ORDER BY row->>'owner_name', row->>'month' DESC), '[]'::jsonb) INTO v_result FROM (
    SELECT jsonb_build_object(
      'vehicle_id', v.id, 'owner_name', v.owner_name,
      'month', to_char(date_trunc('month', le.entry_date), 'YYYY-MM'),
      'commission_settled_pkr', SUM(le.debit), 'topped_up_pkr', SUM(le.credit)
    ) AS row
    FROM vehicles v
    JOIN ledger_entries le ON le.account_id = ensure_vehicle_account(v.id)
    WHERE v.fleet_id = p_fleet_id AND v.is_active
    GROUP BY v.id, v.owner_name, date_trunc('month', le.entry_date)
  ) rows;
  RETURN v_result;
END;
$function$;

-- my_fleet_payroll_settings: payroll configuration, same owner-or-any-staff
-- gap. Only call site (fleet/staff/page.tsx) is already owner-gated
-- client-side; this adds the matching server-side check.
CREATE OR REPLACE FUNCTION public.my_fleet_payroll_settings(p_fleet_id uuid)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE v_row fleet_payroll_settings%ROWTYPE;
BEGIN
  IF NOT fleet_viewer_is_owner_or_accountant(p_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can view payroll settings.' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_row FROM fleet_payroll_settings WHERE fleet_id = p_fleet_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'pay_frequency', 'monthly', 'overtime_calculation', 'manual', 'overtime_hourly_rate_pkr', null,
      'overtime_fixed_shift_pkr', null, 'commission_eligibility', 'confirmed_paid', 'default_commission_per_seat_pkr', null
    );
  END IF;
  RETURN jsonb_build_object(
    'pay_frequency', v_row.pay_frequency, 'overtime_calculation', v_row.overtime_calculation,
    'overtime_hourly_rate_pkr', v_row.overtime_hourly_rate_pkr, 'overtime_fixed_shift_pkr', v_row.overtime_fixed_shift_pkr,
    'commission_eligibility', v_row.commission_eligibility, 'default_commission_per_seat_pkr', v_row.default_commission_per_seat_pkr
  );
END;
$function$;

-- fleet_vehicle_cash_positions: per-vehicle cash-in-hand exposed to any
-- fleet_staff role. Match the 'cash' permission gate its sibling
-- fleet_counter_cash_positions and record_counter_remittance already use.
CREATE OR REPLACE FUNCTION public.fleet_vehicle_cash_positions(p_fleet_id uuid)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE v_result jsonb;
BEGIN
  IF NOT (
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
    OR fleet_staff_role_has_permission(p_fleet_id, (SELECT fs.role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id()), 'cash')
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

-- fleets RLS: is_fleet_staff_of(id) let ANY fleet_staff role (including
-- drivers) read the whole row via a direct REST select, including
-- bank_account_title/bank_name/bank_account_number/easypaisa_*. The only
-- real consumer of those columns (fleet/cash/page.tsx) already only shows
-- them when can_edit_cash is true — this just makes that a real boundary:
-- owner, admin, or someone the owner granted the 'cash' permission to.
DROP POLICY IF EXISTS fleets_owner_read ON public.fleets;
CREATE POLICY fleets_owner_read ON public.fleets FOR SELECT
USING (
  (owning_portal_user_id = current_portal_user_id())
  OR current_admin_permission('manage_parties'::character varying)
  OR fleet_staff_role_has_permission(id, (SELECT fs.role FROM fleet_staff fs WHERE fs.fleet_id = fleets.id AND fs.portal_user_id = current_portal_user_id()), 'cash')
);
