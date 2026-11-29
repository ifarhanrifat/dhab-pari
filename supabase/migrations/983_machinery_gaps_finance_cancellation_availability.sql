-- Migration 983: closing the gaps found comparing dhab-pari's real
-- machinery feature against a from-scratch design, 2026-11-29 —
-- cancellation fees, fleet-wide finance/analytics visibility (with a
-- real owner-controlled restriction, not just another flat-access
-- surface), operator self-service unavailability, and a distance/date-
-- aware browse search. Document-expiry tracking (the other confirmed
-- gap) needs no backend change at all — vehicle_documents/
-- set_vehicle_document/fleet_vehicle_documents (881/884/893/907) already
-- work for any vehicle type; that one is pure frontend reuse.

-- ═════════════════════════════════════════════════════════════════════
-- 1. Cancellation fee — informational, not auto-collected: this market
--    pays the operator directly, cash in hand, so there is no stored
--    payment method or in-app balance to draw a fee from automatically.
--    A late cancel on an already-accepted job records what the policy
--    says is owed and tells both sides plainly, same honesty standard
--    as the availability board already holds to — never claiming money
--    moved that didn't actually move.
-- ═════════════════════════════════════════════════════════════════════
ALTER TABLE equipment_bookings ADD COLUMN IF NOT EXISTS cancellation_fee_pkr decimal;
-- site_settings is keyed (tenant_id, key), not just (key) — one row per tenant.
INSERT INTO site_settings (tenant_id, key, value, description)
SELECT t.id, 'equipment_cancellation_cutoff_hours', '24', 'Cancelling an already-accepted machinery job within this many hours of the scheduled time is a late cancellation'
FROM tenants t
ON CONFLICT (tenant_id, key) DO NOTHING;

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

  -- A late cancel only applies once the owner has actually committed
  -- (accepted) — cancelling a still-'requested' booking cost the owner
  -- nothing yet, so it's always free, same as today.
  IF b.status = 'accepted' AND b.scheduled_date IS NOT NULL THEN
    SELECT COALESCE((SELECT value::int FROM site_settings WHERE key = 'equipment_cancellation_cutoff_hours'), 24) INTO v_cutoff_hours;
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

-- ═════════════════════════════════════════════════════════════════════
-- 2. Finance-visibility restriction — fleet_staff is deliberately flat/
--    full-access everywhere else in this codebase (883's own stated
--    design), but the gap analysis called out that an owner has no way
--    to keep wallet/commission numbers to themselves. A single boolean,
--    owner-controlled, defaulting to the existing flat-access behavior
--    so nothing changes until an owner deliberately restricts someone.
-- ═════════════════════════════════════════════════════════════════════
ALTER TABLE fleet_staff ADD COLUMN IF NOT EXISTS can_view_finance boolean NOT NULL DEFAULT true;

