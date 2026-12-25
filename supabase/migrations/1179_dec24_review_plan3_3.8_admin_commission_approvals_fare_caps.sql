-- Dec 24 review, Plan 3, item 3.8: "Admin sees platform money and bus
-- fare limits." AD9: admin payments shows ₨0 and says no approval
-- queue exists, commission shows 0. AD10: fare policy page has no
-- intercity bus section.
--
-- admin_marketplace_overview already computes wallets_negative_count/
-- wallets_negative_total correctly (sum of negative vehicle-wallet
-- balances via seller_account_balance, platform-wide) -- that's real
-- unpaid commission, just never broken down by fleet. This adds that
-- breakdown rather than inventing a second commission computation.
--
-- The "approval queue" AD9 says doesn't exist is fleet_pending_
-- payment_claims (3.4) / fleet_pending_driver_advances (3.6) -- both
-- exist, but scoped to one fleet's own owner/accountant. Admin gets a
-- read-only, platform-wide view of the same two queues -- read-only
-- on purpose: approving/flagging stays the fleet owner's decision,
-- this is oversight only.
--
-- Fare caps: route_fare_per_km_min/max_pkr (1153) and route_refund_
-- tiers (1153) are both fleet-set today with no platform ceiling/
-- floor at all -- a fleet could price per-km at any rate or offer 0%
-- refund on every tier. This adds one cap row per tenant and enforces
-- it inside the existing setters (same signatures, CREATE OR REPLACE
-- in place).

CREATE TABLE IF NOT EXISTS platform_bus_fare_caps (
  tenant_id uuid PRIMARY KEY REFERENCES tenants(id),
  fare_per_km_cap_pkr numeric CHECK (fare_per_km_cap_pkr IS NULL OR fare_per_km_cap_pkr > 0),
  min_refund_pct numeric CHECK (min_refund_pct IS NULL OR (min_refund_pct >= 0 AND min_refund_pct <= 100)),
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid REFERENCES portal_users(id)
);
ALTER TABLE platform_bus_fare_caps ENABLE ROW LEVEL SECURITY;
CREATE POLICY public_read_platform_bus_fare_caps ON platform_bus_fare_caps FOR SELECT USING (true);
REVOKE ALL ON platform_bus_fare_caps FROM PUBLIC, anon;
GRANT SELECT ON platform_bus_fare_caps TO authenticated;

CREATE OR REPLACE FUNCTION public.set_platform_bus_fare_caps(p_fare_per_km_cap_pkr numeric, p_min_refund_pct numeric)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT current_admin_permission('manage_parties') THEN RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001'; END IF;
  IF p_fare_per_km_cap_pkr IS NOT NULL AND p_fare_per_km_cap_pkr <= 0 THEN RAISE EXCEPTION 'Fare cap must be a positive number.' USING ERRCODE = 'P0001'; END IF;
  IF p_min_refund_pct IS NOT NULL AND (p_min_refund_pct < 0 OR p_min_refund_pct > 100) THEN RAISE EXCEPTION 'Minimum refund %% must be between 0 and 100.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO platform_bus_fare_caps (tenant_id, fare_per_km_cap_pkr, min_refund_pct, updated_by)
  VALUES (my_tenant_id(), p_fare_per_km_cap_pkr, p_min_refund_pct, current_portal_user_id())
  ON CONFLICT (tenant_id) DO UPDATE SET
    fare_per_km_cap_pkr = EXCLUDED.fare_per_km_cap_pkr, min_refund_pct = EXCLUDED.min_refund_pct,
    updated_at = now(), updated_by = EXCLUDED.updated_by;
END;
$$;

-- current_portal_user_id() is an admin's own session here too (same
-- helper admin and portal both resolve through) -- matches how other
-- admin-written audit columns in this codebase already record "who".

-- ── Enforce the cap inside the existing fleet-side setters ──────────

