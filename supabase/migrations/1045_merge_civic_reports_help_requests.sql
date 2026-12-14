-- Real ask, 2026-12-14: "Report a Problem" and "Ask for Help" are
-- nearly-identical features -- same shape (category/description/
-- location/photo-or-contact/moderation/review), same portal pattern,
-- same admin pattern, each with exactly one real row ever submitted.
-- Merged into one table with a kind discriminator; "Suggestions" was
-- considered too but turned out to be a much bigger, already-load-
-- bearing multi-purpose inbox (also used for volunteer sign-ups and
-- role requests, with its own WhatsApp-reply/template system) --
-- deliberately left alone.
--
-- One real behavioral difference preserved exactly: approving a
-- help_request today also broadcasts it as a real emergency appeal
-- (admin/notifications.tsx's approvePending) -- civic_reports approval
-- is just a quiet visibility flip, no broadcast. The new admin page
-- keeps that same branch per kind; this migration only moves the data.
CREATE TABLE community_reports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  kind varchar NOT NULL CHECK (kind IN ('civic_problem', 'help_request')),
  portal_user_id uuid NOT NULL REFERENCES portal_users(id),
  category varchar NOT NULL,
  title varchar,
  description text,
  photo_url text,
  location_text varchar,
  contact_name varchar,
  contact_mobile varchar,
  status varchar NOT NULL,
  admin_notes text,
  is_active boolean NOT NULL DEFAULT false,
  moderation_status varchar NOT NULL DEFAULT 'pending',
  reviewed_by uuid REFERENCES admin_users(id),
  reviewed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  tenant_id uuid NOT NULL DEFAULT COALESCE(my_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
);

INSERT INTO community_reports (id, kind, portal_user_id, category, title, description, photo_url, location_text, status, admin_notes, is_active, moderation_status, reviewed_by, reviewed_at, created_at, updated_at, tenant_id)
SELECT id, 'civic_problem', portal_user_id, category, title, description, photo_url, location_text, status, admin_notes, is_active, moderation_status, reviewed_by, reviewed_at, created_at, updated_at, tenant_id
FROM civic_reports;

INSERT INTO community_reports (id, kind, portal_user_id, category, description, location_text, contact_name, contact_mobile, status, is_active, moderation_status, reviewed_by, reviewed_at, created_at, updated_at, tenant_id)
SELECT id, 'help_request', portal_user_id, category, description, location_text, contact_name, contact_mobile, status, is_active, moderation_status, reviewed_by, reviewed_at, created_at, updated_at, tenant_id
FROM help_requests;

ALTER TABLE community_reports ENABLE ROW LEVEL SECURITY;

-- Same policy shape both old tables already shared, confirmed identical
-- via pg_policy before writing this.
CREATE POLICY community_reports_public_read ON community_reports FOR SELECT
  USING (tenant_id = COALESCE(request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid) AND is_active = true);

CREATE POLICY community_reports_self_insert ON community_reports FOR INSERT
  WITH CHECK (tenant_id = my_tenant_id() AND portal_user_id = current_portal_user_id());

CREATE POLICY community_reports_self_read ON community_reports FOR SELECT
  USING (tenant_id = my_tenant_id() AND portal_user_id = current_portal_user_id());

CREATE POLICY community_reports_self_update ON community_reports FOR UPDATE
  USING (tenant_id = my_tenant_id() AND portal_user_id = current_portal_user_id())
  WITH CHECK (tenant_id = my_tenant_id() AND portal_user_id = current_portal_user_id());

CREATE POLICY community_reports_staff_all ON community_reports FOR ALL
  USING (tenant_id = my_tenant_id() AND EXISTS (SELECT 1 FROM admin_users WHERE admin_users.auth_user_id = auth.uid() AND admin_users.is_active = true))
  WITH CHECK (tenant_id = my_tenant_id() AND EXISTS (SELECT 1 FROM admin_users WHERE admin_users.auth_user_id = auth.uid() AND admin_users.is_active = true));

GRANT SELECT, INSERT, UPDATE ON community_reports TO authenticated;
GRANT SELECT ON community_reports TO anon;
