-- Migration 1047: Community Chat MVP (Phase 1 of the Community App plan).
-- Scope, as decided: every active portal user can post in their tenant's
-- one "general" chat; the "committee" chat is gated on an existing active
-- admin_users login (the onboarding/portal-identity-linking system is a
-- later phase, not a blocker for this first release). Two fixed groups
-- per tenant -- no custom/cross-village groups yet, that is later scope.

CREATE TABLE IF NOT EXISTS chat_groups (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  kind varchar NOT NULL CHECK (kind IN ('general', 'committee')),
  name varchar NOT NULL,
  name_ur varchar,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, kind)
);

CREATE TABLE IF NOT EXISTS chat_messages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id uuid NOT NULL REFERENCES chat_groups(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  sender_portal_user_id uuid REFERENCES portal_users(id) ON DELETE SET NULL,
  sender_admin_user_id uuid REFERENCES admin_users(id) ON DELETE SET NULL,
  body text NOT NULL CHECK (char_length(trim(body)) BETWEEN 1 AND 2000),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (
    (sender_portal_user_id IS NOT NULL AND sender_admin_user_id IS NULL) OR
    (sender_admin_user_id IS NOT NULL AND sender_portal_user_id IS NULL)
  )
);

CREATE INDEX IF NOT EXISTS chat_messages_group_created_idx ON chat_messages (group_id, created_at);

ALTER TABLE chat_groups ENABLE ROW LEVEL SECURITY;
ALTER TABLE chat_messages ENABLE ROW LEVEL SECURITY;

-- Anyone with an active session in this tenant can see which groups exist
-- (just id/name/kind -- the messages themselves are gated separately below).
CREATE POLICY chat_groups_read ON chat_groups FOR SELECT TO authenticated
  USING (
    tenant_id = COALESCE(my_tenant_id(), request_tenant_id())
    AND (current_portal_user_id() IS NOT NULL OR current_admin_role() IS NOT NULL)
  );

-- Reading messages: a "general" group opens to any active portal user of
-- that tenant; a "committee" group opens to any active admin of that
-- tenant. No INSERT policy at all -- every message is written through
-- post_community_chat_message() below, never a direct client insert, so
-- the sender can never be spoofed client-side.
CREATE POLICY chat_messages_read ON chat_messages FOR SELECT TO authenticated
  USING (
    tenant_id = my_tenant_id()
    AND EXISTS (
      SELECT 1 FROM chat_groups g WHERE g.id = chat_messages.group_id AND (
        (g.kind = 'general' AND current_portal_user_id() IS NOT NULL) OR
        (g.kind = 'committee' AND current_admin_role() IS NOT NULL)
      )
    )
  );

CREATE OR REPLACE FUNCTION post_community_chat_message(p_group_id uuid, p_body text) RETURNS uuid AS $$
DECLARE
  v_group chat_groups;
  v_portal_user_id uuid := current_portal_user_id();
  v_admin_user_id uuid := current_admin_user_id();
  v_is_admin boolean := current_admin_role() IS NOT NULL;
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
    IF NOT v_is_admin OR v_admin_user_id IS NULL THEN
      RAISE EXCEPTION 'admin login required to post in the committee chat';
    END IF;
    INSERT INTO chat_messages (group_id, tenant_id, sender_admin_user_id, body)
    VALUES (p_group_id, v_group.tenant_id, v_admin_user_id, trim(p_body))
    RETURNING id INTO v_id;
  ELSE
    RAISE EXCEPTION 'unknown group kind';
  END IF;

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION post_community_chat_message(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION post_community_chat_message(uuid, text) TO authenticated;

-- Seed both groups for every tenant that exists today.
INSERT INTO chat_groups (tenant_id, kind, name, name_ur)
SELECT id, 'general', name || ' Community Chat', NULL FROM tenants
ON CONFLICT (tenant_id, kind) DO NOTHING;

INSERT INTO chat_groups (tenant_id, kind, name, name_ur)
SELECT id, 'committee', name || ' Committee Chat', NULL FROM tenants
ON CONFLICT (tenant_id, kind) DO NOTHING;

-- Any future tenant automatically gets both groups too.
CREATE OR REPLACE FUNCTION seed_chat_groups_for_new_tenant() RETURNS trigger AS $$
BEGIN
  INSERT INTO chat_groups (tenant_id, kind, name) VALUES (NEW.id, 'general', NEW.name || ' Community Chat')
  ON CONFLICT (tenant_id, kind) DO NOTHING;
  INSERT INTO chat_groups (tenant_id, kind, name) VALUES (NEW.id, 'committee', NEW.name || ' Committee Chat')
  ON CONFLICT (tenant_id, kind) DO NOTHING;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS seed_chat_groups_after_tenant_insert ON tenants;
CREATE TRIGGER seed_chat_groups_after_tenant_insert
  AFTER INSERT ON tenants FOR EACH ROW EXECUTE FUNCTION seed_chat_groups_for_new_tenant();

-- Portal-side unread tracking reuses the existing polymorphic read-marks
-- table rather than inventing a second one -- just widen its thread_type
-- enum to include this new kind of thread.
ALTER TABLE chat_read_marks DROP CONSTRAINT IF EXISTS chat_read_marks_thread_type_check;
ALTER TABLE chat_read_marks ADD CONSTRAINT chat_read_marks_thread_type_check
  CHECK (thread_type IN ('hourly_booking', 'rental_booking', 'equipment_booking', 'shadi_vehicle_request', 'trip', 'adda', 'chat_group'));

ALTER PUBLICATION supabase_realtime ADD TABLE chat_messages;
