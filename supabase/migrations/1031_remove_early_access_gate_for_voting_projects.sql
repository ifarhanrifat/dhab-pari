-- Real instruction, 2026-12-09: the gold-tier early-access gate (999,
-- added just one day earlier) hid a brand-new 'upcoming' (voting)
-- project from everyone except the proposer, admins, and Gold+ donors
-- for a configurable window (default 24h) -- which directly works
-- against the point of public voting: ordinary villagers, who make up
-- the real vote count, couldn't even see the project to vote on it
-- during that whole window. Removing the gate specifically for
-- 'upcoming' visibility; every other condition (tenant scoping,
-- admin_hidden/is_private, proposer/admin carve-outs) is unchanged --
-- this is the exact policy shape from before 999, not a rewrite.
--
-- Left untouched, per the decision made: upcoming_since (999) and its
-- trigger, donor_badge_tier(), and the project_early_access_hours
-- site_settings key/admin control -- all harmless, reusable
-- infrastructure if a similar perk is ever wanted again elsewhere; they
-- just no longer gate project visibility.
DROP POLICY IF EXISTS "public_read_projects" ON projects;
CREATE POLICY "public_read_projects" ON projects FOR SELECT
  USING (
    (tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid))
    AND (
      (admin_hidden = false AND is_private = false)
      OR proposed_by_portal_user_id = current_portal_user_id()
      OR current_admin_role() IS NOT NULL
    )
  );
