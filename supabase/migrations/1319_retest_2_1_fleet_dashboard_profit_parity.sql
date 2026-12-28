-- Retest fix order, item 2.1: "overview profit disagrees with
-- reports." Root cause, confirmed by reading both functions' real
-- history: fleet_dashboard_summary (854, backs /portal/fleet's own
-- overview tiles) and fleet_pl_report (backs /portal/fleet/reports)
-- started out with the exact same profit formula -- earnings minus
-- vehicle_expenses only, no commission. M7 (Dec 27, migration 1233)
-- fixed fleet_pl_report alone to also subtract the marketplace
-- commission already deducted from each vehicle's wallet, plus the
-- fleet's own staff sales commission and salary payouts -- but never
-- touched fleet_dashboard_summary, which has used the old,
-- overstated formula ever since. The two pages were never computing
-- the same thing, by a gap M7 itself created.
--
-- fleet_dashboard_summary can't just call fleet_pl_report -- it has
-- no p_fleet_id (it aggregates every vehicle the caller has any
-- relationship to: own vehicles, owned fleets, AND fleets they're
-- plain staff of) and no owner/accountant gate (fleet_pl_report
-- requires fleet_viewer_is_owner_or_accountant). Same subtraction
-- applied directly instead: marketplace commission per vehicle
-- (same vouchers query 1233 uses), plus staff commission and salary
-- aggregated per distinct fleet_id actually touched by the vehicles
-- in the loop (there can be more than one, e.g. an owner who also
-- staffs someone else's fleet) rather than a single p_fleet_id.
CREATE OR REPLACE FUNCTION fleet_dashboard_summary() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_vehicles jsonb := '[]'::jsonb;
  v_fleet_today_profit decimal := 0; v_fleet_month_profit decimal := 0;
  r record; v_summary jsonb; v_today_exp decimal; v_month_exp decimal;
  v_today_commission decimal; v_month_commission decimal;
  v_fleet_ids uuid[] := '{}'; v_staff_commission_today decimal; v_staff_commission_month decimal; v_salary_month decimal;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;

  FOR r IN
    SELECT v.id, v.owner_name, v.vehicle_type, v.vehicle_number, v.fleet_id FROM vehicles v WHERE v.portal_user_id = v_portal_user_id
    UNION
    SELECT v.id, v.owner_name, v.vehicle_type, v.vehicle_number, v.fleet_id FROM vehicles v JOIN fleets f ON f.id = v.fleet_id WHERE f.owning_portal_user_id = v_portal_user_id
    UNION
    SELECT v.id, v.owner_name, v.vehicle_type, v.vehicle_number, v.fleet_id FROM vehicles v JOIN fleet_staff fs ON fs.fleet_id = v.fleet_id WHERE fs.portal_user_id = v_portal_user_id
  LOOP
    v_summary := vehicle_dashboard_summary(r.id);

    SELECT COALESCE(SUM(amount_pkr) FILTER (WHERE expense_date = v_today), 0),
           COALESCE(SUM(amount_pkr) FILTER (WHERE date_trunc('month', expense_date) = date_trunc('month', v_today)), 0)
      INTO v_today_exp, v_month_exp FROM vehicle_expenses WHERE vehicle_id = r.id;

    SELECT COALESCE(SUM(amount_pkr) FILTER (WHERE voucher_date = v_today), 0),
           COALESCE(SUM(amount_pkr) FILTER (WHERE date_trunc('month', voucher_date) = date_trunc('month', v_today)), 0)
      INTO v_today_commission, v_month_commission
      FROM vouchers WHERE system = 'marketplace' AND to_account_id = ensure_vehicle_account(r.id);

    IF r.fleet_id IS NOT NULL AND NOT (r.fleet_id = ANY(v_fleet_ids)) THEN
      v_fleet_ids := v_fleet_ids || r.fleet_id;
    END IF;

    v_vehicles := v_vehicles || jsonb_build_object(
      'vehicle_id', r.id, 'owner_name', r.owner_name, 'vehicle_type', r.vehicle_type, 'vehicle_number', r.vehicle_number,
      'today_earnings_pkr', v_summary->'today_earnings_pkr', 'today_expenses_pkr', v_today_exp, 'today_commission_pkr', v_today_commission,
      'today_profit_pkr', (v_summary->>'today_earnings_pkr')::decimal - v_today_exp - v_today_commission,
      'month_earnings_pkr', v_summary->'month_earnings_pkr', 'month_expenses_pkr', v_month_exp, 'month_commission_pkr', v_month_commission,
      'month_profit_pkr', (v_summary->>'month_earnings_pkr')::decimal - v_month_exp - v_month_commission,
      'wallet_balance_pkr', v_summary->'balance_pkr'
    );
    v_fleet_today_profit := v_fleet_today_profit + (v_summary->>'today_earnings_pkr')::decimal - v_today_exp - v_today_commission;
    v_fleet_month_profit := v_fleet_month_profit + (v_summary->>'month_earnings_pkr')::decimal - v_month_exp - v_month_commission;
  END LOOP;

  IF array_length(v_fleet_ids, 1) > 0 THEN
    SELECT COALESCE(SUM(fsc.amount_pkr) FILTER (WHERE fsc.created_at AT TIME ZONE 'Asia/Karachi' >= v_today AND fsc.created_at AT TIME ZONE 'Asia/Karachi' < v_today + 1), 0),
           COALESCE(SUM(fsc.amount_pkr) FILTER (WHERE date_trunc('month', fsc.created_at AT TIME ZONE 'Asia/Karachi') = date_trunc('month', v_today::timestamp)), 0)
      INTO v_staff_commission_today, v_staff_commission_month
      FROM fleet_staff_commissions fsc JOIN fleet_staff fs ON fs.id = fsc.fleet_staff_id
      WHERE fs.fleet_id = ANY(v_fleet_ids) AND fsc.status != 'reversed' AND fsc.reversed_at IS NULL;

    SELECT COALESCE(SUM(sp.amount_pkr) FILTER (WHERE date_trunc('month', sp.paid_on) = date_trunc('month', v_today)), 0)
      INTO v_salary_month
      FROM fleet_staff_salary_payments sp JOIN fleet_staff fs ON fs.id = sp.fleet_staff_id
      WHERE fs.fleet_id = ANY(v_fleet_ids);

    v_fleet_today_profit := v_fleet_today_profit - COALESCE(v_staff_commission_today, 0);
    v_fleet_month_profit := v_fleet_month_profit - COALESCE(v_staff_commission_month, 0) - COALESCE(v_salary_month, 0);
  END IF;

  RETURN jsonb_build_object('vehicles', v_vehicles, 'fleet_today_profit_pkr', v_fleet_today_profit, 'fleet_month_profit_pkr', v_fleet_month_profit);
END;
$$;
