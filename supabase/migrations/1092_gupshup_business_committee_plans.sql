-- GupShup Business and Committee paid plans.
--
-- Deliberately NOT wired into can_access_system() -- that function
-- requires an admin_users row (restored by migration 778 after a real
-- cross-tenant leak caused by a weaker check), but a GupShup Business
-- subscriber is normally just an ordinary resident/portal_user running
-- a shop, not staff. Reusing it here would either silently fail for
-- every real business subscriber or require loosening a function with
-- a recent security-incident history for an unrelated reason. Two new,
-- narrow, purpose-built checks instead.
--
-- Also NOT reusing tenant_subscriptions for the Business plan: that
-- table enforces one active subscription per tenant (one per village),
-- which is correct for the Committee plan but wrong for Business --
-- multiple shops in the same village each need their own subscription.
-- tenant_subscriptions IS reused as-is for Committee (same grain:
-- per-village), and subscription_plans is reused as the shared price
-- catalog for both.
--
-- Prices are real unknowns (explicitly out of scope per the plan
-- review) -- seeded at 0, a platform admin sets real pricing later via
-- subscription_plans' existing is_platform_admin()-gated UPDATE policy.

INSERT INTO subscription_plans (key, name, monthly_price_pkr, commission_pct, is_active)
VALUES
  ('gupshup_business', 'GupShup Business', 0, 0, true),
  ('gupshup_committee', 'GupShup Committee', 0, 0, true)
ON CONFLICT (key) DO NOTHING;

CREATE TABLE gupshup_business_subscriptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  plan_id uuid NOT NULL REFERENCES subscription_plans(id),
  status varchar NOT NULL DEFAULT 'active' CHECK (status IN ('trialing', 'active', 'past_due', 'cancelled')),
  billing_cycle varchar NOT NULL DEFAULT 'monthly' CHECK (billing_cycle IN ('monthly', 'annual')),
  current_period_start date NOT NULL DEFAULT current_date,
  current_period_end date NOT NULL,
  cancel_at_period_end boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((portal_user_id IS NOT NULL) <> (admin_user_id IS NOT NULL))
);

-- Same "supersede, don't mutate history" convention as tenant_subscriptions:
-- one live (non-cancelled) subscription per account at a time.
CREATE UNIQUE INDEX gupshup_business_subscriptions_one_active_per_portal_user
  ON gupshup_business_subscriptions (portal_user_id)
  WHERE status IN ('trialing', 'active', 'past_due') AND portal_user_id IS NOT NULL;
CREATE UNIQUE INDEX gupshup_business_subscriptions_one_active_per_admin_user
  ON gupshup_business_subscriptions (admin_user_id)
  WHERE status IN ('trialing', 'active', 'past_due') AND admin_user_id IS NOT NULL;

ALTER TABLE gupshup_business_subscriptions ENABLE ROW LEVEL SECURITY;

CREATE POLICY gupshup_business_subscriptions_own_read ON gupshup_business_subscriptions
  FOR SELECT TO authenticated
  USING (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id() OR is_platform_admin());

CREATE POLICY gupshup_business_subscriptions_platform_manage ON gupshup_business_subscriptions
  FOR ALL TO authenticated
  USING (is_platform_admin()) WITH CHECK (is_platform_admin());

-- Reports whether the CALLER's own account (not a specific business
-- profile, which doesn't exist as a concept yet) has an active Business
-- subscription -- this is what gates creating a business_profile in a
-- later migration.
CREATE FUNCTION gupshup_business_plan_active() RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM gupshup_business_subscriptions
    WHERE (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id())
      AND status IN ('trialing', 'active', 'past_due')
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

-- Tenant-level fact (does OUR VILLAGE have the Committee plan), same
-- grain as tenant_subscriptions itself -- intentionally readable by any
-- signed-in account in the tenant (my_tenant_id() resolves for ordinary
-- portal users too), not just admins: knowing whether your own village
-- has the plan isn't sensitive, unlike can_access_system()'s staff-only
-- data. Whether THIS caller may perform a specific committee action is
-- a separate, already-existing admin-role check, not this function's job.
CREATE FUNCTION gupshup_committee_plan_active() RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM tenant_subscriptions ts
    JOIN subscription_plans p ON p.id = ts.plan_id
    WHERE ts.tenant_id = my_tenant_id() AND p.key = 'gupshup_committee'
      AND ts.status IN ('trialing', 'active', 'past_due')
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION gupshup_business_plan_active() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION gupshup_business_plan_active() TO authenticated;
REVOKE ALL ON FUNCTION gupshup_committee_plan_active() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION gupshup_committee_plan_active() TO authenticated;

REVOKE ALL ON gupshup_business_subscriptions FROM PUBLIC, anon;
GRANT SELECT ON gupshup_business_subscriptions TO authenticated;
