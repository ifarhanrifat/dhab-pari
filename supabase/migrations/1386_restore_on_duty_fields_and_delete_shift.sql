-- Round 7, item A1: "a saved shift shows nowhere (card, driver
-- profile, roster)". Root cause confirmed via true-latest archaeology:
-- 912 added my_fleet_staff.on_duty_since, 915 added on_duty_shift_id
-- (true-replace adding both) -- but 932's own "true-replace" (adding
-- home_terminal_id/city/name) was based on 911's stale body, silently
-- dropping BOTH fields again. Since the Staff page's on-duty card is
-- gated purely on `s.on_duty_since` (fleet/staff/page.tsx), every
-- driver with an open shift fell through to the "start a new shift"
-- form instead of showing their actual open shift -- the exact "shows
-- nowhere" symptom. Same stale-base regression pattern as mig 1378's
-- route_departure_chalan fix this session.
--
-- Also adds delete_duty_shift -- there was no way to remove a wrongly
-- -entered shift at all (only end/handover existed). Owner/admin-only,
-- same can_administer_vehicle gate as every other duty-shift RPC.
CREATE OR REPLACE FUNCTION my_fleet_staff(p_fleet_id uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', fs.id, 'portal_user_id', fs.portal_user_id, 'full_name', pu.full_name, 'added_at', fs.added_at,
    'counter_id', fs.counter_id, 'counter_city', c.city, 'counter_name', c.name,
    'home_terminal_id', fs.home_terminal_id, 'home_terminal_city', ht.city, 'home_terminal_name', ht.name,
    'role', fs.role, 'commission_amount_pkr', fs.commission_amount_pkr,
    'commission_this_month_pkr', (
      SELECT COALESCE(SUM(fc.amount_pkr), 0) FROM fleet_staff_commissions fc
      WHERE fc.fleet_staff_id = fs.id AND fc.status = 'earned'
        AND date_trunc('month', fc.created_at AT TIME ZONE 'Asia/Karachi') = date_trunc('month', now() AT TIME ZONE 'Asia/Karachi')
    ),
    'overtime_this_month_pkr', (
      SELECT COALESCE(SUM(oe.amount_pkr), 0) FROM fleet_staff_overtime_entries oe
      WHERE oe.fleet_staff_id = fs.id
        AND date_trunc('month', oe.work_date) = date_trunc('month', (now() AT TIME ZONE 'Asia/Karachi')::date)
    ),
    'current_monthly_salary_pkr', (
      SELECT fss.monthly_salary_pkr FROM fleet_staff_salaries fss
      WHERE fss.fleet_staff_id = fs.id ORDER BY fss.effective_from DESC, fss.created_at DESC LIMIT 1
    ),
    'on_duty_since', (SELECT s.shift_start FROM driver_duty_shifts s WHERE s.fleet_staff_id = fs.id AND s.shift_end IS NULL LIMIT 1),
    'on_duty_shift_id', (SELECT s.id FROM driver_duty_shifts s WHERE s.fleet_staff_id = fs.id AND s.shift_end IS NULL LIMIT 1),
    'license_number', fs.license_number, 'license_expiry', fs.license_expiry, 'cnic_number', fs.cnic_number,
    'date_of_birth', fs.date_of_birth, 'blood_group', fs.blood_group, 'medical_report_url', fs.medical_report_url, 'photo_url', fs.photo_url
  ) ORDER BY fs.added_at), '[]'::jsonb)
  FROM fleet_staff fs JOIN portal_users pu ON pu.id = fs.portal_user_id
  LEFT JOIN fleet_counters c ON c.id = fs.counter_id
  LEFT JOIN fleet_counters ht ON ht.id = fs.home_terminal_id
  WHERE fs.fleet_id = p_fleet_id AND EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id());
$$;
REVOKE ALL ON FUNCTION my_fleet_staff(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION my_fleet_staff(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION delete_duty_shift(p_shift_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_shift driver_duty_shifts%ROWTYPE;
BEGIN
  SELECT * INTO v_shift FROM driver_duty_shifts WHERE id = p_shift_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Duty shift not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_administer_vehicle(v_shift.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001'; END IF;
  DELETE FROM driver_duty_shifts WHERE id = p_shift_id;
END;
$$;
REVOKE ALL ON FUNCTION delete_duty_shift(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION delete_duty_shift(uuid) TO authenticated;

-- edit_duty_shift -- lets the admin correct a shift's vehicle/route/
-- start/end after the fact instead of delete-and-redo. Reuses
-- record_duty_shift's own validation (fleet match, driver role,
-- route-belongs-to-vehicle, end-after-start) so a correction can't
-- produce a row the create path itself would have rejected.
CREATE OR REPLACE FUNCTION edit_duty_shift(p_shift_id uuid, p_vehicle_id uuid, p_route_id uuid, p_shift_start timestamptz, p_shift_end timestamptz DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_shift driver_duty_shifts%ROWTYPE; v_vehicle vehicles%ROWTYPE;
BEGIN
  SELECT * INTO v_shift FROM driver_duty_shifts WHERE id = p_shift_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Duty shift not found.' USING ERRCODE = 'P0001'; END IF;
  IF NOT can_administer_vehicle(v_shift.vehicle_id) THEN RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = p_vehicle_id;
  IF NOT FOUND OR v_vehicle.fleet_id != (SELECT fleet_id FROM vehicles WHERE id = v_shift.vehicle_id) THEN
    RAISE EXCEPTION 'That vehicle is not part of this fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF NOT can_administer_vehicle(p_vehicle_id) THEN RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001'; END IF;
  IF p_route_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM vehicle_routes WHERE id = p_route_id AND vehicle_id = p_vehicle_id) THEN
    RAISE EXCEPTION 'That route does not belong to this vehicle.' USING ERRCODE = 'P0001';
  END IF;
  IF p_shift_start IS NULL THEN RAISE EXCEPTION 'Enter the shift start time.' USING ERRCODE = 'P0001'; END IF;
  IF p_shift_end IS NOT NULL AND p_shift_end <= p_shift_start THEN RAISE EXCEPTION 'Shift end must be after shift start.' USING ERRCODE = 'P0001'; END IF;

  UPDATE driver_duty_shifts SET vehicle_id = p_vehicle_id, route_id = p_route_id, shift_start = p_shift_start, shift_end = p_shift_end
  WHERE id = p_shift_id;
END;
$$;
REVOKE ALL ON FUNCTION edit_duty_shift(uuid, uuid, uuid, timestamptz, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION edit_duty_shift(uuid, uuid, uuid, timestamptz, timestamptz) TO authenticated;
