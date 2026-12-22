-- Fix list, 2026-12-22, section 8 (Accountant): "P&L shows ₨0 while
-- counters hold ₨14,500 — make P&L read counter/driver cash."
--
-- Root cause (confirmed live): fleet_pl_report's per-vehicle revenue
-- comes from vehicle_dashboard_summary(), which only sums bookings
-- confirmed/completed TODAY or THIS MONTH. Cash sitting un-remitted in a
-- counter (or with a driver who hasn't remitted) from an earlier period
-- is a real outstanding BALANCE, not a THIS-period revenue flow — it
-- rightly stays out of "today's profit"/"this month's profit" by
-- definition (that's not a bug), but it was also invisible anywhere
-- else on the same report, so an owner/accountant looking at ₨0 profit
-- had no way to see that ₨14,500 was simply still sitting uncollected
-- rather than never having existed. This adds that balance as its own
-- fleet-wide figure on the SAME report an owner/accountant is already
-- looking at, reusing the exact formulas fleet_counter_cash_positions
-- and fleet_vehicle_cash_positions already use (the Cash page's own
-- "one source of truth" for these two numbers) rather than re-deriving
-- a second, divergent formula here.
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
  -- fleet-wide: every confirmed cash sale minus every remittance, all
  -- time (not date-scoped — this is a running balance, not a flow).
  SELECT COALESCE(SUM(collected.amt), 0) - COALESCE(SUM(remitted.amt), 0) INTO v_cash_in_counters
  FROM fleet_counters c
  LEFT JOIN LATERAL (
    SELECT SUM(mb.total_amount_pkr) AS amt FROM manual_ride_bookings mb
    WHERE mb.counter_id = c.id AND mb.payment_method = 'cash' AND mb.status = 'confirmed'
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r2.amount_pkr) AS amt FROM fleet_counter_remittances r2 WHERE r2.counter_id = c.id) remitted ON true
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
