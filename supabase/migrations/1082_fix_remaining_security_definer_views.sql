-- Finishes the "Security Definer View" cleanup started in 1081 for the
-- remaining 20 views the linter flags the same way: every one of them
-- runs as its owner (bypassing RLS on every table it touches) because
-- none has security_invoker set, same root cause as project_expenses_public.
--
-- Three different fixes depending on what each view actually is:
--
-- 1. Genuinely public "browse" views (achievements_public,
--    chanda_campaigns_public, chanda_pledges_public, donors_public,
--    event_salami_accounts_public, event_salami_totals,
--    news_comments_public, project_accounts_public,
--    project_comments_public, project_votes_public,
--    talent_showcase_comments_public, talent_showcase_supporters_public,
--    volunteers_public) -- confirmed by grep against both apps' source:
--    every one is rendered on a pre-login page. These get real RLS
--    policies on their base tables mirroring the view's own WHERE
--    clause, then flip to security_invoker so RLS is what actually
--    protects them instead of the view text.
--
-- 2. Admin/portal-only views with NO public-page usage at all
--    (donor_badges_admin, ledger_account_balances,
--    ledger_monthly_by_account, mentor_conversations_with_names,
--    mentor_directory, needs_register_safe, project_income_public) --
--    these currently have a blanket anon SELECT grant purely because
--    every object in this schema got one at some point, never because
--    anon was meant to read them (ledger_account_balances and
--    needs_register_safe in particular expose real financial totals
--    and welfare-registry household data to anon today). These get
--    anon's grant revoked entirely and either lean on existing
--    authenticated-only/role-gated RLS, or (where the view's driving
--    table has no table-wide policy that would be safe to grant, like
--    reading another donor's full portal_users row) a narrow
--    SECURITY DEFINER function as the view's actual data source --
--    same bypass-RLS-on-purpose pattern already used by
--    donor_badge_tier()/portal_public_name() elsewhere in this schema,
--    just reviewable and narrow instead of a whole view being able to.
--
-- 3. Several views read a flag (is_private, hide_donations, ...) or a
--    column (avatar_url, username, admin full_name/role) off a JOINED
--    table purely to decide what to show or redact -- not to decide
--    row visibility. Under security_invoker, if that joined row isn't
--    independently RLS-visible to the caller, the join silently
--    produces NULL instead of the real value. For a redaction flag read
--    with "COALESCE(..., false)", NULL defaulting to false means a
--    privacy flag that's actually true gets missed -- a real leak, not
--    just a missing column. Every such read is replaced with a call to
--    a small SECURITY DEFINER getter (project_privacy_flags(),
--    admin_public_name(), admin_public_role(), portal_public_username(),
--    portal_public_avatar_url(), portal_public_mentor_fields(),
--    voucher_is_reversal()) that always returns ground truth regardless
--    of the caller's own visibility into that row, the same way
--    donor_badge_tier()/portal_public_name() already do for the fields
--    that used them before this migration.

-- ============================================================
-- Helper functions (narrow, reviewable RLS-bypass surfaces)
-- ============================================================

CREATE OR REPLACE FUNCTION project_privacy_flags(p_project_id uuid)
RETURNS TABLE (tenant_id uuid, is_private boolean, hide_expenses boolean, hide_donations boolean, hide_donor_names boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT tenant_id, is_private, hide_expenses, hide_donations, hide_donor_names FROM projects WHERE id = p_project_id;
$$;
REVOKE ALL ON FUNCTION project_privacy_flags(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION project_privacy_flags(uuid) TO anon, authenticated;

CREATE OR REPLACE FUNCTION admin_public_name(p_admin_user_id uuid) RETURNS varchar
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT full_name FROM admin_users WHERE id = p_admin_user_id;
$$;
REVOKE ALL ON FUNCTION admin_public_name(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin_public_name(uuid) TO anon, authenticated;

CREATE OR REPLACE FUNCTION admin_public_role(p_admin_user_id uuid) RETURNS varchar
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT role FROM admin_users WHERE id = p_admin_user_id;
$$;
REVOKE ALL ON FUNCTION admin_public_role(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin_public_role(uuid) TO anon, authenticated;

CREATE OR REPLACE FUNCTION portal_public_username(p_portal_user_id uuid) RETURNS varchar
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT username FROM portal_users WHERE id = p_portal_user_id;
$$;
REVOKE ALL ON FUNCTION portal_public_username(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION portal_public_username(uuid) TO anon, authenticated;

CREATE OR REPLACE FUNCTION portal_public_avatar_url(p_portal_user_id uuid) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT avatar_url FROM portal_users WHERE id = p_portal_user_id;
$$;
REVOKE ALL ON FUNCTION portal_public_avatar_url(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION portal_public_avatar_url(uuid) TO anon, authenticated;

CREATE OR REPLACE FUNCTION portal_public_mentor_fields(p_portal_user_id uuid)
RETURNS TABLE (mentor_type varchar, mentor_expertise varchar, mentor_bio text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT mentor_type, mentor_expertise, mentor_bio FROM portal_users WHERE id = p_portal_user_id;
$$;
REVOKE ALL ON FUNCTION portal_public_mentor_fields(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION portal_public_mentor_fields(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION voucher_is_reversal(p_reference_type varchar, p_reference_id uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM vouchers v WHERE p_reference_type = 'voucher' AND v.id = p_reference_id
      AND (v.reverses_voucher_id IS NOT NULL OR v.reversed_by_voucher_id IS NOT NULL)
  );
$$;
REVOKE ALL ON FUNCTION voucher_is_reversal(varchar, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION voucher_is_reversal(varchar, uuid) TO authenticated;

-- ============================================================
-- Re-harden project_expenses_public (1081): it had the exact same
-- raw-join-for-a-flag issue described above (reads p.is_private/
-- p.hide_expenses via a direct JOIN to projects, which silently drops
-- to NULL -- and the policy added in 1081 has the same latent gap,
-- since it re-checked those flags via a raw EXISTS against projects,
-- which itself depends on the caller being able to see that projects
-- row via projects' OWN RLS, e.g. breaking for an admin_hidden project
-- that's otherwise public). No live data hits this today (verified:
-- zero admin_hidden=true rows among currently-qualifying projects) but
-- it's a correctness trap waiting for the next admin_hidden project.
-- ============================================================

DROP POLICY IF EXISTS accounts_public_read_project_expenses ON accounts;
DROP POLICY IF EXISTS ledger_entries_public_read_project_expenses ON ledger_entries;

CREATE POLICY accounts_public_read_project_expenses ON accounts FOR SELECT TO anon, authenticated
USING (
  project_id IS NOT NULL
  AND COALESCE((SELECT tenant_id FROM project_privacy_flags(project_id)), '00000000-0000-0000-0000-000000000000'::uuid) = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
  AND COALESCE((SELECT is_private FROM project_privacy_flags(project_id)), true) = false
  AND COALESCE((SELECT hide_expenses FROM project_privacy_flags(project_id)), true) = false
);

CREATE POLICY ledger_entries_public_read_project_expenses ON ledger_entries FOR SELECT TO anon, authenticated
USING (
  EXISTS (
    SELECT 1 FROM accounts a WHERE a.id = ledger_entries.account_id AND a.project_id IS NOT NULL
      AND COALESCE((SELECT tenant_id FROM project_privacy_flags(a.project_id)), '00000000-0000-0000-0000-000000000000'::uuid) = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
      AND COALESCE((SELECT is_private FROM project_privacy_flags(a.project_id)), true) = false
      AND COALESCE((SELECT hide_expenses FROM project_privacy_flags(a.project_id)), true) = false
  )
);

CREATE OR REPLACE VIEW project_expenses_public AS
SELECT a.project_id, le.id, le.entry_date, le.particular, le.debit
FROM ledger_entries le JOIN accounts a ON a.id = le.account_id
WHERE a.project_id IS NOT NULL AND le.debit > 0::numeric
  AND COALESCE((SELECT tenant_id FROM project_privacy_flags(a.project_id)), '00000000-0000-0000-0000-000000000000'::uuid) = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
  AND COALESCE((SELECT is_private FROM project_privacy_flags(a.project_id)), true) = false
  AND COALESCE((SELECT hide_expenses FROM project_privacy_flags(a.project_id)), true) = false;

-- ============================================================
-- 1. Genuinely public views
-- ============================================================

CREATE OR REPLACE VIEW achievements_public AS
SELECT ai.id, ai.text_ur, ai.done_at, ai.is_private,
  CASE WHEN ai.is_private THEN NULL::character varying ELSE admin_public_name(ai.done_by_admin_user_id) END AS done_by_name,
  'meeting'::character varying AS source
FROM agenda_items ai
WHERE ai.status::text = 'done'::text AND ai.tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
UNION ALL
SELECT m.id, m.text_ur, m.occurred_at AS done_at, false AS is_private,
  admin_public_name(m.added_by) AS done_by_name, 'manual'::character varying AS source
FROM manual_achievements m
WHERE m.tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
UNION ALL
SELECT p.id,
  ('منصوبہ "'::text || COALESCE(p.display_name, p.title_ur::text, p.title::text)) || '" مکمل ہو گیا۔'::text AS text_ur,
  p.completed_at AS done_at, false AS is_private, NULL::character varying AS done_by_name,
  'project'::character varying AS source
FROM projects p
WHERE p.status::text = 'completed'::text AND p.completed_at IS NOT NULL AND p.tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
UNION ALL
SELECT ts.id,
  ('کمیونٹی نے "'::text || ts.display_name::text) || '" کی ضرورت پوری کر دی۔'::text AS text_ur,
  ts.fulfilled_at AS done_at, false AS is_private,
  (SELECT string_agg(s.name::text, '، '::text ORDER BY s.created_at) FROM talent_showcase_supporters s WHERE s.talent_showcase_id = ts.id) AS done_by_name,
  'talent'::character varying AS source
FROM talent_showcases ts
WHERE ts.support_status::text = 'fulfilled'::text AND ts.fulfilled_at IS NOT NULL AND ts.is_published = true AND ts.tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
ORDER BY 3 DESC;

CREATE POLICY agenda_items_public_read_done ON agenda_items FOR SELECT TO anon, authenticated
USING (status::text = 'done'::text AND tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid));

CREATE POLICY manual_achievements_public_read ON manual_achievements FOR SELECT TO anon, authenticated
USING (tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid));

CREATE POLICY projects_public_read_completed ON projects FOR SELECT TO anon, authenticated
USING (status::text = 'completed'::text AND completed_at IS NOT NULL AND tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid));

CREATE POLICY talent_showcase_supporters_public_read ON talent_showcase_supporters FOR SELECT TO anon, authenticated
USING (
  tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
  AND EXISTS (SELECT 1 FROM talent_showcases t WHERE t.id = talent_showcase_supporters.talent_showcase_id AND t.is_published = true)
);

ALTER VIEW achievements_public SET (security_invoker = true);
REVOKE ALL ON achievements_public FROM anon, authenticated; GRANT SELECT ON achievements_public TO anon, authenticated;

ALTER VIEW chanda_campaigns_public SET (security_invoker = true);
CREATE POLICY chanda_campaigns_public_read ON chanda_campaigns FOR SELECT TO anon, authenticated
USING (is_active = true AND display_until > now() AND tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid));
REVOKE ALL ON chanda_campaigns_public FROM anon, authenticated; GRANT SELECT ON chanda_campaigns_public TO anon, authenticated;

ALTER VIEW chanda_pledges_public SET (security_invoker = true);
CREATE POLICY chanda_pledges_public_read ON chanda_pledges FOR SELECT TO anon, authenticated
USING (tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid));
REVOKE ALL ON chanda_pledges_public FROM anon, authenticated; GRANT SELECT ON chanda_pledges_public TO anon, authenticated;

CREATE OR REPLACE VIEW donors_public AS
SELECT d.id,
  CASE WHEN d.is_anonymous THEN 'Anonymous'::character varying
       WHEN COALESCE((SELECT hide_donor_names FROM project_privacy_flags(d.project_id)), false) THEN 'Confidential'::character varying
       ELSE d.name END AS name,
  CASE WHEN d.is_anonymous OR COALESCE((SELECT hide_donor_names FROM project_privacy_flags(d.project_id)), false) THEN NULL::character varying ELSE d.name_ur END AS name_ur,
  d.amount_pkr, d.date, d.project_id, d.donor_type, d.is_verified, d.payment_status
FROM donors d
WHERE d.tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
  AND (d.project_id IS NULL OR (
    COALESCE((SELECT is_private FROM project_privacy_flags(d.project_id)), false) = false
    AND COALESCE((SELECT hide_donations FROM project_privacy_flags(d.project_id)), false) = false
  ));

CREATE POLICY donors_public_read ON donors FOR SELECT TO anon, authenticated
USING (
  tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
  AND (project_id IS NULL OR (
    COALESCE((SELECT is_private FROM project_privacy_flags(project_id)), false) = false
    AND COALESCE((SELECT hide_donations FROM project_privacy_flags(project_id)), false) = false
  ))
);
ALTER VIEW donors_public SET (security_invoker = true);
REVOKE ALL ON donors_public FROM anon, authenticated; GRANT SELECT ON donors_public TO anon, authenticated;

ALTER VIEW event_salami_accounts_public SET (security_invoker = true);
CREATE POLICY event_salami_accounts_public_read ON event_salami_accounts FOR SELECT TO anon, authenticated
USING (tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid));
REVOKE ALL ON event_salami_accounts_public FROM anon, authenticated; GRANT SELECT ON event_salami_accounts_public TO anon, authenticated;

ALTER VIEW event_salami_totals SET (security_invoker = true);
CREATE POLICY event_salami_pledges_public_read ON event_salami_pledges FOR SELECT TO anon, authenticated
USING (tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid));
REVOKE ALL ON event_salami_totals FROM anon, authenticated; GRANT SELECT ON event_salami_totals TO anon, authenticated;

CREATE OR REPLACE VIEW news_comments_public AS
SELECT c.id, c.news_post_id, c.parent_comment_id, c.comment_type, c.content, c.created_at, c.portal_user_id, c.admin_user_id,
  CASE WHEN c.comment_type::text = 'staff'::text THEN admin_public_name(c.admin_user_id) ELSE portal_public_name(c.portal_user_id) END AS username,
  CASE WHEN c.comment_type::text = 'staff'::text THEN NULL::text ELSE portal_public_avatar_url(c.portal_user_id) END AS avatar_url,
  CASE WHEN c.comment_type::text = 'staff'::text THEN NULL::character varying ELSE donor_badge_tier(c.portal_user_id) END AS badge_tier,
  CASE WHEN c.comment_type::text = 'staff'::text THEN admin_public_role(c.admin_user_id) ELSE NULL::character varying END AS staff_role
FROM news_comments c
WHERE c.is_hidden = false AND c.tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid);
ALTER VIEW news_comments_public SET (security_invoker = true);
REVOKE ALL ON news_comments_public FROM anon, authenticated; GRANT SELECT ON news_comments_public TO anon, authenticated;

CREATE OR REPLACE VIEW project_accounts_public AS
SELECT a.id, a.project_id
FROM accounts a
WHERE a.project_id IS NOT NULL
  AND COALESCE((SELECT tenant_id FROM project_privacy_flags(a.project_id)), '00000000-0000-0000-0000-000000000000'::uuid) = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
  AND COALESCE((SELECT is_private FROM project_privacy_flags(a.project_id)), true) = false;

CREATE POLICY accounts_public_read_project_ids ON accounts FOR SELECT TO anon, authenticated
USING (
  project_id IS NOT NULL
  AND COALESCE((SELECT tenant_id FROM project_privacy_flags(project_id)), '00000000-0000-0000-0000-000000000000'::uuid) = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
  AND COALESCE((SELECT is_private FROM project_privacy_flags(project_id)), true) = false
);
ALTER VIEW project_accounts_public SET (security_invoker = true);
REVOKE ALL ON project_accounts_public FROM anon, authenticated; GRANT SELECT ON project_accounts_public TO anon, authenticated;

CREATE OR REPLACE VIEW project_comments_public AS
SELECT c.id, c.project_id, c.content, c.created_at, c.portal_user_id, c.admin_user_id, c.parent_comment_id, c.comment_type,
  CASE WHEN c.comment_type::text = 'system'::text THEN c.system_label
       WHEN c.comment_type::text = 'staff'::text THEN admin_public_name(c.admin_user_id)
       ELSE portal_public_username(c.portal_user_id) END AS username,
  CASE WHEN c.comment_type::text = 'user'::text THEN portal_public_avatar_url(c.portal_user_id) ELSE NULL::text END AS avatar_url,
  CASE WHEN c.comment_type::text = 'user'::text THEN donor_badge_tier(c.portal_user_id) ELSE NULL::character varying END AS badge_tier,
  CASE WHEN c.comment_type::text = 'staff'::text THEN admin_public_role(c.admin_user_id) ELSE NULL::character varying END AS staff_role,
  (SELECT count(*) FROM project_comment_likes l WHERE l.comment_id = c.id) AS like_count
FROM project_comments c
WHERE c.tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
  AND c.is_hidden = false
  AND (c.project_id IS NULL OR (
    COALESCE((SELECT is_private FROM project_privacy_flags(c.project_id)), false) = false
    AND (c.comment_type::text <> 'system'::text OR (
      COALESCE((SELECT hide_donations FROM project_privacy_flags(c.project_id)), false) = false
      AND COALESCE((SELECT hide_donor_names FROM project_privacy_flags(c.project_id)), false) = false
    ))
  ));
ALTER VIEW project_comments_public SET (security_invoker = true);
REVOKE ALL ON project_comments_public FROM anon, authenticated; GRANT SELECT ON project_comments_public TO anon, authenticated;

CREATE OR REPLACE VIEW project_votes_public AS
SELECT v.id, v.project_id, v.created_at, portal_public_username(v.portal_user_id) AS username, portal_public_avatar_url(v.portal_user_id) AS avatar_url
FROM project_votes v
WHERE v.tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid);
ALTER VIEW project_votes_public SET (security_invoker = true);
REVOKE ALL ON project_votes_public FROM anon, authenticated; GRANT SELECT ON project_votes_public TO anon, authenticated;

CREATE OR REPLACE VIEW talent_showcase_comments_public AS
SELECT c.id, c.talent_showcase_id, c.content, c.created_at, c.portal_user_id,
  portal_public_name(c.portal_user_id) AS username, portal_public_avatar_url(c.portal_user_id) AS avatar_url,
  donor_badge_tier(c.portal_user_id) AS badge_tier,
  (SELECT count(*) FROM talent_showcase_comment_likes l WHERE l.comment_id = c.id) AS like_count
FROM talent_showcase_comments c
WHERE c.is_hidden = false AND c.tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid);
ALTER VIEW talent_showcase_comments_public SET (security_invoker = true);
REVOKE ALL ON talent_showcase_comments_public FROM anon, authenticated; GRANT SELECT ON talent_showcase_comments_public TO anon, authenticated;

ALTER VIEW talent_showcase_supporters_public SET (security_invoker = true);
REVOKE ALL ON talent_showcase_supporters_public FROM anon, authenticated; GRANT SELECT ON talent_showcase_supporters_public TO anon, authenticated;

CREATE OR REPLACE VIEW volunteers_public AS
SELECT v.id, v.project_id, v.message, v.status, v.created_at,
  portal_public_name(v.portal_user_id) AS full_name, portal_public_avatar_url(v.portal_user_id) AS avatar_url
FROM volunteers v
WHERE v.tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid);
ALTER VIEW volunteers_public SET (security_invoker = true);
REVOKE ALL ON volunteers_public FROM anon, authenticated; GRANT SELECT ON volunteers_public TO anon, authenticated;

