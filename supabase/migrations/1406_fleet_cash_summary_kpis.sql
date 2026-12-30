-- Part E Stage E7 (Dec 30 order), D7.1 Cash (AC-1): "KPI 2x2
-- کاؤنٹروں پر نقدی, ڈرائیوروں کے پاس, آج جمع ہوا, اس ماہ اخراجات,
-- each with its scope line."
--
-- Reuses fleet_counter_cash_positions (true-latest: 1383) and
-- fleet_vehicle_cash_positions (true-latest: 1231) themselves for the
-- first two numbers -- summing their own jsonb output rather than
-- re-deriving the collected/remitted math a second time, so a future
-- change to either function's logic can't silently drift out of sync
-- with this summary. fleet_collection_channels (902) already defaults
-- to today when no date is given, which is exactly "آج جمع ہوا".
-- "اس ماہ اخراجات" is new: no fleet-wide combined (counter + vehicle)
-- monthly expense total existed anywhere before this.
--
-- Gated the same as fleet_vehicle_cash_positions (owner, accountant,
-- or village admin) -- the stricter of the two existing cash-position
-- gates, and the one that actually matches AC-1's intended audience
-- (the accountant persona). A terminal_staff member with only the
-- general 'cash' permission does not get this summary; the page
-- below only calls it for isFullView (owner/accountant), same gate
-- it already uses for fleet_vehicle_cash_positions.
CREATE OR REPLACE FUNCTION public.fleet_cash_summary_kpis(p_fleet_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_role varchar; v_counter_cash numeric; v_driver_cash numeric; v_today_collected numeric; v_month_expenses numeric;
BEGIN
  SELECT fs.role INTO v_role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
  IF NOT (
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
    OR COALESCE(v_role = 'accountant', false)
    OR is_admin_of_fleet_village(p_fleet_id)
  ) THEN
    RAISE EXCEPTION 'You do not have cash access on this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(SUM((elem->>'cash_in_hand_pkr')::numeric), 0) INTO v_counter_cash
  FROM jsonb_array_elements(fleet_counter_cash_positions(p_fleet_id)) elem;

  SELECT COALESCE(SUM((elem->>'cash_in_hand_pkr')::numeric), 0) INTO v_driver_cash
  FROM jsonb_array_elements(fleet_vehicle_cash_positions(p_fleet_id)) elem;

  v_today_collected := (fleet_collection_channels(p_fleet_id, NULL)->>'total_pkr')::numeric;

  SELECT
    COALESCE((SELECT SUM(e.amount_pkr) FROM fleet_counter_expenses e JOIN fleet_counters c ON c.id = e.counter_id
      WHERE c.fleet_id = p_fleet_id AND date_trunc('month', e.expense_date) = date_trunc('month', (now() AT TIME ZONE 'Asia/Karachi')::date)), 0)
    + COALESCE((SELECT SUM(ve.amount_pkr) FROM vehicle_expenses ve JOIN vehicles v ON v.id = ve.vehicle_id
      WHERE v.fleet_id = p_fleet_id AND date_trunc('month', ve.expense_date) = date_trunc('month', (now() AT TIME ZONE 'Asia/Karachi')::date)), 0)
  INTO v_month_expenses;

  RETURN jsonb_build_object(
    'counter_cash_pkr', v_counter_cash, 'driver_cash_pkr', v_driver_cash,
    'today_collected_pkr', v_today_collected, 'month_expenses_pkr', v_month_expenses
  );
END;
$$;
REVOKE ALL ON FUNCTION public.fleet_cash_summary_kpis(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fleet_cash_summary_kpis(uuid) TO authenticated;
