-- Real bug reported live: "Announce a Pledge" on a voting ('upcoming')
-- project failed with a permission error. donors_portal_pledge_insert
-- (133, tenant-scoped in 568) requires project_accepts_donations(),
-- which deliberately excludes 'upcoming' (141) -- correct for the real
-- public donation-submission path (donors_public_submit), which can
-- carry an actual payment proof and must never be usable before a
-- project is even approved, but wrong for THIS policy, which is
-- already hard-scoped to payment_status = 'pledged' (a pure, non-
-- binding placeholder, no money involved yet). Loosened only this one
-- policy to also allow a pledge on a genuinely 'upcoming' project;
-- donors_public_submit (the real-payment path) is untouched.
ALTER POLICY "donors_portal_pledge_insert" ON donors
  WITH CHECK (
    (tenant_id = my_tenant_id()) AND (
      (is_verified = false)
      AND (submitted_via = 'public')
      AND (
        project_accepts_donations(project_id)
        OR EXISTS (SELECT 1 FROM projects p WHERE p.id = project_id AND p.status = 'upcoming')
      )
      AND (payment_status = 'pledged')
      AND (portal_user_id = current_portal_user_id())
    )
  );
