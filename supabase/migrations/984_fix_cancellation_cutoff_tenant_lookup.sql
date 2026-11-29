-- Migration 984: real bug caught live testing 983 — cancel_equipment_
-- booking's site_settings lookup for 'equipment_cancellation_cutoff_hours'
-- had no tenant_id filter. site_settings is keyed (tenant_id, key), one
-- row per tenant (migration 566), and its RLS policy (002) never scoped
-- SELECT by tenant at all — so the moment more than one tenant had a row
-- for that key (983 seeded all three), the bare subquery raised "more
-- than one row returned by a subquery used as an expression" on every
-- real cancellation. Same latent shape exists in vehicle_commission_pct
-- (394) but has never been hit in practice because its keys were only
-- ever seeded for one tenant — left untouched, out of scope here; this
-- fixes only the function this migration actually added.

CREATE OR REPLACE FUNCTION cancel_equipment_booking(p_booking_id uuid) RETURNS void AS $$
DECLARE
  b equipment_bookings%ROWTYPE; v vehicles%ROWTYPE; v_is_customer boolean; v_is_owner boolean; v_notify_id uuid;
  v_cutoff_hours int; v_scheduled_at timestamptz; v_is_late boolean := false; v_fee decimal; v_thread_id uuid;
BEGIN
  SELECT * INTO b FROM equipment_bookings WHERE id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v FROM vehicles WHERE id = b.vehicle_id;
  v_is_customer := b.portal_user_id = current_portal_user_id();
  v_is_owner := can_manage_vehicle(v.id);
  IF NOT (COALESCE(current_admin_permission('manage_parties'), false) OR v_is_customer OR v_is_owner) THEN
    RAISE EXCEPTION 'You are not part of this booking.' USING ERRCODE = 'P0001';
  END IF;
  IF b.status IN ('in_progress', 'completed', 'cancelled') THEN
    RAISE EXCEPTION 'This booking can no longer be cancelled.' USING ERRCODE = 'P0001';
  END IF;

  IF b.status = 'accepted' AND b.scheduled_date IS NOT NULL THEN
    SELECT COALESCE((SELECT value::int FROM site_settings WHERE key = 'equipment_cancellation_cutoff_hours' AND tenant_id = v.tenant_id), 24) INTO v_cutoff_hours;
    v_scheduled_at := (b.scheduled_date + COALESCE(b.scheduled_time, '00:00'::time)) AT TIME ZONE 'Asia/Karachi';
    v_is_late := now() > v_scheduled_at - (v_cutoff_hours * interval '1 hour');
    IF v_is_late THEN
      v_fee := GREATEST(COALESCE(b.mobilization_fee_pkr, 0), 0);
    END IF;
  END IF;

  UPDATE equipment_bookings SET status = 'cancelled', cancellation_fee_pkr = v_fee WHERE id = p_booking_id;
  PERFORM close_booking_thread('equipment_booking', p_booking_id, 'cancelled');

  v_notify_id := CASE WHEN v_is_customer THEN v.portal_user_id ELSE b.portal_user_id END;
  IF v_notify_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    VALUES (v_notify_id, 'equipment_booking_cancelled', 'Booking cancelled',
      'An equipment booking was cancelled.' || CASE WHEN v_fee > 0 THEN ' A late-cancellation fee of Rs ' || v_fee || ' applies per policy — collect it directly.' ELSE '' END,
      '/portal/marketplace');
  END IF;

  IF v_fee > 0 THEN
    v_thread_id := booking_thread_id('equipment_booking', p_booking_id);
    IF v_thread_id IS NOT NULL THEN
      INSERT INTO negotiation_messages (thread_id, sender_role, kind, body)
      VALUES (v_thread_id, 'driver', 'system', 'Cancelled within ' || v_cutoff_hours || ' hours of the scheduled time — a late-cancellation fee of Rs ' || v_fee || ' applies per policy.');
    END IF;
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