CREATE OR REPLACE FUNCTION set_fleet_staff_finance_access(p_fleet_staff_id uuid, p_can_view boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_fleet_id uuid;
BEGIN
  SELECT fs.fleet_id INTO v_fleet_id FROM fleet_staff fs JOIN fleets f ON f.id = fs.fleet_id WHERE fs.id = p_fleet_staff_id AND f.owning_portal_user_id = current_portal_user_id();
  IF v_fleet_id IS NULL THEN RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001'; END IF;
  UPDATE fleet_staff SET can_view_finance = p_can_view WHERE id = p_fleet_staff_id;
  PERFORM log_fleet_action(v_fleet_id, 'staff_finance_access_set', jsonb_build_object('fleet_staff_id', p_fleet_staff_id, 'can_view', p_can_view));
END;
$$;
REVOKE ALL ON FUNCTION set_fleet_staff_finance_access(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION set_fleet_staff_finance_access(uuid, boolean) TO authenticated;

-- ═════════════════════════════════════════════════════════════════════
-- 3. Fleet-wide finance + basic per-machine analytics — the gap
--    analysis found the new machinery dashboard shows no money at all.
--    Deliberately simple, honest numbers: this month's earnings and job
--    count per machine, and how many distinct days it actually worked
--    this month — not a fabricated "utilization %" the underlying data
--    can't really support.
-- ═════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION equipment_fleet_finance(p_fleet_id uuid) RETURNS jsonb AS $$
DECLARE
  v_is_owner boolean; v_can_view boolean; v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_total_balance decimal; v_result jsonb;
BEGIN
  v_is_owner := EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id());
  IF NOT v_is_owner THEN
    SELECT COALESCE(fs.can_view_finance, false) INTO v_can_view FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
  END IF;
  IF NOT (COALESCE(current_admin_permission('manage_parties'), false) OR v_is_owner OR COALESCE(v_can_view, false)) THEN
    RAISE EXCEPTION 'You do not have access to this fleet''s finances.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(SUM(seller_account_balance(ensure_vehicle_account(v.id))), 0) INTO v_total_balance
  FROM vehicles v WHERE v.fleet_id = p_fleet_id AND (v.offers_machinery OR v.offers_tractor OR v.offers_loader);

  WITH equip AS (
    SELECT v.id AS vehicle_id, trim(coalesce(v.model, v.vehicle_type)) AS label, b.total_amount_pkr AS amount,
      b.ended_at AT TIME ZONE 'Asia/Karachi' AS at, b.scheduled_date, b.commission_voucher_id
    FROM vehicles v JOIN equipment_bookings b ON b.vehicle_id = v.id
    WHERE v.fleet_id = p_fleet_id AND (v.offers_machinery OR v.offers_tractor OR v.offers_loader)
      AND b.status_confirmed AND b.ended_at IS NOT NULL
  ), per_vehicle AS (
    SELECT vehicle_id, label,
      COALESCE(SUM(amount) FILTER (WHERE date_trunc('month', at) = date_trunc('month', v_today::timestamp)), 0) AS month_earnings_pkr,
      COUNT(*) FILTER (WHERE date_trunc('month', at) = date_trunc('month', v_today::timestamp)) AS month_jobs,
      COUNT(DISTINCT scheduled_date) FILTER (WHERE date_trunc('month', at) = date_trunc('month', v_today::timestamp)) AS month_working_days
    FROM equip GROUP BY vehicle_id, label
  )
  SELECT jsonb_build_object(
    'total_wallet_balance_pkr', v_total_balance,
    'month_earnings_pkr', COALESCE((SELECT SUM(month_earnings_pkr) FROM per_vehicle), 0),
    'month_jobs', COALESCE((SELECT SUM(month_jobs) FROM per_vehicle), 0),
    'per_vehicle', COALESCE((SELECT jsonb_agg(jsonb_build_object(
      'vehicle_id', vehicle_id, 'label', label, 'month_earnings_pkr', month_earnings_pkr, 'month_jobs', month_jobs, 'month_working_days', month_working_days
    ) ORDER BY month_earnings_pkr DESC) FROM per_vehicle), '[]'::jsonb)
  ) INTO v_result;

  RETURN v_result;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION equipment_fleet_finance(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION equipment_fleet_finance(uuid) TO authenticated;

-- ═════════════════════════════════════════════════════════════════════
-- 4. Operator self-service unavailability — the gap analysis found
--    nothing lets an equipment operator (as opposed to the owner) mark
--    themselves unavailable; the existing driver_leave is explicitly
--    owner-only and scoped to route drivers. Gated to the vehicle's own
--    bound portal_user_id specifically — the literal operator, not the
--    owner or any other staff — since "self-service" is the actual ask.
--    Only changes the FREE case to 'unavailable'; an already in-progress
--    job still reports as in-progress regardless — this flag is about
--    what's coming next, not what's already underway.
-- ═════════════════════════════════════════════════════════════════════
ALTER TABLE vehicles ADD COLUMN IF NOT EXISTS operator_marked_unavailable boolean NOT NULL DEFAULT false;
ALTER TABLE vehicles ADD COLUMN IF NOT EXISTS operator_unavailable_reason text;
ALTER TABLE vehicles ADD COLUMN IF NOT EXISTS operator_unavailable_at timestamptz;

CREATE OR REPLACE FUNCTION set_equipment_operator_availability(p_vehicle_id uuid, p_available boolean, p_reason text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM vehicles WHERE id = p_vehicle_id AND portal_user_id = current_portal_user_id()) THEN
    RAISE EXCEPTION 'You are not the registered operator of this machine.' USING ERRCODE = 'P0001';
  END IF;
  UPDATE vehicles SET
    operator_marked_unavailable = NOT p_available,
    operator_unavailable_reason = CASE WHEN p_available THEN NULL ELSE nullif(trim(coalesce(p_reason, '')), '') END,
    operator_unavailable_at = CASE WHEN p_available THEN NULL ELSE now() END
  WHERE id = p_vehicle_id;
END;
$$;
REVOKE ALL ON FUNCTION set_equipment_operator_availability(uuid, boolean, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION set_equipment_operator_availability(uuid, boolean, text) TO authenticated;

-- equipment_fleet_availability (final body: 980) — true-replace, same
-- signature, only the status CASE widened with the new unavailable
-- state ahead of 'free'.
CREATE OR REPLACE FUNCTION equipment_fleet_availability(p_fleet_id uuid, p_kind varchar DEFAULT NULL) RETURNS jsonb AS $$
DECLARE v_result jsonb;
BEGIN
  IF NOT (
    COALESCE(current_admin_permission('manage_parties'), false)
    OR EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
    OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id())
  ) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'vehicle_id', v.id, 'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type, 'model', v.model, 'vehicle_number', v.vehicle_number,
    'offers_machinery', v.offers_machinery, 'offers_tractor', v.offers_tractor, 'offers_loader', v.offers_loader,
    'status', CASE
      WHEN cur.id IS NOT NULL THEN 'in_progress'
      WHEN v.operator_marked_unavailable THEN 'unavailable'
      WHEN nxt.id IS NOT NULL THEN 'committed'
      ELSE 'free' END,
    'unavailable_reason', CASE WHEN cur.id IS NULL AND v.operator_marked_unavailable THEN v.operator_unavailable_reason ELSE NULL END,
    'current_booking', CASE WHEN cur.id IS NOT NULL THEN jsonb_build_object(
      'id', cur.id, 'kind', cur.kind, 'site_address', cur.site_address, 'customer_name', cur_pu.full_name, 'started_at', cur.started_at,
      'estimated_free_at', CASE WHEN cur.kind = 'loader' THEN NULL ELSE cur.started_at + (GREATEST(COALESCE(cur.requested_hours, 0), 1) * interval '1 hour') END
    ) ELSE NULL END,
    'next_scheduled', CASE WHEN cur.id IS NULL AND nxt.id IS NOT NULL THEN jsonb_build_object(
      'id', nxt.id, 'kind', nxt.kind, 'site_address', nxt.site_address, 'customer_name', nxt_pu.full_name,
      'scheduled_date', nxt.scheduled_date, 'scheduled_time', nxt.scheduled_time
    ) ELSE NULL END
  ) ORDER BY v.owner_name), '[]'::jsonb) INTO v_result
  FROM vehicles v
  LEFT JOIN LATERAL (
    SELECT * FROM equipment_bookings eb WHERE eb.vehicle_id = v.id AND eb.status = 'in_progress' ORDER BY eb.started_at DESC LIMIT 1
  ) cur ON true
  LEFT JOIN portal_users cur_pu ON cur_pu.id = cur.portal_user_id
  LEFT JOIN LATERAL (
    SELECT * FROM equipment_bookings eb WHERE eb.vehicle_id = v.id AND eb.status = 'accepted'
      ORDER BY eb.scheduled_date ASC NULLS LAST, eb.scheduled_time ASC NULLS LAST LIMIT 1
  ) nxt ON true
  LEFT JOIN portal_users nxt_pu ON nxt_pu.id = nxt.portal_user_id
  WHERE v.fleet_id = p_fleet_id AND v.is_active
    AND (v.offers_machinery OR v.offers_tractor OR v.offers_loader)
    AND (p_kind IS NULL
      OR (p_kind = 'machinery' AND v.offers_machinery)
      OR (p_kind = 'tractor' AND v.offers_tractor)
      OR (p_kind = 'loader' AND v.offers_loader));
  RETURN v_result;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

