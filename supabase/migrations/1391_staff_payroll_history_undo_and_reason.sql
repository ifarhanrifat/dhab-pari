-- Migration 1391: Round 7, item A7 -- "Salary entries: no list/edit/
-- undo for salary/overtime/payment/commission; no balance owed;
-- current commission rate never shown; overtime has no reason field."
--
-- set_fleet_staff_salary/record_staff_overtime/record_staff_salary_payment
-- are all append-only inserts (860, 911) with no read-back beyond the
-- single "current" aggregate my_fleet_staff already shows -- an owner
-- who fat-fingers an amount had no way to see what was recorded, let
-- alone remove it. The driver's own my_driver_payroll (1354) already
-- builds the exact recent_overtime/recent_commissions/
-- recent_salary_payments shape for themselves; this gives the OWNER
-- the same shape for any one of their staff, plus a computed balance
-- owed and delete ("undo") RPCs for the two staff-entered ledgers
-- (commissions are booking-derived, not manually undoable here --
-- reversing one means cancelling the underlying booking).

-- record_staff_overtime (true-latest: 911) -- adding a reason/note
-- field. The table already has a note column (911) that this RPC
-- never wrote to. A trailing DEFAULT param still needs the exact old
-- signature dropped first (confirmed live this engagement: CREATE OR
-- REPLACE alone creates an ambiguous second overload instead of
-- replacing it -- see 1390's own note on this).
DROP FUNCTION IF EXISTS record_staff_overtime(uuid, date, decimal, decimal);

CREATE OR REPLACE FUNCTION record_staff_overtime(
  p_fleet_staff_id uuid, p_work_date date, p_hours decimal DEFAULT NULL, p_manual_amount_pkr decimal DEFAULT NULL, p_note text DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_fleet_id uuid; v_settings fleet_payroll_settings%ROWTYPE; v_amount decimal; v_id uuid;
BEGIN
  SELECT fleet_id INTO v_fleet_id FROM fleet_staff WHERE id = p_fleet_staff_id;
  IF v_fleet_id IS NULL THEN RAISE EXCEPTION 'Staff member not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT EXISTS (SELECT 1 FROM fleets WHERE id = v_fleet_id AND owning_portal_user_id = current_portal_user_id()) THEN
    RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF p_work_date IS NULL THEN RAISE EXCEPTION 'Enter the work date.' USING ERRCODE = 'P0001'; END IF;

  SELECT * INTO v_settings FROM fleet_payroll_settings WHERE fleet_id = v_fleet_id;
  IF NOT FOUND OR v_settings.overtime_calculation = 'manual' THEN
    IF p_manual_amount_pkr IS NULL OR p_manual_amount_pkr <= 0 THEN RAISE EXCEPTION 'Enter the overtime amount.' USING ERRCODE = 'P0001'; END IF;
    v_amount := p_manual_amount_pkr;
  ELSIF v_settings.overtime_calculation = 'hourly_rate' THEN
    IF p_hours IS NULL OR p_hours <= 0 THEN RAISE EXCEPTION 'Enter the overtime hours.' USING ERRCODE = 'P0001'; END IF;
    IF v_settings.overtime_hourly_rate_pkr IS NULL THEN RAISE EXCEPTION 'Set an hourly overtime rate in payroll settings first.' USING ERRCODE = 'P0001'; END IF;
    v_amount := p_hours * v_settings.overtime_hourly_rate_pkr;
  ELSE
    IF v_settings.overtime_fixed_shift_pkr IS NULL THEN RAISE EXCEPTION 'Set a fixed shift overtime amount in payroll settings first.' USING ERRCODE = 'P0001'; END IF;
    v_amount := v_settings.overtime_fixed_shift_pkr;
  END IF;

  INSERT INTO fleet_staff_overtime_entries (fleet_staff_id, work_date, hours, amount_pkr, note, recorded_by)
  VALUES (p_fleet_staff_id, p_work_date, p_hours, v_amount, NULLIF(trim(coalesce(p_note, '')), ''), current_portal_user_id())
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION record_staff_overtime(uuid, date, decimal, decimal, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION record_staff_overtime(uuid, date, decimal, decimal, text) TO authenticated;

-- "Undo" for the two staff-entered (not booking-derived) ledgers --
-- a straight delete, owner-only, logged.
CREATE OR REPLACE FUNCTION delete_staff_overtime_entry(p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_fleet_id uuid;
BEGIN
  SELECT fs.fleet_id INTO v_fleet_id FROM fleet_staff_overtime_entries oe
    JOIN fleet_staff fs ON fs.id = oe.fleet_staff_id JOIN fleets f ON f.id = fs.fleet_id
    WHERE oe.id = p_id AND f.owning_portal_user_id = current_portal_user_id();
  IF v_fleet_id IS NULL THEN RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001'; END IF;
  DELETE FROM fleet_staff_overtime_entries WHERE id = p_id;
  PERFORM log_fleet_action(v_fleet_id, 'overtime_entry_deleted', jsonb_build_object('entry_id', p_id));
END;
$$;
REVOKE ALL ON FUNCTION delete_staff_overtime_entry(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION delete_staff_overtime_entry(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION delete_staff_salary_payment(p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_fleet_id uuid;
BEGIN
  SELECT fs.fleet_id INTO v_fleet_id FROM fleet_staff_salary_payments sp
    JOIN fleet_staff fs ON fs.id = sp.fleet_staff_id JOIN fleets f ON f.id = fs.fleet_id
    WHERE sp.id = p_id AND f.owning_portal_user_id = current_portal_user_id();
  IF v_fleet_id IS NULL THEN RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001'; END IF;
  DELETE FROM fleet_staff_salary_payments WHERE id = p_id;
  PERFORM log_fleet_action(v_fleet_id, 'salary_payment_deleted', jsonb_build_object('entry_id', p_id));
END;
$$;
REVOKE ALL ON FUNCTION delete_staff_salary_payment(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION delete_staff_salary_payment(uuid) TO authenticated;

-- Owner-side history + balance for one staff member, same list shape
-- my_driver_payroll (1354) already gives that person about themselves.
-- Balance owed is deliberately scoped to what this schema can actually
-- reconcile: overtime + earned commission (extra pay on top of salary)
-- minus salary payments recorded against them -- not a full payroll
-- ledger (no per-month salary accrual/proration exists anywhere in
-- this schema to reconcile against).
CREATE OR REPLACE FUNCTION fleet_staff_payroll_history(p_fleet_staff_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_fleet_id uuid; v_overtime_total decimal; v_commission_total decimal; v_payments_total decimal;
BEGIN
  SELECT fs.fleet_id INTO v_fleet_id FROM fleet_staff fs JOIN fleets f ON f.id = fs.fleet_id
    WHERE fs.id = p_fleet_staff_id AND f.owning_portal_user_id = current_portal_user_id();
  IF v_fleet_id IS NULL THEN RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001'; END IF;

  SELECT COALESCE(SUM(amount_pkr), 0) INTO v_overtime_total FROM fleet_staff_overtime_entries WHERE fleet_staff_id = p_fleet_staff_id;
  SELECT COALESCE(SUM(amount_pkr), 0) INTO v_commission_total FROM fleet_staff_commissions WHERE fleet_staff_id = p_fleet_staff_id AND status = 'earned';
  SELECT COALESCE(SUM(amount_pkr), 0) INTO v_payments_total FROM fleet_staff_salary_payments WHERE fleet_staff_id = p_fleet_staff_id;

  RETURN jsonb_build_object(
    'balance_owed_pkr', v_overtime_total + v_commission_total - v_payments_total,
    'recent_salary_changes', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('id', s.id, 'monthly_salary_pkr', s.monthly_salary_pkr, 'effective_from', s.effective_from) ORDER BY s.effective_from DESC, s.created_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM fleet_staff_salaries WHERE fleet_staff_id = p_fleet_staff_id ORDER BY effective_from DESC, created_at DESC LIMIT 10) s
    ),
    'recent_overtime', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('id', oe.id, 'work_date', oe.work_date, 'hours', oe.hours, 'amount_pkr', oe.amount_pkr, 'note', oe.note) ORDER BY oe.work_date DESC), '[]'::jsonb)
      FROM (SELECT * FROM fleet_staff_overtime_entries WHERE fleet_staff_id = p_fleet_staff_id ORDER BY work_date DESC LIMIT 10) oe
    ),
    'recent_salary_payments', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('id', sp.id, 'amount_pkr', sp.amount_pkr, 'paid_on', sp.paid_on, 'note', sp.note) ORDER BY sp.paid_on DESC), '[]'::jsonb)
      FROM (SELECT * FROM fleet_staff_salary_payments WHERE fleet_staff_id = p_fleet_staff_id ORDER BY paid_on DESC LIMIT 10) sp
    ),
    'recent_commissions', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('id', fc.id, 'amount_pkr', fc.amount_pkr, 'seats', fc.seats, 'status', fc.status, 'created_at', fc.created_at) ORDER BY fc.created_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM fleet_staff_commissions WHERE fleet_staff_id = p_fleet_staff_id ORDER BY created_at DESC LIMIT 10) fc
    )
  );
END;
$$;
REVOKE ALL ON FUNCTION fleet_staff_payroll_history(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION fleet_staff_payroll_history(uuid) TO authenticated;