-- ============================================================
-- 2. Admin/portal-only views -- no anon audience, confirmed by grep
-- ============================================================

CREATE OR REPLACE FUNCTION donor_badges_admin_rows()
RETURNS TABLE (portal_user_id uuid, full_name varchar, name_ur varchar, username varchar, mobile varchar, manual_badge_tier varchar, badge_tier varchar, total_donated_pkr numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM admin_users WHERE auth_user_id = auth.uid() AND is_active = true) THEN
    RAISE EXCEPTION 'not authorized';
  END IF;
  RETURN QUERY
    SELECT p.id, p.full_name, p.name_ur, p.username, p.mobile, p.manual_badge_tier, donor_badge_tier(p.id),
      COALESCE((SELECT sum(le.credit) - sum(le.debit) FROM ledger_entries le WHERE le.account_id = p.donor_account_id), 0::numeric)
    FROM portal_users p
    WHERE p.is_active = true AND (p.donor_account_id IS NOT NULL OR p.manual_badge_tier IS NOT NULL) AND p.tenant_id = my_tenant_id();
END;
$$;
REVOKE ALL ON FUNCTION donor_badges_admin_rows() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION donor_badges_admin_rows() TO authenticated;
CREATE OR REPLACE VIEW donor_badges_admin AS SELECT * FROM donor_badges_admin_rows();
ALTER VIEW donor_badges_admin SET (security_invoker = true);
REVOKE ALL ON donor_badges_admin FROM anon, authenticated; GRANT SELECT ON donor_badges_admin TO authenticated;

