-- Fixes a real bug from migration 1092: inserting 'gupshup_business'
-- and 'gupshup_committee' into subscription_plans with is_active=true
-- made them show up in the EXISTING, generic "assign a plan to this
-- tenant" dropdown on /platform/tenants/[id] -- a form that calls
-- platform_subscribe_tenant(), which CANCELS whatever subscription the
-- tenant already had and replaces it outright. On 2026-12-19 this
-- actually happened: the Dhab Pari tenant got "subscribed" to GupShup
-- Business as its tenant-wide plan. Confirmed via platform_audit_log --
-- no earlier tenant_subscribed record exists for that tenant, so nothing
-- provably paid was lost, but the tenant's plan row is now wrong
-- regardless and needs a manual cleanup query (see the accompanying
-- note) since this migration only fixes the mechanism, not that one row.
--
-- Root cause fix: is_active=false removes both rows from that dropdown
-- immediately (subscribe_tenant's own plan lookup requires is_active),
-- and Committee gets its own dedicated per-tenant table -- the same
-- shape as gupshup_business_subscriptions already has per-account --
-- instead of sharing tenant_subscriptions' one-row-per-tenant slot with
-- the tenant's real billing plan.

UPDATE subscription_plans SET is_active = false WHERE key IN ('gupshup_business', 'gupshup_committee');

CREATE TABLE gupshup_committee_subscriptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  plan_id uuid NOT NULL REFERENCES subscription_plans(id),
  status varchar NOT NULL DEFAULT 'active' CHECK (status IN ('trialing', 'active', 'past_due', 'cancelled')),
  billing_cycle varchar NOT NULL DEFAULT 'monthly' CHECK (billing_cycle IN ('monthly', 'annual')),
  current_period_start date NOT NULL DEFAULT current_date,
  current_period_end date NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX gupshup_committee_subscriptions_one_active_per_tenant
  ON gupshup_committee_subscriptions (tenant_id)
  WHERE status IN ('trialing', 'active', 'past_due');

ALTER TABLE gupshup_committee_subscriptions ENABLE ROW LEVEL SECURITY;

CREATE POLICY gupshup_committee_subscriptions_tenant_read ON gupshup_committee_subscriptions
  FOR SELECT TO authenticated
  USING (tenant_id = my_tenant_id() OR is_platform_admin());

CREATE POLICY gupshup_committee_subscriptions_platform_manage ON gupshup_committee_subscriptions
  FOR ALL TO authenticated
  USING (is_platform_admin()) WITH CHECK (is_platform_admin());

REVOKE ALL ON gupshup_committee_subscriptions FROM PUBLIC, anon;
GRANT SELECT ON gupshup_committee_subscriptions TO authenticated;

CREATE OR REPLACE FUNCTION gupshup_committee_plan_active() RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM gupshup_committee_subscriptions
    WHERE tenant_id = my_tenant_id() AND status IN ('trialing', 'active', 'past_due')
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

-- Admin-activation RPCs: a platform admin manually grants/revokes
-- Business (per shop-owner account) or Committee (per village) --
-- there is no self-serve purchase flow yet, by design (pricing was out
-- of scope for the original build).
CREATE FUNCTION platform_grant_gupshup_business(p_portal_user_id uuid DEFAULT NULL, p_admin_user_id uuid DEFAULT NULL, p_months int DEFAULT 1) RETURNS uuid AS $$
DECLARE
  v_plan_id uuid;
  v_id uuid;
BEGIN
  IF NOT is_platform_admin() THEN RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001'; END IF;
  IF (p_portal_user_id IS NOT NULL) = (p_admin_user_id IS NOT NULL) THEN RAISE EXCEPTION 'exactly one of p_portal_user_id/p_admin_user_id required'; END IF;
  SELECT id INTO v_plan_id FROM subscription_plans WHERE key = 'gupshup_business';

  UPDATE gupshup_business_subscriptions SET status = 'cancelled', updated_at = now()
  WHERE status IN ('trialing', 'active', 'past_due')
    AND ((p_portal_user_id IS NOT NULL AND portal_user_id = p_portal_user_id) OR (p_admin_user_id IS NOT NULL AND admin_user_id = p_admin_user_id));

  INSERT INTO gupshup_business_subscriptions (portal_user_id, admin_user_id, plan_id, status, current_period_end)
  VALUES (p_portal_user_id, p_admin_user_id, v_plan_id, 'active', (current_date + (p_months || ' months')::interval)::date)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE FUNCTION platform_revoke_gupshup_business(p_subscription_id uuid) RETURNS void AS $$
BEGIN
  IF NOT is_platform_admin() THEN RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001'; END IF;
  UPDATE gupshup_business_subscriptions SET status = 'cancelled', updated_at = now() WHERE id = p_subscription_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE FUNCTION platform_grant_gupshup_committee(p_tenant_id uuid, p_months int DEFAULT 1) RETURNS uuid AS $$
DECLARE
  v_plan_id uuid;
  v_id uuid;
BEGIN
  IF NOT is_platform_admin() THEN RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001'; END IF;
  SELECT id INTO v_plan_id FROM subscription_plans WHERE key = 'gupshup_committee';

  UPDATE gupshup_committee_subscriptions SET status = 'cancelled', updated_at = now()
  WHERE tenant_id = p_tenant_id AND status IN ('trialing', 'active', 'past_due');

  INSERT INTO gupshup_committee_subscriptions (tenant_id, plan_id, status, current_period_end)
  VALUES (p_tenant_id, v_plan_id, 'active', (current_date + (p_months || ' months')::interval)::date)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE FUNCTION platform_revoke_gupshup_committee(p_subscription_id uuid) RETURNS void AS $$
BEGIN
  IF NOT is_platform_admin() THEN RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001'; END IF;
  UPDATE gupshup_committee_subscriptions SET status = 'cancelled', updated_at = now() WHERE id = p_subscription_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Lists every tenant + whether Committee is active, and every shop (via
-- portal_user_id ownership) + whether its owner has Business active --
-- what the new platform console page renders.
CREATE FUNCTION platform_list_gupshup_committee_status() RETURNS TABLE (
  tenant_id uuid, tenant_name varchar, active boolean, subscription_id uuid, current_period_end date
) AS $$
  SELECT t.id, t.name, (s.status IN ('trialing', 'active', 'past_due')), s.id, s.current_period_end
  FROM tenants t
  LEFT JOIN LATERAL (
    SELECT * FROM gupshup_committee_subscriptions WHERE tenant_id = t.id ORDER BY created_at DESC LIMIT 1
  ) s ON true
  WHERE is_platform_admin()
  ORDER BY t.name;
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

CREATE FUNCTION platform_list_gupshup_business_status() RETURNS TABLE (
  portal_user_id uuid, owner_name varchar, shop_names text, active boolean, subscription_id uuid, current_period_end date
) AS $$
  SELECT pu.id, pu.full_name,
    (SELECT string_agg(sh.name, ', ') FROM shops sh WHERE sh.portal_user_id = pu.id),
    (s.status IN ('trialing', 'active', 'past_due')), s.id, s.current_period_end
  FROM portal_users pu
  LEFT JOIN LATERAL (
    SELECT * FROM gupshup_business_subscriptions WHERE portal_user_id = pu.id ORDER BY created_at DESC LIMIT 1
  ) s ON true
  WHERE is_platform_admin() AND EXISTS (SELECT 1 FROM shops sh WHERE sh.portal_user_id = pu.id)
  ORDER BY pu.full_name;
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION platform_grant_gupshup_business(uuid, uuid, int) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION platform_revoke_gupshup_business(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION platform_grant_gupshup_committee(uuid, int) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION platform_revoke_gupshup_committee(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION platform_list_gupshup_committee_status() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION platform_list_gupshup_business_status() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION platform_grant_gupshup_business(uuid, uuid, int) TO authenticated;
GRANT EXECUTE ON FUNCTION platform_revoke_gupshup_business(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION platform_grant_gupshup_committee(uuid, int) TO authenticated;
GRANT EXECUTE ON FUNCTION platform_revoke_gupshup_committee(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION platform_list_gupshup_committee_status() TO authenticated;
GRANT EXECUTE ON FUNCTION platform_list_gupshup_business_status() TO authenticated;
