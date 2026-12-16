-- GupShup per-chat Pin and Archive (WhatsApp's chat-list long-press
-- menu). Personal to each viewer, like chat_thread_mutes -- pinning or
-- archiving a chat for yourself doesn't affect anyone else's list.

CREATE TABLE IF NOT EXISTS chat_thread_flags (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id uuid NOT NULL REFERENCES chat_groups(id) ON DELETE CASCADE,
  portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  pinned_at timestamptz,
  archived_at timestamptz,
  CHECK ((portal_user_id IS NOT NULL) <> (admin_user_id IS NOT NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS chat_thread_flags_portal_uniq ON chat_thread_flags (group_id, portal_user_id) WHERE portal_user_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS chat_thread_flags_admin_uniq ON chat_thread_flags (group_id, admin_user_id) WHERE admin_user_id IS NOT NULL;

ALTER TABLE chat_thread_flags ENABLE ROW LEVEL SECURITY;

CREATE POLICY chat_thread_flags_self ON chat_thread_flags FOR ALL
  USING (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id())
  WITH CHECK (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id());

REVOKE ALL ON chat_thread_flags FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON chat_thread_flags TO authenticated;

CREATE OR REPLACE FUNCTION set_chat_thread_pinned(p_group_id uuid, p_pinned boolean)
RETURNS void AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
  v_updated int;
BEGIN
  IF v_portal_id IS NULL AND v_admin_id IS NULL THEN RAISE EXCEPTION 'not authorized'; END IF;
  UPDATE chat_thread_flags SET pinned_at = CASE WHEN p_pinned THEN now() ELSE NULL END
  WHERE group_id = p_group_id
    AND ((v_portal_id IS NOT NULL AND portal_user_id = v_portal_id) OR (v_admin_id IS NOT NULL AND admin_user_id = v_admin_id));
  GET DIAGNOSTICS v_updated = ROW_COUNT;
  IF v_updated = 0 AND p_pinned THEN
    INSERT INTO chat_thread_flags (group_id, portal_user_id, admin_user_id, pinned_at) VALUES (p_group_id, v_portal_id, v_admin_id, now());
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION set_chat_thread_archived(p_group_id uuid, p_archived boolean)
RETURNS void AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
  v_updated int;
BEGIN
  IF v_portal_id IS NULL AND v_admin_id IS NULL THEN RAISE EXCEPTION 'not authorized'; END IF;
  UPDATE chat_thread_flags SET archived_at = CASE WHEN p_archived THEN now() ELSE NULL END
  WHERE group_id = p_group_id
    AND ((v_portal_id IS NOT NULL AND portal_user_id = v_portal_id) OR (v_admin_id IS NOT NULL AND admin_user_id = v_admin_id));
  GET DIAGNOSTICS v_updated = ROW_COUNT;
  IF v_updated = 0 AND p_archived THEN
    INSERT INTO chat_thread_flags (group_id, portal_user_id, admin_user_id, archived_at) VALUES (p_group_id, v_portal_id, v_admin_id, now());
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION chat_thread_pinned_for_me(p_group_id uuid) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_thread_flags WHERE group_id = p_group_id AND pinned_at IS NOT NULL
      AND ((portal_user_id IS NOT NULL AND portal_user_id = current_portal_user_id())
        OR (admin_user_id IS NOT NULL AND admin_user_id = current_committee_admin_id()))
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION chat_thread_archived_for_me(p_group_id uuid) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_thread_flags WHERE group_id = p_group_id AND archived_at IS NOT NULL
      AND ((portal_user_id IS NOT NULL AND portal_user_id = current_portal_user_id())
        OR (admin_user_id IS NOT NULL AND admin_user_id = current_committee_admin_id()))
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION set_chat_thread_pinned(uuid, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION set_chat_thread_archived(uuid, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION chat_thread_pinned_for_me(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION chat_thread_archived_for_me(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION set_chat_thread_pinned(uuid, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION set_chat_thread_archived(uuid, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION chat_thread_pinned_for_me(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION chat_thread_archived_for_me(uuid) TO authenticated;

-- list_my_chats gains pinned/archived, and now sorts pinned chats to the
-- top (WhatsApp keeps pins pinned regardless of recency), recency within
-- each group otherwise.
DROP FUNCTION IF EXISTS list_my_chats();
CREATE OR REPLACE FUNCTION list_my_chats() RETURNS TABLE (
  group_id uuid, kind varchar, title varchar, avatar_url text,
  last_body text, last_kind varchar, last_created_at timestamptz, unread boolean, muted boolean,
  pinned boolean, archived boolean
) AS $$
DECLARE
  v_my_portal_id uuid := current_portal_user_id();
  v_my_committee_id uuid := current_committee_admin_id();
  v_tenant_id uuid := my_tenant_id();
BEGIN
  IF v_tenant_id IS NULL OR (v_my_portal_id IS NULL AND v_my_committee_id IS NULL) THEN RETURN; END IF;

  RETURN QUERY
    SELECT
      g.id, g.kind, g.name, NULL::text,
      lm.body, lm.kind, lm.created_at,
      COALESCE(lm.created_at > (
        SELECT rm.last_read_at FROM chat_read_marks rm WHERE rm.thread_type = 'chat_group' AND rm.thread_ref_id = g.id AND rm.portal_user_id = v_my_portal_id
      ), lm.created_at IS NOT NULL),
      chat_thread_muted_for_me(g.id), chat_thread_pinned_for_me(g.id), chat_thread_archived_for_me(g.id)
    FROM chat_groups g
    LEFT JOIN LATERAL (
      SELECT cm.body, cm.kind, cm.created_at FROM chat_messages cm WHERE cm.group_id = g.id ORDER BY cm.created_at DESC LIMIT 1
    ) lm ON true
    WHERE g.tenant_id = v_tenant_id AND g.kind = 'general' AND v_my_portal_id IS NOT NULL

    UNION ALL

    SELECT
      g.id, g.kind, g.name, NULL::text,
      lm.body, lm.kind, lm.created_at,
      COALESCE(lm.created_at > (
        SELECT rm.last_read_at FROM chat_read_marks rm WHERE rm.thread_type = 'chat_group' AND rm.thread_ref_id = g.id AND rm.admin_user_id = v_my_committee_id
      ), lm.created_at IS NOT NULL),
      chat_thread_muted_for_me(g.id), chat_thread_pinned_for_me(g.id), chat_thread_archived_for_me(g.id)
    FROM chat_groups g
    LEFT JOIN LATERAL (
      SELECT cm.body, cm.kind, cm.created_at FROM chat_messages cm WHERE cm.group_id = g.id ORDER BY cm.created_at DESC LIMIT 1
    ) lm ON true
    WHERE g.tenant_id = v_tenant_id AND g.kind = 'committee' AND v_my_committee_id IS NOT NULL

    UNION ALL

    SELECT
      g.id, g.kind,
      resolve_chat_sender_name(other.portal_user_id, other.admin_user_id),
      resolve_chat_sender_avatar(other.portal_user_id, other.admin_user_id),
      lm.body, lm.kind, lm.created_at,
      COALESCE(lm.created_at > (
        SELECT rm.last_read_at FROM chat_read_marks rm WHERE rm.thread_type = 'chat_group' AND rm.thread_ref_id = g.id
          AND (rm.portal_user_id = v_my_portal_id OR rm.admin_user_id = v_my_committee_id)
      ), lm.created_at IS NOT NULL),
      chat_thread_muted_for_me(g.id), chat_thread_pinned_for_me(g.id), chat_thread_archived_for_me(g.id)
    FROM chat_group_members me
    JOIN chat_group_members other ON other.group_id = me.group_id AND other.id <> me.id
    JOIN chat_groups g ON g.id = me.group_id AND g.kind = 'dm'
    LEFT JOIN LATERAL (
      SELECT cm.body, cm.kind, cm.created_at FROM chat_messages cm WHERE cm.group_id = g.id ORDER BY cm.created_at DESC LIMIT 1
    ) lm ON true
    WHERE me.portal_user_id = v_my_portal_id OR me.admin_user_id = v_my_committee_id

    UNION ALL

    SELECT
      g.id, g.kind, g.name, g.avatar_url,
      lm.body, lm.kind, lm.created_at,
      COALESCE(lm.created_at > (
        SELECT rm.last_read_at FROM chat_read_marks rm WHERE rm.thread_type = 'chat_group' AND rm.thread_ref_id = g.id
          AND (rm.portal_user_id = v_my_portal_id OR rm.admin_user_id = v_my_committee_id)
      ), lm.created_at IS NOT NULL),
      chat_thread_muted_for_me(g.id), chat_thread_pinned_for_me(g.id), chat_thread_archived_for_me(g.id)
    FROM chat_group_members me
    JOIN chat_groups g ON g.id = me.group_id AND g.kind = 'custom'
    LEFT JOIN LATERAL (
      SELECT cm.body, cm.kind, cm.created_at FROM chat_messages cm WHERE cm.group_id = g.id ORDER BY cm.created_at DESC LIMIT 1
    ) lm ON true
    WHERE me.portal_user_id = v_my_portal_id OR me.admin_user_id = v_my_committee_id

    ORDER BY 10 DESC, 7 DESC NULLS LAST;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION list_my_chats() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION list_my_chats() TO authenticated;