-- ═════════════════════════════════════════════════════════════════════
-- 5. Distance + date-aware browse — equipment_bookable_vehicles (final
--    body: 700) never let a rider filter or sort by location or date.
--    Reuses vehicles.base_lat/base_lng (776) and haversine_km (475) —
--    both already built for the travel-fee calculation — rather than
--    adding a second location concept. The date check is informational
--    only (a badge, not a hard filter): an accepted job on that exact
--    date doesn't necessarily mean the machine can't also do a short
--    job elsewhere that day, so this never removes a result, only flags
--    it, consistent with this feature's own "honest, not over-precise"
--    availability standard.
-- ═════════════════════════════════════════════════════════════════════
DROP FUNCTION IF EXISTS equipment_bookable_vehicles(varchar);

CREATE OR REPLACE FUNCTION equipment_bookable_vehicles(p_kind varchar, p_lat decimal DEFAULT NULL, p_lng decimal DEFAULT NULL, p_date date DEFAULT NULL) RETURNS jsonb AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', v.id, 'owner_name', v.owner_name, 'owner_mobile', v.owner_mobile, 'vehicle_type', v.vehicle_type, 'color', v.color, 'model', v.model,
    'machinery_hourly_rate_pkr', v.machinery_hourly_rate_pkr, 'machinery_hourly_rate_min_pkr', v.machinery_hourly_rate_min_pkr,
    'machinery_min_hours', v.machinery_min_hours, 'machinery_mobilization_fee_pkr', v.machinery_mobilization_fee_pkr,
    'loader_trip_rate_pkr', v.loader_trip_rate_pkr,
    'cover_url', (SELECT m.url FROM vehicle_media m WHERE m.vehicle_id = v.id AND m.is_cover LIMIT 1),
    'avg_rating', (SELECT round(avg(r.stars)::numeric, 1) FROM ratings r WHERE r.target_party_type = 'vehicle' AND r.target_party_id = v.id),
    'shared_from_other_village', v.tenant_id <> my_tenant_id(),
    'owner_village_name', CASE WHEN v.tenant_id <> my_tenant_id() THEN (SELECT t.name FROM tenants t WHERE t.id = v.tenant_id) ELSE NULL END,
    'tractor_services', CASE WHEN p_kind = 'tractor' THEN (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('service_key', ts.service_key, 'name_en', ts.name_en, 'name_ur', ts.name_ur, 'rate_pkr', ts.rate_pkr, 'unit', ts.unit) ORDER BY ts.name_en), '[]'::jsonb)
      FROM tractor_services ts WHERE ts.vehicle_id = v.id
    ) ELSE NULL END,
    'distance_km', CASE WHEN p_lat IS NOT NULL AND p_lng IS NOT NULL AND v.base_lat IS NOT NULL AND v.base_lng IS NOT NULL
      THEN round(haversine_km(v.base_lat, v.base_lng, p_lat, p_lng), 1) ELSE NULL END,
    'has_accepted_job_on_date', CASE WHEN p_date IS NOT NULL THEN EXISTS (
      SELECT 1 FROM equipment_bookings eb WHERE eb.vehicle_id = v.id AND eb.scheduled_date = p_date AND eb.status IN ('accepted', 'in_progress')
    ) ELSE NULL END
  ) ORDER BY
    CASE WHEN p_lat IS NOT NULL AND p_lng IS NOT NULL AND v.base_lat IS NOT NULL AND v.base_lng IS NOT NULL THEN haversine_km(v.base_lat, v.base_lng, p_lat, p_lng) END NULLS LAST,
    v.owner_name
  ), '[]'::jsonb)
  FROM vehicles v
  WHERE v.is_active AND (
    (p_kind = 'machinery' AND v.offers_machinery AND v.machinery_hourly_rate_pkr IS NOT NULL)
    OR (p_kind = 'tractor' AND v.offers_tractor AND EXISTS (SELECT 1 FROM tractor_services ts WHERE ts.vehicle_id = v.id))
    OR (p_kind = 'loader' AND v.offers_loader AND v.loader_trip_rate_pkr IS NOT NULL)
  )
  AND (v.tenant_id = my_tenant_id() OR EXISTS (
    SELECT 1 FROM marketplace_share_agreements sa
    WHERE sa.owner_tenant_id = v.tenant_id AND sa.target_tenant_id = my_tenant_id() AND sa.category = p_kind AND sa.is_active
  ));
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;
