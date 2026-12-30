-- Part E Stage E2 (Dec 30 order), D4.1 Departures board: "Counter
-- cash strip (one line card): 'آج کاؤنٹر پر نقدی ₨34,600' + 'حوالگی'
-- link." Not present on the departures board at all before this.
--
-- fleet_counter_cash_positions (true-latest: 1383) already computes
-- this per counter, but it's an all-time running balance (its own
-- cashBalanceNotTodayHint i18n key says so explicitly) and gates on
-- fleet_staff_role_has_permission(..., 'cash') -- a terminal_staff
-- member without that specific grant would get an exception calling
-- it, yet the spec wants every clerk to see their OWN counter's cash
-- on their own home screen regardless of that separate grant. A
-- narrower, dedicated RPC: today-only (created_at::date = today,
-- matching "today" the way a clerk thinks about their own shift,
-- same Asia/Karachi convention this app uses everywhere), no
-- permission gate beyond actually having a fixed counter -- if you
-- can see this board for a counter, you can see that counter's cash
-- today, the same thing the departures board itself already assumes.
CREATE OR REPLACE FUNCTION public.my_terminal_counter_cash_today() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_counter_id uuid; v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_collected decimal; v_remitted decimal;
BEGIN
  SELECT fs.counter_id INTO v_counter_id FROM fleet_staff fs WHERE fs.portal_user_id = current_portal_user_id() AND fs.counter_id IS NOT NULL LIMIT 1;
  IF v_counter_id IS NULL THEN RETURN NULL; END IF;

  SELECT COALESCE(SUM(CASE
      WHEN mb.status = 'confirmed' THEN mb.total_amount_pkr
      WHEN mb.status = 'cancelled' THEN mb.total_amount_pkr - COALESCE(mb.refund_amount_pkr, mb.total_amount_pkr)
      ELSE 0
    END), 0) INTO v_collected
  FROM manual_ride_bookings mb
  WHERE mb.counter_id = v_counter_id AND mb.payment_method = 'cash' AND mb.status IN ('confirmed', 'cancelled')
    AND (mb.created_at AT TIME ZONE 'Asia/Karachi')::date = v_today;

  SELECT COALESCE(SUM(r.amount_pkr), 0) INTO v_remitted
  FROM fleet_counter_remittances r
  WHERE r.counter_id = v_counter_id AND r.status = 'confirmed'
    AND (r.created_at AT TIME ZONE 'Asia/Karachi')::date = v_today;

  RETURN jsonb_build_object('counter_id', v_counter_id, 'cash_in_hand_today_pkr', v_collected - v_remitted);
END;
$$;
REVOKE ALL ON FUNCTION public.my_terminal_counter_cash_today() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_terminal_counter_cash_today() TO authenticated;