CREATE OR REPLACE FUNCTION public.set_route_fare_policy(p_route_id uuid, p_fare_per_km_min_pkr numeric, p_fare_per_km_max_pkr numeric, p_round_trip_discount_pct numeric DEFAULT 0)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_cap numeric;
BEGIN
  IF NOT is_route_owner(p_route_id) THEN RAISE EXCEPTION 'You can only manage your own route.' USING ERRCODE = 'P0001'; END IF;
  IF p_fare_per_km_min_pkr IS NULL OR p_fare_per_km_max_pkr IS NULL OR p_fare_per_km_min_pkr <= 0 OR p_fare_per_km_max_pkr < p_fare_per_km_min_pkr THEN
    RAISE EXCEPTION 'Pick a valid per-km fare range.' USING ERRCODE = 'P0001';
  END IF;
  IF p_round_trip_discount_pct IS NULL OR p_round_trip_discount_pct < 0 OR p_round_trip_discount_pct > 100 THEN
    RAISE EXCEPTION 'Pick a round-trip discount between 0 and 100%%.' USING ERRCODE = 'P0001';
  END IF;
  SELECT fare_per_km_cap_pkr INTO v_cap FROM platform_bus_fare_caps WHERE tenant_id = my_tenant_id();
  IF v_cap IS NOT NULL AND p_fare_per_km_max_pkr > v_cap THEN
    RAISE EXCEPTION 'The maximum per-km fare can''t exceed the platform cap of ₨%.', v_cap USING ERRCODE = 'P0001';
  END IF;
  UPDATE vehicle_routes SET fare_mode = 'stop_pair', fare_per_km_min_pkr = p_fare_per_km_min_pkr,
    fare_per_km_max_pkr = p_fare_per_km_max_pkr, round_trip_discount_pct = p_round_trip_discount_pct
  WHERE id = p_route_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_route_refund_tiers(p_route_id uuid, p_tiers jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_tier jsonb; v_min_refund numeric;
BEGIN
  IF NOT is_route_owner(p_route_id) THEN RAISE EXCEPTION 'You can only manage your own route.' USING ERRCODE = 'P0001'; END IF;
  IF jsonb_typeof(p_tiers) != 'array' THEN RAISE EXCEPTION 'Invalid refund schedule.' USING ERRCODE = 'P0001'; END IF;

  SELECT min_refund_pct INTO v_min_refund FROM platform_bus_fare_caps WHERE tenant_id = my_tenant_id();

  FOR v_tier IN SELECT * FROM jsonb_array_elements(p_tiers) LOOP
    IF NOT (v_tier ? 'min_hours_before_departure' AND v_tier ? 'refund_pct') THEN
      RAISE EXCEPTION 'Each refund tier needs min_hours_before_departure and refund_pct.' USING ERRCODE = 'P0001';
    END IF;
    IF (v_tier->>'min_hours_before_departure')::numeric < 0 THEN RAISE EXCEPTION 'Hours before departure can''t be negative.' USING ERRCODE = 'P0001'; END IF;
    IF (v_tier->>'refund_pct')::numeric < 0 OR (v_tier->>'refund_pct')::numeric > 100 THEN RAISE EXCEPTION 'Refund %% must be between 0 and 100.' USING ERRCODE = 'P0001'; END IF;
    IF v_min_refund IS NOT NULL AND (v_tier->>'refund_pct')::numeric < v_min_refund THEN
      RAISE EXCEPTION 'Every refund tier must offer at least % percent — that''s the platform floor.', v_min_refund USING ERRCODE = 'P0001';
    END IF;
  END LOOP;

  DELETE FROM route_refund_tiers WHERE route_id = p_route_id;
  INSERT INTO route_refund_tiers (route_id, min_hours_before_departure, refund_pct)
  SELECT p_route_id, (t->>'min_hours_before_departure')::numeric, (t->>'refund_pct')::numeric
  FROM jsonb_array_elements(p_tiers) t;
END;
$function$;

-- ── Commission owed per fleet (AD9) ──────────────────────────────────
-- Same primitive admin_marketplace_overview already trusts
-- (seller_account_balance on each vehicle's own account, summed where
-- negative = commission posted but not yet covered by the fleet's
-- wallet), just grouped by fleet instead of collapsed to one total.

CREATE OR REPLACE FUNCTION public.admin_fleet_commission_summary()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE(jsonb_agg(row_to_json(x) ORDER BY x.commission_owed_pkr DESC), '[]'::jsonb)
  FROM (
    SELECT f.id AS fleet_id, f.name AS fleet_name, count(v.id) AS vehicle_count,
      COALESCE(SUM(GREATEST(0, -bal.balance)), 0) AS commission_owed_pkr,
      COALESCE(SUM(bal.balance), 0) AS wallet_balance_pkr
    FROM fleets f
    JOIN vehicles v ON v.fleet_id = f.id
    LEFT JOIN LATERAL (SELECT seller_account_balance(a.id) AS balance FROM accounts a WHERE a.vehicle_id = v.id) bal ON true
    WHERE v.tenant_id = my_tenant_id() AND current_admin_permission('manage_parties')
    GROUP BY f.id, f.name
  ) x;
$$;

-- ── Platform-wide, read-only approval queue (AD9) ────────────────────
-- Same two queues fleet_pending_payment_claims (1148) and fleet_
-- pending_driver_advances (1178) already surface per-fleet, unioned
-- across every fleet for admin oversight. No approve/flag action here
-- on purpose -- that decision stays the fleet owner's.

CREATE OR REPLACE FUNCTION public.admin_pending_approvals_queue()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT CASE WHEN current_admin_permission('manage_parties') THEN COALESCE((
    SELECT jsonb_agg(row_to_json(x) ORDER BY x.waiting_since ASC NULLS LAST)
    FROM (
      SELECT 'payment_claim'::text AS kind, rb.id, f.name AS fleet_name, pu.full_name AS passenger_name,
        rb.announced_method AS payment_method, rb.announced_amount_pkr AS amount_pkr,
        vr.origin || ' → ' || vr.destination AS route_label, rb.travel_date, rb.payment_hold_expires_at AS waiting_since
      FROM ride_bookings rb
      JOIN vehicle_routes vr ON vr.id = rb.route_id JOIN vehicles v ON v.id = vr.vehicle_id JOIN fleets f ON f.id = v.fleet_id
      JOIN portal_users pu ON pu.id = rb.portal_user_id
      WHERE vr.tenant_id = my_tenant_id() AND rb.status = 'announced'
        AND (rb.announced_proof_url IS NOT NULL OR rb.announced_method IN ('bank', 'easypaisa', 'jazzcash'))
      UNION ALL
      SELECT 'payment_claim'::text, s.id, f.name, pu.full_name,
        c.payment_method, c.amount_pkr, vr.origin || ' → ' || vr.destination, NULL::date, s.payment_hold_expires_at
      FROM route_subscriptions s
      JOIN vehicle_routes vr ON vr.id = s.route_id JOIN vehicles v ON v.id = vr.vehicle_id JOIN fleets f ON f.id = v.fleet_id
      JOIN portal_users pu ON pu.id = s.portal_user_id
      LEFT JOIN route_subscription_charges c ON c.subscription_id = s.id AND c.status = 'due'
      WHERE vr.tenant_id = my_tenant_id() AND s.status = 'pending' AND c.proof_url IS NOT NULL
      UNION ALL
      SELECT 'driver_advance'::text, sc.id, f.name, pu.full_name,
        NULL::varchar, sc.driver_advance_pkr, vr.origin || ' → ' || vr.destination, sc.travel_date, sc.closed_at
      FROM route_stop_challans sc
      JOIN vehicle_routes vr ON vr.id = sc.route_id JOIN vehicles v ON v.id = vr.vehicle_id JOIN fleets f ON f.id = v.fleet_id
      LEFT JOIN portal_users pu ON pu.id = sc.closed_by
      WHERE vr.tenant_id = my_tenant_id() AND sc.advance_approval_status = 'pending'
    ) x
  ), '[]'::jsonb) ELSE '[]'::jsonb END;
$$;