-- ledger_account_balances/ledger_monthly_by_account: no new policy --
-- relies on the existing ledger_entries_read/accounts_read policies
-- (tenant + can_access_system(system)), the same gate every other
-- financial read in this schema already uses. anon fails my_tenant_id()
-- outright; a logged-in portal donor (not staff) fails
-- can_access_system() too -- this naturally narrows both views to staff
-- with the right system permission, tighter than today's "anyone,
-- anonymous or not" and consistent with how the rest of the ledger is
-- already gated.
ALTER VIEW ledger_account_balances SET (security_invoker = true);
REVOKE ALL ON ledger_account_balances FROM anon, authenticated; GRANT SELECT ON ledger_account_balances TO authenticated;

ALTER VIEW ledger_monthly_by_account SET (security_invoker = true);
REVOKE ALL ON ledger_monthly_by_account FROM anon, authenticated; GRANT SELECT ON ledger_monthly_by_account TO authenticated;

CREATE OR REPLACE VIEW mentor_conversations_with_names AS
SELECT c.id, c.student_portal_user_id, c.mentor_portal_user_id, c.status, c.created_at,
  c.last_message_at, c.student_last_read_at, c.mentor_last_read_at,
  portal_public_name(c.student_portal_user_id) AS student_name,
  portal_public_avatar_url(c.student_portal_user_id) AS student_avatar_url,
  portal_public_name(c.mentor_portal_user_id) AS mentor_name,
  portal_public_avatar_url(c.mentor_portal_user_id) AS mentor_avatar_url,
  mpf.mentor_type, mpf.mentor_expertise, mpf.mentor_bio
