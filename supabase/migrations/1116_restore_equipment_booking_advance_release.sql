-- Money bug (Batch 3): confirm_equipment_booking's advance-release
-- block (776) is gone live. 852 only meant to widen the ownership
-- check to can_manage_vehicle() so a fleet manager could settle a
-- job too ("852:" comment confirms that was its one intended
-- change), but its replace reused 776's body minus the advance
-- handling -- v_release_voucher_id, the advance_status='confirmed'
-- release-voucher insert, the advance_status/advance_release_
-- voucher_id update, and the advance_released key in the returned
-- jsonb are all gone. Any equipment booking with a confirmed advance
-- now settles with that advance liability never released.
--
-- Restores 776's advance-release block, keeping 852's
-- can_manage_vehicle() widening on top (not reverting it).

CREATE OR REPLACE FUNCTION confirm_equipment_booking(p_booking_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  b equipment_bookings%ROWTYPE; v vehicles%ROWTYPE;
  v_vehicle_account uuid; v_cash_account uuid; v_commission_account uuid;
  v_commission_pct decimal; v_commission_amount decimal;
  v_gross_voucher_id uuid; v_gross_voucher_no varchar; v_commission_voucher_id uuid;
  v_is_keeper boolean; v_is_admin boolean; v_release_voucher_id uuid;
BEGIN
  SELECT * INTO b FROM equipment_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  IF b.status <> 'completed' THEN RAISE EXCEPTION 'This job has not been completed yet.' USING ERRCODE = 'P0001'; END IF;
  IF b.status_confirmed THEN RAISE EXCEPTION 'This booking has already been settled.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v FROM vehicles WHERE id = b.vehicle_id;

  -- 852: can_manage_vehicle() so a fleet manager can settle too, not
  -- just the vehicle's own registered portal_user_id.
  v_is_keeper := COALESCE(can_manage_vehicle(v.id) AND v.commission_mode = 'per_order', false);
  v_is_admin := COALESCE(current_admin_permission('post_transactions') AND v.tenant_id = my_tenant_id(), false);
  IF NOT (v_is_admin OR v_is_keeper) THEN
    RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001';
  END IF;

  v_vehicle_account := ensure_vehicle_account(v.id);
  SELECT id INTO v_commission_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-4050' AND tenant_id = v.tenant_id;

  IF b.advance_status = 'confirmed' AND b.advance_amount_pkr > 0 THEN
    INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
    VALUES ('marketplace', 'contra', (now() AT TIME ZONE 'Asia/Karachi')::date,
      initcap(b.kind) || ' booking advance released — ' || v.owner_name, b.advance_amount_pkr, v_vehicle_account, ensure_equipment_advance_account(v.tenant_id), v.owner_name)
    RETURNING id INTO v_release_voucher_id;
    UPDATE equipment_bookings SET advance_status = 'released', advance_release_voucher_id = v_release_voucher_id WHERE id = p_booking_id;
  END IF;

  IF v.commission_mode = 'per_order' THEN
    v_commission_pct := CASE WHEN v.category_id IS NOT NULL
      THEN vehicle_category_commission_pct(v.category_id, 'intercity')
      ELSE COALESCE((SELECT value::decimal FROM site_settings WHERE key = 'marketplace_equipment_commission_pct' AND tenant_id = v.tenant_id), 0) END;
    v_commission_amount := round(b.total_amount_pkr * v_commission_pct / 100, 2);

    IF v_commission_amount > 0 THEN
      INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
      VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
        'Marketplace commission — ' || b.kind || ' (paid directly to driver)', v_commission_amount, v_commission_account, v_vehicle_account, v.owner_name)
      RETURNING id INTO v_commission_voucher_id;
    END IF;

    UPDATE equipment_bookings SET status_confirmed = true, commission_voucher_id = v_commission_voucher_id WHERE id = p_booking_id;
    PERFORM check_seller_balance_notify('vehicle', v.id);
    RETURN jsonb_build_object('amount', b.total_amount_pkr, 'commission', v_commission_amount,
      'advance_released', CASE WHEN v_release_voucher_id IS NOT NULL THEN b.advance_amount_pkr ELSE 0 END);
  END IF;

  IF NOT v_is_admin THEN
    RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001';
  END IF;
  SELECT id INTO v_cash_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-1001' AND tenant_id = v.tenant_id;

  INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name)
  VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
    initcap(b.kind) || ' booking — confirmed', b.total_amount_pkr, v_vehicle_account, v_cash_account, v.owner_name)
  RETURNING id, voucher_no INTO v_gross_voucher_id, v_gross_voucher_no;

  UPDATE equipment_bookings SET status_confirmed = true, gross_voucher_id = v_gross_voucher_id WHERE id = p_booking_id;
  RETURN jsonb_build_object('voucher_no', v_gross_voucher_no, 'amount', b.total_amount_pkr,
    'advance_released', CASE WHEN v_release_voucher_id IS NOT NULL THEN b.advance_amount_pkr ELSE 0 END);
END;
$$;
