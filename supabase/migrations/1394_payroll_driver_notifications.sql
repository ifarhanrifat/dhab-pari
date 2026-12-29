-- Round 7, item 14: "Drivers get no alert for reassignment, leave,
-- salary set, overtime or payment; driver menu has no notifications
-- entry." Reassignment (set_route_day_driver/co_driver, 1355) and
-- leave (set_driver_leave, 942) already insert into portal_notifications
-- -- confirmed by reading both true-latest bodies directly. The real
-- gap is the other three: set_fleet_staff_salary, set_fleet_staff_
-- commission and record_staff_salary_payment (true-latest: 885) and
-- record_staff_overtime (true-latest: this engagement's own 1391) never
-- notified the driver at all, only logging to the owner-side audit log
-- (log_fleet_action). True-replaces all four, same signatures, nothing
-- else in any of their bodies changed from their true-latest source
-- (re-read directly before writing this, not reconstructed from memory).
-- The menu/UI half of this item (no notifications entry at all) is a
-- separate frontend-only commit.

CREATE OR REPLACE FUNCTION set_fleet_staff_salary(p_fleet_staff_id uuid, p_monthly_salary_pkr decimal) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid; v_fleet_id uuid; v_portal_user_id uuid := current_portal_user_id(); v_driver_portal_user_id uuid;
BEGIN
  SELECT fs.fleet_id INTO v_fleet_id FROM fleet_staff fs WHERE fs.id = p_fleet_staff_id;
  IF v_fleet_id IS NULL THEN RAISE EXCEPTION 'Staff member not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT (
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = v_fleet_id AND f.owning_portal_user_id = v_portal_user_id)
    OR fleet_staff_role_has_permission(v_fleet_id, (SELECT role FROM fleet_staff WHERE portal_user_id = v_portal_user_id AND fleet_id = v_fleet_id), 'staff_payroll')
  ) THEN RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001'; END IF;
  IF p_monthly_salary_pkr IS NULL OR p_monthly_salary_pkr < 0 THEN RAISE EXCEPTION 'Enter a real salary amount.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO fleet_staff_salaries (fleet_staff_id, monthly_salary_pkr) VALUES (p_fleet_staff_id, p_monthly_salary_pkr) RETURNING id INTO v_id;
  PERFORM log_fleet_action(v_fleet_id, 'staff_salary_set', jsonb_build_object('fleet_staff_id', p_fleet_staff_id, 'monthly_salary_pkr', p_monthly_salary_pkr));

  SELECT portal_user_id INTO v_driver_portal_user_id FROM fleet_staff WHERE id = p_fleet_staff_id;
  IF v_driver_portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_driver_portal_user_id, 'staff_salary_set', 'Salary updated',
      'تنخواہ تبدیل ہو گئی',
      'Your monthly salary has been set to ₨' || to_char(p_monthly_salary_pkr, 'FM999,999,999') || '.',
      'آپ کی ماہانہ تنخواہ ₨' || to_char(p_monthly_salary_pkr, 'FM999,999,999') || ' مقرر کر دی گئی ہے۔',
      '/portal/drive?tab=pay');
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION set_fleet_staff_commission(p_fleet_staff_id uuid, p_commission_amount_pkr decimal) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_fleet_id uuid; v_driver_portal_user_id uuid;
BEGIN
  SELECT fs.fleet_id INTO v_fleet_id FROM fleet_staff fs JOIN fleets f ON f.id = fs.fleet_id WHERE fs.id = p_fleet_staff_id AND f.owning_portal_user_id = current_portal_user_id();
  IF v_fleet_id IS NULL THEN
    RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF p_commission_amount_pkr IS NOT NULL AND p_commission_amount_pkr < 0 THEN RAISE EXCEPTION 'Enter a real commission amount.' USING ERRCODE = 'P0001'; END IF;
  UPDATE fleet_staff SET commission_amount_pkr = p_commission_amount_pkr WHERE id = p_fleet_staff_id;
  PERFORM log_fleet_action(v_fleet_id, 'staff_commission_set', jsonb_build_object('fleet_staff_id', p_fleet_staff_id, 'commission_amount_pkr', p_commission_amount_pkr));

  SELECT portal_user_id INTO v_driver_portal_user_id FROM fleet_staff WHERE id = p_fleet_staff_id;
  IF v_driver_portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_driver_portal_user_id, 'staff_commission_set', 'Commission rate updated',
      'کمیشن کی شرح تبدیل ہو گئی',
      CASE WHEN p_commission_amount_pkr IS NULL THEN 'Your per-seat commission has been removed.'
        ELSE 'Your commission is now ₨' || to_char(p_commission_amount_pkr, 'FM999,999,999') || ' per seat.' END,
      CASE WHEN p_commission_amount_pkr IS NULL THEN 'آپ کا فی نشست کمیشن ختم کر دیا گیا ہے۔'
        ELSE 'آپ کا کمیشن اب ₨' || to_char(p_commission_amount_pkr, 'FM999,999,999') || ' فی نشست ہے۔' END,
      '/portal/drive?tab=pay');
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION record_staff_salary_payment(p_fleet_staff_id uuid, p_amount_pkr decimal, p_note text DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_portal_user_id uuid := current_portal_user_id(); v_id uuid; v_fleet_id uuid; v_driver_portal_user_id uuid;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  SELECT fs.fleet_id INTO v_fleet_id FROM fleet_staff fs WHERE fs.id = p_fleet_staff_id;
  IF v_fleet_id IS NULL THEN RAISE EXCEPTION 'Staff member not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT (
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = v_fleet_id AND f.owning_portal_user_id = v_portal_user_id)
    OR fleet_staff_role_has_permission(v_fleet_id, (SELECT role FROM fleet_staff WHERE portal_user_id = v_portal_user_id AND fleet_id = v_fleet_id), 'staff_payroll')
  ) THEN RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001'; END IF;
  IF p_amount_pkr IS NULL OR p_amount_pkr <= 0 THEN RAISE EXCEPTION 'Enter a real amount.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO fleet_staff_salary_payments (fleet_staff_id, amount_pkr, note, recorded_by)
  VALUES (p_fleet_staff_id, p_amount_pkr, nullif(trim(coalesce(p_note, '')), ''), v_portal_user_id)
  RETURNING id INTO v_id;
  PERFORM log_fleet_action(v_fleet_id, 'staff_salary_payment_recorded', jsonb_build_object('fleet_staff_id', p_fleet_staff_id, 'amount_pkr', p_amount_pkr));

  SELECT portal_user_id INTO v_driver_portal_user_id FROM fleet_staff WHERE id = p_fleet_staff_id;
  IF v_driver_portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_driver_portal_user_id, 'staff_salary_payment_recorded', 'Payment recorded',
      'ادائیگی درج ہو گئی',
      'A payment of ₨' || to_char(p_amount_pkr, 'FM999,999,999') || ' has been recorded against your salary.',
      '₨' || to_char(p_amount_pkr, 'FM999,999,999') || ' کی ادائیگی آپ کی تنخواہ میں درج کر دی گئی ہے۔',
      '/portal/drive?tab=pay');
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION record_staff_overtime(
  p_fleet_staff_id uuid, p_work_date date, p_hours decimal DEFAULT NULL, p_manual_amount_pkr decimal DEFAULT NULL, p_note text DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_fleet_id uuid; v_settings fleet_payroll_settings%ROWTYPE; v_amount decimal; v_id uuid; v_driver_portal_user_id uuid;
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

  SELECT portal_user_id INTO v_driver_portal_user_id FROM fleet_staff WHERE id = p_fleet_staff_id;
  IF v_driver_portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_driver_portal_user_id, 'staff_overtime_recorded', 'Overtime recorded',
      'اوور ٹائم درج ہو گیا',
      '₨' || to_char(v_amount, 'FM999,999,999') || ' overtime has been recorded for ' || to_char(p_work_date, 'DD Mon') || '.',
      to_char(p_work_date, 'DD Mon') || ' کے لیے ₨' || to_char(v_amount, 'FM999,999,999') || ' اوور ٹائم درج ہوا۔',
      '/portal/drive?tab=pay');
  END IF;
  RETURN v_id;
END;
$$;