FROM mentor_conversations c
CROSS JOIN LATERAL portal_public_mentor_fields(c.mentor_portal_user_id) mpf
WHERE c.student_portal_user_id = current_portal_user_id() OR c.mentor_portal_user_id = current_portal_user_id()
   OR (c.tenant_id = my_tenant_id() AND current_admin_role()::text = ANY (ARRAY['super_admin'::character varying::text, 'admin'::character varying::text]));
-- mentor_conversations_participant_read already matches this exactly (see 620) -- no new policy needed.
ALTER VIEW mentor_conversations_with_names SET (security_invoker = true);
REVOKE ALL ON mentor_conversations_with_names FROM anon, authenticated; GRANT SELECT ON mentor_conversations_with_names TO authenticated;

CREATE OR REPLACE FUNCTION mentor_directory_rows()
RETURNS TABLE (id uuid, full_name varchar, avatar_url text, mentor_type varchar, mentor_bio text, mentor_expertise varchar, mentor_available boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT id, portal_public_name(id), avatar_url, mentor_type, mentor_bio, mentor_expertise, mentor_available
  FROM portal_users
  WHERE mentor_status::text = 'approved'::text AND is_active = true
    AND tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid);
$$;
REVOKE ALL ON FUNCTION mentor_directory_rows() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION mentor_directory_rows() TO authenticated;
CREATE OR REPLACE VIEW mentor_directory AS SELECT * FROM mentor_directory_rows();
ALTER VIEW mentor_directory SET (security_invoker = true);
REVOKE ALL ON mentor_directory FROM anon, authenticated; GRANT SELECT ON mentor_directory TO authenticated;

