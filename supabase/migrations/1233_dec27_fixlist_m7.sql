-- Dec 27 fix order, M7 (money): fleet_pl_report's "profit" was gross
-- fare revenue minus vehicle_expenses only -- it never subtracted the
-- marketplace commission already deducted from each vehicle's own
-- wallet (so profit was overstated by exactly that commission), nor
-- the fleet's own staff sales commission and salary payouts (so fleet
-- profit didn't reconcile with what had actually left the till).
-- It also duplicated the cash-in-counters/cash-with-drivers formulas
-- inline instead of calling fleet_counter_cash_positions /
-- fleet_vehicle_cash_positions, so M2's fix above never reached this
-- report -- now calls them directly, so this can't drift again.
create or replace function public.fleet_pl_report(p_fleet_id uuid)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_vehicles jsonb := '[]'::jsonb;
  v_fleet_today_profit decimal := 0; v_fleet_month_profit decimal := 0;
  v_cash_in_counters decimal := 0; v_cash_with_drivers decimal := 0;
  r record; v_summary jsonb; v_today_exp decimal; v_month_exp decimal;
  v_today_commission decimal; v_month_commission decimal;
  v_staff_commission_today decimal; v_staff_commission_month decimal; v_salary_month decimal;
BEGIN
  IF NOT fleet_viewer_is_owner_or_accountant(p_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can view this report.' USING ERRCODE = 'P0001';
  END IF;

  FOR r IN SELECT v.id, v.owner_name, v.vehicle_type, v.vehicle_number FROM vehicles v WHERE v.fleet_id = p_fleet_id AND v.is_active
  LOOP
    v_summary := vehicle_earnings_summary(r.id);

    SELECT COALESCE(SUM(amount_pkr) FILTER (WHERE expense_date = v_today), 0),
           COALESCE(SUM(amount_pkr) FILTER (WHERE date_trunc('month', expense_date) = date_trunc('month', v_today)), 0)
      INTO v_today_exp, v_month_exp FROM vehicle_expenses WHERE vehicle_id = r.id;

    SELECT COALESCE(SUM(amount_pkr) FILTER (WHERE voucher_date = v_today), 0),
           COALESCE(SUM(amount_pkr) FILTER (WHERE date_trunc('month', voucher_date) = date_trunc('month', v_today)), 0)
      INTO v_today_commission, v_month_commission
      FROM vouchers WHERE system = 'marketplace' AND to_account_id = ensure_vehicle_account(r.id);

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

  SELECT COALESCE(SUM(fsc.amount_pkr) FILTER (WHERE fsc.created_at AT TIME ZONE 'Asia/Karachi' >= v_today AND fsc.created_at AT TIME ZONE 'Asia/Karachi' < v_today + 1), 0),
         COALESCE(SUM(fsc.amount_pkr) FILTER (WHERE date_trunc('month', fsc.created_at AT TIME ZONE 'Asia/Karachi') = date_trunc('month', v_today::timestamp)), 0)
    INTO v_staff_commission_today, v_staff_commission_month
    FROM fleet_staff_commissions fsc JOIN fleet_staff fs ON fs.id = fsc.fleet_staff_id
    WHERE fs.fleet_id = p_fleet_id AND fsc.status != 'reversed' AND fsc.reversed_at IS NULL;

  SELECT COALESCE(SUM(sp.amount_pkr) FILTER (WHERE date_trunc('month', sp.paid_on) = date_trunc('month', v_today)), 0)
    INTO v_salary_month
    FROM fleet_staff_salary_payments sp JOIN fleet_staff fs ON fs.id = sp.fleet_staff_id
    WHERE fs.fleet_id = p_fleet_id;

  v_fleet_today_profit := v_fleet_today_profit - v_staff_commission_today;
  v_fleet_month_profit := v_fleet_month_profit - v_staff_commission_month - v_salary_month;

  SELECT COALESCE(SUM((c->>'cash_in_hand_pkr')::decimal), 0) INTO v_cash_in_counters
    FROM jsonb_array_elements(fleet_counter_cash_positions(p_fleet_id)) c;

  SELECT COALESCE(SUM((v->>'cash_in_hand_pkr')::decimal), 0) INTO v_cash_with_drivers
    FROM jsonb_array_elements(fleet_vehicle_cash_positions(p_fleet_id)) v;

  RETURN jsonb_build_object(
    'vehicles', v_vehicles, 'fleet_today_profit_pkr', v_fleet_today_profit, 'fleet_month_profit_pkr', v_fleet_month_profit,
    'staff_commission_today_pkr', v_staff_commission_today, 'staff_commission_month_pkr', v_staff_commission_month, 'salary_paid_month_pkr', v_salary_month,
    'cash_in_counters_pkr', v_cash_in_counters, 'cash_with_drivers_pkr', v_cash_with_drivers
  );
END;
$function$;
