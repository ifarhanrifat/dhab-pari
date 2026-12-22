-- sweep_due_shadi_advances() (480, commission logic added in 776) has
-- had no authorization check at all since it was first written --
-- "the amount and recipient were both fixed the moment the advance was
-- confirmed" was true for WHICH voucher gets posted, but not for WHO
-- gets to trigger it; any signed-in user could already call it and
-- release every tenant's due advances in one shot.
--
-- Also fixes a real bug traced to 567_tenant_id_defaults.sql: that
-- migration gave `vouchers.tenant_id` a default of the CALLER's own
-- tenant (via my_tenant_id(), read from the caller's JWT even inside
-- this SECURITY DEFINER function), not the vehicle's. Every voucher
-- this function has posted since 567 landed in the wrong tenant's
-- books whenever caller and vehicle differ. portal_notifications
-- already set tenant_id = r.tenant_id correctly -- only the two
-- voucher INSERTs were missing it.
--
-- p_system_run defaults to false so both existing callers
-- (my-vehicle/shadi/page.tsx, admin/shadi-bookings/page.tsx, neither
-- passes any parameter today) keep working unchanged, now correctly
-- scoped to only the rows the caller is actually allowed to release.
-- The new daily cron job passes true to catch anything still due
-- across every village, same role a scheduler already plays for
-- kafalat/wazifa/training-fee.
--
-- Commission logic (776) copied verbatim -- untouched.
--
-- CREATE OR REPLACE with a different parameter list creates a second
-- overload instead of replacing the old one -- confirmed live, this
-- makes every existing zero-arg call site ("sweep_due_shadi_advances()")
-- ambiguous ("is not unique") rather than picking up the new default.
-- The old zero-arg signature has to be dropped explicitly first.
DROP FUNCTION IF EXISTS sweep_due_shadi_advances();
CREATE FUNCTION sweep_due_shadi_advances(p_system_run boolean DEFAULT false) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  r RECORD; v_count int := 0; v_liability_account uuid; v_vehicle_account uuid; v_voucher_id uuid;
  v_commission_account uuid; v_commission_pct decimal; v_commission_amount decimal; v_commission_voucher_id uuid;
BEGIN
  FOR r IN
    SELECT sr.id AS request_id, sr.vehicle_id, sr.advance_share_pkr, sr.full_day_rate_pkr, se.event_date,
      v.owner_name, v.portal_user_id, v.tenant_id, v.commission_mode, v.category_id
    FROM shadi_vehicle_requests sr
    JOIN shadi_events se ON se.id = sr.event_id
    JOIN vehicles v ON v.id = sr.vehicle_id
    WHERE sr.status = 'accepted' AND se.status = 'confirmed' AND se.event_date < (now() AT TIME ZONE 'Asia/Karachi')::date
      AND sr.payout_voucher_id IS NULL AND sr.advance_share_pkr IS NOT NULL AND sr.advance_share_pkr > 0
    FOR UPDATE OF sr SKIP LOCKED
  LOOP
    IF NOT p_system_run AND NOT (can_manage_vehicle(r.vehicle_id) OR is_admin_of_tenant(r.tenant_id)) THEN
      CONTINUE;
    END IF;

    SELECT id INTO v_liability_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-5004' AND tenant_id = r.tenant_id;
    v_vehicle_account := ensure_vehicle_account(r.vehicle_id);

    INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name, tenant_id)
    VALUES ('marketplace', 'contra', (now() AT TIME ZONE 'Asia/Karachi')::date,
      'Shadi advance released — ' || r.owner_name || ' (' || to_char(r.event_date, 'DD Mon YYYY') || ')', r.advance_share_pkr, v_vehicle_account, v_liability_account, r.owner_name, r.tenant_id)
    RETURNING id INTO v_voucher_id;

    v_commission_amount := NULL; v_commission_voucher_id := NULL;
    IF r.commission_mode = 'per_order' THEN
      v_commission_pct := CASE WHEN r.category_id IS NOT NULL
        THEN vehicle_category_commission_pct(r.category_id, 'intercity')
        ELSE COALESCE((SELECT value::decimal FROM site_settings WHERE key = 'marketplace_shadi_commission_pct' AND tenant_id = r.tenant_id), 0) END;
      v_commission_amount := round(r.full_day_rate_pkr * COALESCE(v_commission_pct, 0) / 100, 2);
      IF v_commission_amount > 0 THEN
        SELECT id INTO v_commission_account FROM accounts WHERE system = 'marketplace' AND code = 'MKT-4050' AND tenant_id = r.tenant_id;
        INSERT INTO vouchers (system, voucher_type, voucher_date, particular, amount_pkr, from_account_id, to_account_id, party_name, tenant_id)
        VALUES ('marketplace', 'income', (now() AT TIME ZONE 'Asia/Karachi')::date,
          'Marketplace commission — wedding ' || to_char(r.event_date, 'DD Mon YYYY') || ' (balance paid directly to driver)', v_commission_amount, v_commission_account, v_vehicle_account, r.owner_name, r.tenant_id)
        RETURNING id INTO v_commission_voucher_id;
      END IF;
    END IF;

    UPDATE shadi_vehicle_requests SET payout_voucher_id = v_voucher_id, paid_out_at = now(),
      commission_voucher_id = v_commission_voucher_id, commission_pkr = v_commission_amount
    WHERE id = r.request_id;
    v_count := v_count + 1;

    IF r.portal_user_id IS NOT NULL THEN
      INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
      VALUES (r.portal_user_id, 'shadi_advance_released', 'Advance released',
        'Rs ' || round(r.advance_share_pkr) || ' advance for the ' || to_char(r.event_date, 'DD Mon YYYY') || ' wedding has been released to your account'
          || CASE WHEN COALESCE(v_commission_amount, 0) > 0 THEN ' (commission Rs ' || round(v_commission_amount) || ' charged).' ELSE '.' END,
        '/portal/my-vehicle/shadi', r.tenant_id);
      PERFORM check_seller_balance_notify('vehicle', r.vehicle_id);
    END IF;
  END LOOP;

  RETURN v_count;
END;
$$;

-- 20 past 4am is the next free slot after kafalat (10), wazifa (15),
-- training-fee (25) in this same daily batch.
SELECT cron.schedule('shadi-advance-sweep-run', '20 4 * * *', $$SELECT sweep_due_shadi_advances(p_system_run := true)$$);