-- needs_register_safe: unused anywhere in either app's current source
-- (confirmed by grep) and the most sensitive of the lot (welfare
-- registry: asnaf category, disability/orphan counts, BISP/zakat
-- receipt). needs_register_verifier_all already restricts to tenant +
-- committee needs-verifiers, which is who should see this -- no new
-- policy, just stop bypassing it.
ALTER VIEW needs_register_safe SET (security_invoker = true);
REVOKE ALL ON needs_register_safe FROM anon, authenticated; GRANT SELECT ON needs_register_safe TO authenticated;

CREATE OR REPLACE VIEW project_income_public AS
SELECT a.project_id, le.id, le.entry_date, le.particular, le.credit
FROM ledger_entries le JOIN accounts a ON a.id = le.account_id
WHERE a.project_id IS NOT NULL AND le.credit > 0::numeric
  AND NOT voucher_is_reversal(le.reference_type, le.reference_id)
  AND COALESCE((SELECT tenant_id FROM project_privacy_flags(a.project_id)), '00000000-0000-0000-0000-000000000000'::uuid) = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
  AND COALESCE((SELECT is_private FROM project_privacy_flags(a.project_id)), true) = false
  AND COALESCE((SELECT hide_donations FROM project_privacy_flags(a.project_id)), true) = false;

CREATE POLICY accounts_authenticated_read_project_income ON accounts FOR SELECT TO authenticated
USING (
  project_id IS NOT NULL
  AND COALESCE((SELECT tenant_id FROM project_privacy_flags(project_id)), '00000000-0000-0000-0000-000000000000'::uuid) = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
  AND COALESCE((SELECT is_private FROM project_privacy_flags(project_id)), true) = false
  AND COALESCE((SELECT hide_donations FROM project_privacy_flags(project_id)), true) = false
);
CREATE POLICY ledger_entries_authenticated_read_project_income ON ledger_entries FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM accounts a WHERE a.id = ledger_entries.account_id AND a.project_id IS NOT NULL
      AND COALESCE((SELECT tenant_id FROM project_privacy_flags(a.project_id)), '00000000-0000-0000-0000-000000000000'::uuid) = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
      AND COALESCE((SELECT is_private FROM project_privacy_flags(a.project_id)), true) = false
      AND COALESCE((SELECT hide_donations FROM project_privacy_flags(a.project_id)), true) = false
  )
);
ALTER VIEW project_income_public SET (security_invoker = true);
REVOKE ALL ON project_income_public FROM anon, authenticated; GRANT SELECT ON project_income_public TO authenticated;
