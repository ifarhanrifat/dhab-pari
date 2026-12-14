-- Migration 1048: Committee onboarding + hardened identity linking.
--
-- Today committee chat access requires a direct admin_users login. Most
-- committee_members rows (11 of 13, checked live before this was written)
-- have no login at all. This lets an authorized admin invite a committee
-- member, who then verifies their own mobile and gets a linked identity --
-- an admin_users row with NO separate password/login of its own
-- (auth_user_id stays NULL), resolved purely through their existing
-- portal login via linked_portal_user_id. Linking an identity never by
-- itself grants a permission -- that stays a separate, explicit step.

ALTER TABLE admin_users ADD COLUMN IF NOT EXISTS can_manage_committee_workspace boolean NOT NULL DEFAULT false;

-- Migration 192's body, verbatim, with one new WHEN arm added -- see that
-- migration's own comment on why this must be a verbatim copy, not a
-- retype from memory.
CREATE OR REPLACE FUNCTION current_admin_permission(perm varchar) RETURNS boolean AS $$
  SELECT COALESCE(
    (SELECT CASE
      WHEN role = 'super_admin' OR secondary_role = 'super_admin' THEN true
      WHEN role = 'viewer' AND (secondary_role IS NULL OR secondary_role = 'viewer') THEN false
      ELSE (CASE perm
        WHEN 'post_transactions' THEN can_post_transactions
        WHEN 'edit_transactions' THEN can_edit_transactions
        WHEN 'delete_transactions' THEN can_delete_transactions
        WHEN 'view_reports' THEN can_view_reports
        WHEN 'approve_transactions' THEN can_approve_transactions
        WHEN 'manage_parties' THEN can_manage_parties
        WHEN 'manage_accounts' THEN can_manage_accounts
        WHEN 'edit_accounts' THEN can_edit_accounts
        WHEN 'delete_accounts' THEN can_delete_accounts
        WHEN 'restore_deleted' THEN can_restore_deleted
        WHEN 'invite_users' THEN can_invite_users
        WHEN 'manage_blood_requests' THEN can_manage_blood_requests
        WHEN 'manage_committee_workspace' THEN can_manage_committee_workspace
        ELSE false
      END)
    END
    FROM admin_users WHERE auth_user_id = auth.uid() AND is_active = true LIMIT 1),
    false
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

-- Identity link. auth_user_id stays nullable (already was) -- a committee
-- member who only ever logs in through the portal has no admin auth_user_id
-- at all, only this link.
ALTER TABLE admin_users
  ADD COLUMN IF NOT EXISTS linked_portal_user_id uuid UNIQUE REFERENCES portal_users(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS linked_at timestamptz,
  ADD COLUMN IF NOT EXISTS linked_by_admin_user_id uuid REFERENCES admin_users(id) ON DELETE SET NULL;

-- A link can never cross tenants -- enforced in the database, not just in
-- application code.
CREATE OR REPLACE FUNCTION enforce_admin_portal_link_same_tenant() RETURNS trigger AS $$
DECLARE v_portal_tenant uuid;
BEGIN
  IF NEW.linked_portal_user_id IS NULL THEN RETURN NEW; END IF;
  SELECT tenant_id INTO v_portal_tenant FROM portal_users WHERE id = NEW.linked_portal_user_id;
  IF v_portal_tenant IS DISTINCT FROM NEW.tenant_id THEN
    RAISE EXCEPTION 'cannot link an admin to a portal account in a different tenant';
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS enforce_admin_portal_link_same_tenant_trg ON admin_users;
CREATE TRIGGER enforce_admin_portal_link_same_tenant_trg
  BEFORE INSERT OR UPDATE OF linked_portal_user_id ON admin_users
  FOR EACH ROW EXECUTE FUNCTION enforce_admin_portal_link_same_tenant();

-- Resolves "my committee identity, however I'm logged in" -- a direct
-- admin login (auth_user_id) or a portal login whose account has been
-- linked. Used wherever committee-gated features need to resolve who the
-- caller is, in place of assuming a direct admin login.
CREATE OR REPLACE FUNCTION current_committee_admin_id() RETURNS uuid AS $$
  SELECT id FROM admin_users WHERE is_active = true AND (
    auth_user_id = auth.uid()
    OR linked_portal_user_id = (SELECT id FROM portal_users WHERE auth_user_id = auth.uid() AND is_active = true LIMIT 1)
  )
  LIMIT 1;
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

-- audit_log was scoped to financial tables only; admin_users identity
-- changes belong in the same trail.
ALTER TABLE audit_log DROP CONSTRAINT IF EXISTS audit_log_table_name_check;
ALTER TABLE audit_log ADD CONSTRAINT audit_log_table_name_check
  CHECK (table_name IN ('bills', 'payments', 'donors', 'vouchers', 'accounts', 'consumers', 'admin_users'));

CREATE TABLE IF NOT EXISTS committee_onboarding_invites (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  committee_member_id uuid NOT NULL REFERENCES committee_members(id) ON DELETE CASCADE,
  invited_by_admin_user_id uuid NOT NULL REFERENCES admin_users(id) ON DELETE SET NULL,
  target_mobile varchar NOT NULL,
  token varchar NOT NULL UNIQUE,
  status varchar NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'verified', 'expired', 'revoked')),
  expires_at timestamptz NOT NULL,
  verified_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS committee_onboarding_invites_member_idx ON committee_onboarding_invites (committee_member_id);

ALTER TABLE committee_onboarding_invites ENABLE ROW LEVEL SECURITY;

CREATE POLICY committee_onboarding_invites_admin_read ON committee_onboarding_invites FOR SELECT TO authenticated
  USING (tenant_id = my_tenant_id() AND current_admin_role() IS NOT NULL);
-- No direct INSERT/UPDATE policy -- only through the RPCs below.

CREATE OR REPLACE FUNCTION invite_committee_member(p_committee_member_id uuid, p_mobile varchar) RETURNS committee_onboarding_invites AS $$
DECLARE
  v_member committee_members;
  v_invite committee_onboarding_invites;
BEGIN
  IF NOT current_admin_permission('manage_committee_workspace') THEN
    RAISE EXCEPTION 'not authorized to invite committee members';
  END IF;
  SELECT * INTO v_member FROM committee_members WHERE id = p_committee_member_id AND tenant_id = my_tenant_id();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'committee member not found';
  END IF;
  IF trim(COALESCE(p_mobile, '')) = '' THEN
    RAISE EXCEPTION 'mobile number required';
  END IF;

  -- Revoke any earlier pending invite for this member before issuing a new one.
  UPDATE committee_onboarding_invites SET status = 'revoked'
    WHERE committee_member_id = p_committee_member_id AND status = 'pending';

  INSERT INTO committee_onboarding_invites (tenant_id, committee_member_id, invited_by_admin_user_id, target_mobile, token, expires_at)
  VALUES (my_tenant_id(), p_committee_member_id, current_admin_user_id(), trim(p_mobile), encode(extensions.gen_random_bytes(24), 'hex'), now() + interval '48 hours')
  RETURNING * INTO v_invite;

  RETURN v_invite;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION invite_committee_member(uuid, varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION invite_committee_member(uuid, varchar) TO authenticated;

CREATE OR REPLACE FUNCTION accept_committee_invite(p_token varchar) RETURNS void AS $$
DECLARE
  v_invite committee_onboarding_invites;
  v_member committee_members;
  v_portal_user_id uuid := current_portal_user_id();
  v_portal_mobile varchar;
  v_portal_tenant uuid;
  v_admin_id uuid;
BEGIN
  IF v_portal_user_id IS NULL THEN
    RAISE EXCEPTION 'you must be logged in with your portal account to accept this invite';
  END IF;

  SELECT * INTO v_invite FROM committee_onboarding_invites WHERE token = p_token FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'invite not found';
  END IF;
  IF v_invite.status <> 'pending' THEN
    RAISE EXCEPTION 'this invite has already been used or revoked';
  END IF;
  IF v_invite.expires_at < now() THEN
    UPDATE committee_onboarding_invites SET status = 'expired' WHERE id = v_invite.id;
    RAISE EXCEPTION 'this invite has expired';
  END IF;

  SELECT mobile, tenant_id INTO v_portal_mobile, v_portal_tenant FROM portal_users WHERE id = v_portal_user_id;
  IF v_portal_tenant IS DISTINCT FROM v_invite.tenant_id THEN
    RAISE EXCEPTION 'this invite is not for your village';
  END IF;
  IF v_portal_mobile IS DISTINCT FROM v_invite.target_mobile THEN
    RAISE EXCEPTION 'this invite was sent to a different mobile number than your account''s';
  END IF;

  SELECT * INTO v_member FROM committee_members WHERE id = v_invite.committee_member_id FOR UPDATE;
  v_admin_id := v_member.admin_user_id;

  IF v_admin_id IS NULL THEN
    INSERT INTO admin_users (email, full_name, role, tenant_id, linked_portal_user_id, linked_at, linked_by_admin_user_id)
    VALUES (
      'committee-' || v_portal_user_id || '@portal.' || v_invite.tenant_id || '.local',
      v_member.name, 'viewer', v_invite.tenant_id, v_portal_user_id, now(), v_invite.invited_by_admin_user_id
    )
    RETURNING id INTO v_admin_id;
    UPDATE committee_members SET admin_user_id = v_admin_id WHERE id = v_member.id;
  ELSE
    UPDATE admin_users SET linked_portal_user_id = v_portal_user_id, linked_at = now(), linked_by_admin_user_id = v_invite.invited_by_admin_user_id
      WHERE id = v_admin_id;
  END IF;

  UPDATE committee_onboarding_invites SET status = 'verified', verified_at = now() WHERE id = v_invite.id;

  INSERT INTO audit_log (table_name, record_id, action, record_data, system, summary, actor_id, actor_name)
  VALUES ('admin_users', v_admin_id, 'update', to_jsonb((SELECT a FROM admin_users a WHERE a.id = v_admin_id)),
    'donors_projects', 'Committee identity linked: ' || v_member.name || ' <-> portal account ' || v_portal_user_id,
    v_invite.invited_by_admin_user_id, (SELECT full_name FROM admin_users WHERE id = v_invite.invited_by_admin_user_id));
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION accept_committee_invite(varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accept_committee_invite(varchar) TO authenticated;

CREATE OR REPLACE FUNCTION unlink_committee_identity(p_admin_user_id uuid) RETURNS void AS $$
DECLARE v_row admin_users;
BEGIN
  IF NOT current_admin_permission('manage_committee_workspace') THEN
    RAISE EXCEPTION 'not authorized to unlink committee identities';
  END IF;
  SELECT * INTO v_row FROM admin_users WHERE id = p_admin_user_id AND tenant_id = my_tenant_id();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'admin account not found';
  END IF;
  UPDATE admin_users SET linked_portal_user_id = NULL, linked_at = NULL, linked_by_admin_user_id = NULL WHERE id = p_admin_user_id;
  INSERT INTO audit_log (table_name, record_id, action, record_data, system, summary, actor_id, actor_name)
  VALUES ('admin_users', p_admin_user_id, 'update', to_jsonb(v_row), 'donors_projects',
    'Committee identity unlinked: ' || v_row.full_name, current_admin_user_id(), current_admin_name());
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION unlink_committee_identity(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION unlink_committee_identity(uuid) TO authenticated;

-- Widen committee-chat access to the resolved identity (direct admin
-- login OR linked portal login), not a direct admin login only.
DROP POLICY IF EXISTS chat_messages_read ON chat_messages;
CREATE POLICY chat_messages_read ON chat_messages FOR SELECT TO authenticated
  USING (
    tenant_id = my_tenant_id()
    AND EXISTS (
      SELECT 1 FROM chat_groups g WHERE g.id = chat_messages.group_id AND (
        (g.kind = 'general' AND current_portal_user_id() IS NOT NULL) OR
        (g.kind = 'committee' AND current_committee_admin_id() IS NOT NULL)
      )
    )
  );

CREATE OR REPLACE FUNCTION post_community_chat_message(p_group_id uuid, p_body text) RETURNS uuid AS $$
DECLARE
  v_group chat_groups;
  v_portal_user_id uuid := current_portal_user_id();
  v_committee_admin_id uuid;
  v_id uuid;
BEGIN
  SELECT * INTO v_group FROM chat_groups WHERE id = p_group_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'chat group not found';
  END IF;
  IF v_group.tenant_id IS DISTINCT FROM COALESCE(my_tenant_id(), request_tenant_id()) THEN
    RAISE EXCEPTION 'not authorized for this tenant';
  END IF;
  IF char_length(trim(COALESCE(p_body, ''))) < 1 OR char_length(trim(p_body)) > 2000 THEN
    RAISE EXCEPTION 'message must be 1-2000 characters';
  END IF;

  IF v_group.kind = 'general' THEN
    IF v_portal_user_id IS NULL THEN
      RAISE EXCEPTION 'portal login required to post in the general chat';
    END IF;
    INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, body)
    VALUES (p_group_id, v_group.tenant_id, v_portal_user_id, trim(p_body))
    RETURNING id INTO v_id;
  ELSIF v_group.kind = 'committee' THEN
    v_committee_admin_id := current_committee_admin_id();
    IF v_committee_admin_id IS NULL THEN
      RAISE EXCEPTION 'committee access required to post in the committee chat';
    END IF;
    INSERT INTO chat_messages (group_id, tenant_id, sender_admin_user_id, body)
    VALUES (p_group_id, v_group.tenant_id, v_committee_admin_id, trim(p_body))
    RETURNING id INTO v_id;
  ELSE
    RAISE EXCEPTION 'unknown group kind';
  END IF;

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION post_community_chat_message(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION post_community_chat_message(uuid, text) TO authenticated;
