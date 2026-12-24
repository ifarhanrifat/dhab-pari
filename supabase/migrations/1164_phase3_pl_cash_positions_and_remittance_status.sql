-- Phase 3 (Money) of Rizwan's 2026-12-24 combined audit.
-- NOT YET APPLIED. Dry-run verified via rolled-back transactions only.
-- Do not run against the live database without an explicit go.
--
-- Finding 1 (CRITICAL, live-demonstrated): migration 1142
-- (fleet_pl_cash_positions) never actually took effect on the live
-- database -- confirmed via pg_get_functiondef: the live
-- fleet_pl_report is byte-for-byte the EARLIER body from migration
-- 1136, missing every line 1142 added, even though its immediate
-- neighbors (1141, 1143) both did land live. Its own header comment
-- claims this exact "P&L shows ₨0 while counters hold real cash" bug
-- was already fixed on 2026-12-22 -- it wasn't. Right now, live:
-- fleet_pl_report('0ad2186e-...') has no cash_in_counters_pkr/
-- cash_with_drivers_pkr keys at all, so Reports -> Trip P&L's "Cash
-- with terminals"/"Cash with drivers" tiles render ₨0/₨0 while the
-- SAME fleet's real running balance (fleet_counter_cash_positions /
-- fleet_vehicle_cash_positions, the Cash page's own numbers) is
-- ₨59,900 / ₨7,000. This re-applies 1142's function, carrying over
-- the status-filter fix below so the reapplied copy doesn't reproduce
-- Finding 3's bug on day one.
--
-- Finding 3 (confirmed live): fleet_counter_cash_positions (the Cash
-- page's own source, and the formula fleet_pl_report's cash_in_counters
-- copies) subtracts EVERY row in fleet_counter_remittances with no
-- status filter -- so a remittance sitting in fleet_pending_counter_
-- remittances (status='pending', added in migration 1162/S5, awaiting
-- the named receiver's confirmation) is already subtracted from
-- "cash in hand" before anyone has actually confirmed receiving it.
-- Fixed by filtering both copies to status = 'confirmed'. (No change
-- needed for vehicle_cash_remittances -- that table has no status
-- column at all; record_vehicle_cash_remittance writes it directly
-- with no separate pending-confirm step, unlike the counter mechanism.)
--
-- NOT attempted here (flagged, not demonstrated as a live mismatch for
-- this fleet, deferred): fleet_dashboard_summary's three-way vehicle
-- UNION (own vehicles + fleet-owned + fleet-staffed) vs fleet_pl_report's
-- strict fleet_id-only scope -- these can diverge for an owner who also
-- personally owns a vehicle outside this fleet. This fleet's QA data
-- doesn't currently expose that gap (its one borderline vehicle is
-- itself inside this fleet), so it isn't fixed blind here -- flagging
-- for a follow-up once there's a real case to verify against.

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
  LEFT JOIN LATERAL (SELECT SUM(r.amount_pkr) AS amt FROM fleet_counter_remittances r WHERE r.counter_id = c.id AND r.status = 'confirmed') remitted ON true
  WHERE c.fleet_id = p_fleet_id
    AND (v_is_owner OR current_admin_permission('manage_parties') OR v_role = 'accountant' OR c.id = v_my_counter_id);
  RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.fleet_pl_report(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_vehicles jsonb := '[]'::jsonb;
  v_fleet_today_profit decimal := 0; v_fleet_month_profit decimal := 0;
  v_cash_in_counters decimal := 0; v_cash_with_drivers decimal := 0;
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

  -- Same formula fleet_counter_cash_positions uses per-counter, summed
  -- fleet-wide: every confirmed cash sale minus every CONFIRMED
  -- remittance, all time (not date-scoped -- this is a running balance,
  -- not a flow).
  SELECT COALESCE(SUM(collected.amt), 0) - COALESCE(SUM(remitted.amt), 0) INTO v_cash_in_counters
  FROM fleet_counters c
  LEFT JOIN LATERAL (
    SELECT SUM(mb.total_amount_pkr) AS amt FROM manual_ride_bookings mb
    WHERE mb.counter_id = c.id AND mb.payment_method = 'cash' AND mb.status = 'confirmed'
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r2.amount_pkr) AS amt FROM fleet_counter_remittances r2 WHERE r2.counter_id = c.id AND r2.status = 'confirmed') remitted ON true
  WHERE c.fleet_id = p_fleet_id;

  -- Same formula fleet_vehicle_cash_positions uses per-vehicle, summed
  -- fleet-wide: cash a driver collected directly (app bookings marked
  -- cash, or a manual counter-less sale) minus what they've remitted.
  SELECT COALESCE(SUM(collected.amt), 0) - COALESCE(SUM(remitted.amt), 0) INTO v_cash_with_drivers
  FROM vehicles v
  LEFT JOIN LATERAL (
    SELECT
      COALESCE((SELECT SUM(rb.total_amount_pkr) FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id
        WHERE vr.vehicle_id = v.id AND rb.announced_method = 'cash' AND rb.status = 'confirmed'), 0)
      + COALESCE((SELECT SUM(mb.total_amount_pkr) FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id
        WHERE vr.vehicle_id = v.id AND mb.payment_method = 'cash' AND mb.status IN ('confirmed', 'no_show') AND mb.counter_id IS NULL), 0)
    AS amt
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r3.amount_pkr) AS amt FROM vehicle_cash_remittances r3 WHERE r3.vehicle_id = v.id) remitted ON true
  WHERE v.fleet_id = p_fleet_id AND v.is_active;

  RETURN jsonb_build_object(
    'vehicles', v_vehicles, 'fleet_today_profit_pkr', v_fleet_today_profit, 'fleet_month_profit_pkr', v_fleet_month_profit,
    'cash_in_counters_pkr', v_cash_in_counters, 'cash_with_drivers_pkr', v_cash_with_drivers
  );
END;
$function$;
