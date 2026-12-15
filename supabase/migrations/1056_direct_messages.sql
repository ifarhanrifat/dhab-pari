-- Migration 1056: 1:1 Direct Messages (GupShup). Extends the existing
-- chat_groups/chat_messages schema with a third kind='dm' instead of a
-- parallel schema, so reactions/replies/read-receipts/media/realtime all
-- work on day one -- they're already generic over group_id. The one real
-- gap: general/committee membership today is computed ("every active
-- portal user" / "every active committee admin"), never stored. DMs need
-- a real two-person participant list, so this adds the one table that
-- was missing.

ALTER TABLE chat_groups DROP CONSTRAINT IF EXISTS chat_groups_kind_check;
ALTER TABLE chat_groups ADD CONSTRAINT chat_groups_kind_check CHECK (kind IN ('general', 'committee', 'dm'));

-- The old table-level UNIQUE(tenant_id, kind) assumed one row per kind per
-- tenant -- true for general/committee, never true for dm (many DM pairs
-- per tenant). Replace with a partial index scoped to the two kinds that
-- still need it.
ALTER TABLE chat_groups DROP CONSTRAINT IF EXISTS chat_groups_tenant_id_kind_key;
CREATE UNIQUE INDEX IF NOT EXISTS chat_groups_tenant_kind_singleton
  ON chat_groups (tenant_id, kind) WHERE kind IN ('general', 'committee');

CREATE TABLE IF NOT EXISTS chat_group_members (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id uuid NOT NULL REFERENCES chat_groups(id) ON DELETE CASCADE,
  portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (
    (portal_user_id IS NOT NULL AND admin_user_id IS NULL) OR
    (admin_user_id IS NOT NULL AND portal_user_id IS NULL)
  )
);
CREATE UNIQUE INDEX IF NOT EXISTS chat_group_members_unique_portal ON chat_group_members(group_id, portal_user_id) WHERE portal_user_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS chat_group_members_unique_admin ON chat_group_members(group_id, admin_user_id) WHERE admin_user_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS chat_group_members_portal_idx ON chat_group_members(portal_user_id) WHERE portal_user_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS chat_group_members_admin_idx ON chat_group_members(admin_user_id) WHERE admin_user_id IS NOT NULL;

ALTER TABLE chat_group_members ENABLE ROW LEVEL SECURITY;

-- A SECURITY DEFINER helper, not a bare correlated subquery against this
-- same table -- a self-referencing USING clause here hits Postgres's own
-- infinite-recursion guard (42P17), confirmed live via a real impersonated
-- RLS test (SET LOCAL ROLE authenticated + request.jwt.claims). A
-- SECURITY DEFINER function's own internal query bypasses RLS entirely
-- (same reason current_portal_user_id() querying portal_users -- which
-- also has RLS -- works at all), which is exactly what avoids the
-- recursion: this function is defined before the policy that calls it.
CREATE OR REPLACE FUNCTION chat_dm_member(p_group_id uuid) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_group_members m WHERE m.group_id = p_group_id AND (
      m.portal_user_id = current_portal_user_id() OR m.admin_user_id = current_committee_admin_id()
    )
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

CREATE POLICY chat_group_members_read ON chat_group_members FOR SELECT TO authenticated
  USING (chat_dm_member(group_id));
-- No direct write policy -- only through find_or_create_dm().

-- Extend the two visibility helpers from migration 1055 with a dm branch.
-- chat_reactions_read / chat_read_marks_group_visible / chat_mentions_read
-- all call these same two functions, so this one change cascades to all
-- of them with no further policy edits needed.
CREATE OR REPLACE FUNCTION chat_group_visible_to_me(p_group_id uuid) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_groups g WHERE g.id = p_group_id AND (
      (g.kind = 'general' AND current_portal_user_id() IS NOT NULL) OR
      (g.kind = 'committee' AND current_committee_admin_id() IS NOT NULL) OR
      (g.kind = 'dm' AND chat_dm_member(g.id))
    )
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION chat_message_group_visible_to_me(p_message_id uuid) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_messages cm JOIN chat_groups g ON g.id = cm.group_id
    WHERE cm.id = p_message_id AND cm.tenant_id = my_tenant_id() AND (
      (g.kind = 'general' AND current_portal_user_id() IS NOT NULL) OR
      (g.kind = 'committee' AND current_committee_admin_id() IS NOT NULL) OR
      (g.kind = 'dm' AND chat_dm_member(g.id))
    )
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

-- chat_groups_read (1047) shows general/committee rows to anyone active in
-- the tenant -- a dm row must only be visible to its two members.
DROP POLICY IF EXISTS chat_groups_read ON chat_groups;
CREATE POLICY chat_groups_read ON chat_groups FOR SELECT TO authenticated
  USING (
    tenant_id = COALESCE(my_tenant_id(), request_tenant_id())
    AND (
      (kind IN ('general', 'committee') AND (current_portal_user_id() IS NOT NULL OR current_admin_role() IS NOT NULL))
      OR (kind = 'dm' AND chat_dm_member(id))
    )
  );

-- chat_media_access_allowed (1053) gains the same dm branch, so photo/voice
-- attachments work in DMs through the existing bucket/path convention.
CREATE OR REPLACE FUNCTION chat_media_access_allowed(p_group_id text) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_groups g WHERE g.id::text = p_group_id AND g.tenant_id = my_tenant_id() AND (
      (g.kind = 'general' AND current_portal_user_id() IS NOT NULL) OR
      (g.kind = 'committee' AND current_committee_admin_id() IS NOT NULL) OR
      (g.kind = 'dm' AND chat_dm_member(g.id))
    )
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

-- Idempotent "start a DM" entry point -- returns the existing thread's id
-- if the two people already have one, otherwise creates it.
CREATE OR REPLACE FUNCTION find_or_create_dm(p_target_portal_user_id uuid, p_target_admin_user_id uuid) RETURNS uuid AS $$
DECLARE
  v_tenant_id uuid := my_tenant_id();
  v_my_portal_id uuid := current_portal_user_id();
  v_my_committee_id uuid := current_committee_admin_id();
  v_target_tenant_id uuid;
  v_group_id uuid;
BEGIN
  IF v_tenant_id IS NULL OR (v_my_portal_id IS NULL AND v_my_committee_id IS NULL) THEN
    RAISE EXCEPTION 'login required';
  END IF;
  IF (p_target_portal_user_id IS NULL) = (p_target_admin_user_id IS NULL) THEN
    RAISE EXCEPTION 'specify exactly one target';
  END IF;

  IF p_target_portal_user_id IS NOT NULL THEN
    IF p_target_portal_user_id = v_my_portal_id THEN RAISE EXCEPTION 'cannot message yourself'; END IF;
    SELECT tenant_id INTO v_target_tenant_id FROM portal_users WHERE id = p_target_portal_user_id AND is_active = true;
  ELSE
    IF p_target_admin_user_id = v_my_committee_id THEN RAISE EXCEPTION 'cannot message yourself'; END IF;
    SELECT tenant_id INTO v_target_tenant_id FROM admin_users WHERE id = p_target_admin_user_id AND is_active = true;
  END IF;
  IF v_target_tenant_id IS DISTINCT FROM v_tenant_id THEN
    RAISE EXCEPTION 'recipient not found';
  END IF;

  SELECT me.group_id INTO v_group_id
  FROM chat_group_members me
  JOIN chat_group_members other ON other.group_id = me.group_id AND other.id <> me.id
  JOIN chat_groups g ON g.id = me.group_id AND g.kind = 'dm'
  WHERE (me.portal_user_id = v_my_portal_id OR me.admin_user_id = v_my_committee_id)
    AND (other.portal_user_id IS NOT DISTINCT FROM p_target_portal_user_id)
    AND (other.admin_user_id IS NOT DISTINCT FROM p_target_admin_user_id)
  LIMIT 1;

  IF v_group_id IS NOT NULL THEN
    RETURN v_group_id;
  END IF;

  INSERT INTO chat_groups (tenant_id, kind, name) VALUES (v_tenant_id, 'dm', 'Direct Message') RETURNING id INTO v_group_id;
  INSERT INTO chat_group_members (group_id, portal_user_id, admin_user_id) VALUES
    (v_group_id, v_my_portal_id, v_my_committee_id),
    (v_group_id, p_target_portal_user_id, p_target_admin_user_id);

  RETURN v_group_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION find_or_create_dm(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION find_or_create_dm(uuid, uuid) TO authenticated;

-- The caller's DM inbox: other participant's name, last message, unread.
CREATE OR REPLACE FUNCTION list_my_dms() RETURNS TABLE (
  group_id uuid, other_name varchar, last_body text, last_kind varchar, last_created_at timestamptz, unread boolean
) AS $$
DECLARE
  v_my_portal_id uuid := current_portal_user_id();
  v_my_committee_id uuid := current_committee_admin_id();
BEGIN
  IF v_my_portal_id IS NULL AND v_my_committee_id IS NULL THEN RETURN; END IF;

  RETURN QUERY
    SELECT
      g.id,
      resolve_chat_sender_name(other.portal_user_id, other.admin_user_id),
      lm.body, lm.kind, lm.created_at,
      COALESCE(lm.created_at > (
        SELECT rm.last_read_at FROM chat_read_marks rm WHERE rm.thread_type = 'chat_group' AND rm.thread_ref_id = g.id
          AND (rm.portal_user_id = v_my_portal_id OR rm.admin_user_id = v_my_committee_id)
      ), lm.created_at IS NOT NULL)
    FROM chat_group_members me
    JOIN chat_group_members other ON other.group_id = me.group_id AND other.id <> me.id
    JOIN chat_groups g ON g.id = me.group_id AND g.kind = 'dm'
    LEFT JOIN LATERAL (
      SELECT body, kind, created_at FROM chat_messages cm WHERE cm.group_id = g.id ORDER BY cm.created_at DESC LIMIT 1
    ) lm ON true
    WHERE me.portal_user_id = v_my_portal_id OR me.admin_user_id = v_my_committee_id
    ORDER BY lm.created_at DESC NULLS LAST;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION list_my_dms() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION list_my_dms() TO authenticated;

-- Tenant-wide "find someone to message" -- same shape as search_chat_members
-- but not scoped to one existing group.
CREATE OR REPLACE FUNCTION search_people_to_message(p_query varchar) RETURNS TABLE (id uuid, name varchar, is_portal boolean) AS $$
DECLARE
  v_tenant_id uuid := my_tenant_id();
  v_my_portal_id uuid := current_portal_user_id();
  v_my_committee_id uuid := current_committee_admin_id();
BEGIN
  IF v_tenant_id IS NULL THEN RETURN; END IF;

  RETURN QUERY
    SELECT * FROM (
      SELECT p.id AS id, p.full_name AS name, true AS is_portal FROM portal_users p
      WHERE p.tenant_id = v_tenant_id AND p.is_active = true AND p.id IS DISTINCT FROM v_my_portal_id
        AND (p_query = '' OR p.full_name ILIKE '%' || p_query || '%')
      UNION ALL
      SELECT a.id AS id, a.full_name AS name, false AS is_portal FROM admin_users a
      WHERE a.tenant_id = v_tenant_id AND a.is_active = true AND a.id IS DISTINCT FROM v_my_committee_id
        AND (p_query = '' OR a.full_name ILIKE '%' || p_query || '%')
    ) matches
    ORDER BY name LIMIT 15;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION search_people_to_message(varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION search_people_to_message(varchar) TO authenticated;

-- post_community_chat_message gains a dm branch -- authorize via
-- chat_dm_member() instead of the general/committee checks, no mute-check
-- (muting isn't a concept that applies to a 1:1 thread). Everything else
-- (mention insertion/notifications) is carried over unchanged from 1052 --
-- this function's real current signature has two mention-array params
-- that migration 1051's copy (what this file was drafted against) didn't
-- have yet.
CREATE OR REPLACE FUNCTION post_community_chat_message(
  p_group_id uuid, p_body text, p_reply_to_message_id uuid DEFAULT NULL,
  p_kind varchar DEFAULT 'text', p_attachment_path text DEFAULT NULL, p_attachment_duration_seconds int DEFAULT NULL,
  p_mentioned_portal_ids uuid[] DEFAULT NULL, p_mentioned_admin_ids uuid[] DEFAULT NULL
) RETURNS uuid AS $$
DECLARE
  v_group chat_groups;
  v_portal_user_id uuid := current_portal_user_id();
  v_committee_admin_id uuid;
  v_reply chat_messages;
  v_id uuid;
  v_body text := trim(COALESCE(p_body, ''));
  v_sender_name varchar;
  v_mention_portal_id uuid;
  v_mention_admin_id uuid;
  v_mention_admin admin_users;
BEGIN
  SELECT * INTO v_group FROM chat_groups WHERE chat_groups.id = p_group_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'chat group not found';
  END IF;
  IF v_group.tenant_id IS DISTINCT FROM COALESCE(my_tenant_id(), request_tenant_id()) THEN
    RAISE EXCEPTION 'not authorized for this tenant';
  END IF;
  IF p_kind NOT IN ('text', 'image', 'voice') THEN
    RAISE EXCEPTION 'unknown message kind';
  END IF;
  IF p_kind = 'text' AND (char_length(v_body) < 1 OR char_length(v_body) > 2000) THEN
    RAISE EXCEPTION 'message must be 1-2000 characters';
  END IF;
  IF p_kind <> 'text' AND char_length(v_body) > 2000 THEN
    RAISE EXCEPTION 'caption too long';
  END IF;
  IF p_kind IN ('image', 'voice') AND p_attachment_path IS NULL THEN
    RAISE EXCEPTION 'attachment required';
  END IF;
  IF p_attachment_path IS NOT NULL AND p_attachment_path NOT LIKE (p_group_id::text || '/%') THEN
    RAISE EXCEPTION 'attachment path must belong to this group';
  END IF;
  IF p_reply_to_message_id IS NOT NULL THEN
    SELECT * INTO v_reply FROM chat_messages WHERE chat_messages.id = p_reply_to_message_id AND group_id = p_group_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'original message not found in this chat'; END IF;
  END IF;

  IF v_group.kind = 'general' THEN
    IF v_portal_user_id IS NULL THEN
      RAISE EXCEPTION 'portal login required to post in the general chat';
    END IF;
    IF EXISTS (SELECT 1 FROM chat_group_mutes WHERE group_id = p_group_id AND muted_portal_user_id = v_portal_user_id) THEN
      RAISE EXCEPTION 'you have been muted in this chat';
    END IF;
    INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds)
    VALUES (p_group_id, v_group.tenant_id, v_portal_user_id, v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds)
    RETURNING id INTO v_id;
  ELSIF v_group.kind = 'committee' THEN
    v_committee_admin_id := current_committee_admin_id();
    IF v_committee_admin_id IS NULL THEN
      RAISE EXCEPTION 'committee access required to post in the committee chat';
    END IF;
    IF EXISTS (SELECT 1 FROM chat_group_mutes WHERE group_id = p_group_id AND muted_admin_user_id = v_committee_admin_id) THEN
      RAISE EXCEPTION 'you have been muted in this chat';
    END IF;
    INSERT INTO chat_messages (group_id, tenant_id, sender_admin_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds)
    VALUES (p_group_id, v_group.tenant_id, v_committee_admin_id, v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds)
    RETURNING id INTO v_id;
  ELSIF v_group.kind = 'dm' THEN
    IF NOT chat_dm_member(p_group_id) THEN
      RAISE EXCEPTION 'not a participant in this conversation';
    END IF;
    v_committee_admin_id := current_committee_admin_id();
    INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, sender_admin_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds)
    VALUES (
      p_group_id, v_group.tenant_id,
      CASE WHEN v_portal_user_id IS NOT NULL THEN v_portal_user_id END,
      CASE WHEN v_portal_user_id IS NULL THEN v_committee_admin_id END,
      v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds
    )
    RETURNING id INTO v_id;
  ELSE
    RAISE EXCEPTION 'unknown group kind';
  END IF;

  v_sender_name := resolve_chat_sender_name(v_portal_user_id, v_committee_admin_id);

  IF p_mentioned_portal_ids IS NOT NULL THEN
    FOREACH v_mention_portal_id IN ARRAY p_mentioned_portal_ids LOOP
      IF v_mention_portal_id IS NULL THEN CONTINUE; END IF;
      INSERT INTO chat_mentions (message_id, mentioned_portal_user_id) VALUES (v_id, v_mention_portal_id);
      INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
      SELECT v_mention_portal_id, 'chat_mention', COALESCE(v_sender_name, 'Someone') || ' mentioned you', left(v_body, 200), '/portal/community-chat'
      WHERE EXISTS (SELECT 1 FROM portal_users WHERE id = v_mention_portal_id AND tenant_id = v_group.tenant_id);
    END LOOP;
  END IF;

  IF p_mentioned_admin_ids IS NOT NULL THEN
    FOREACH v_mention_admin_id IN ARRAY p_mentioned_admin_ids LOOP
      IF v_mention_admin_id IS NULL THEN CONTINUE; END IF;
      INSERT INTO chat_mentions (message_id, mentioned_admin_user_id) VALUES (v_id, v_mention_admin_id);
      SELECT * INTO v_mention_admin FROM admin_users WHERE id = v_mention_admin_id AND tenant_id = v_group.tenant_id;
      IF FOUND THEN
        IF v_mention_admin.linked_portal_user_id IS NOT NULL THEN
          INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
          VALUES (v_mention_admin.linked_portal_user_id, 'chat_mention', COALESCE(v_sender_name, 'Someone') || ' mentioned you', left(v_body, 200), '/portal/committee-chat');
        ELSIF v_mention_admin.auth_user_id IS NOT NULL THEN
          INSERT INTO notifications (recipient_id, event_type, title, body, link)
          VALUES (v_mention_admin.id, 'chat_mention', COALESCE(v_sender_name, 'Someone') || ' mentioned you', left(v_body, 200), '/admin/committee-chat');
        END IF;
      END IF;
    END LOOP;
  END IF;

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- get_chat_messages gains the same dm authorization branch.
CREATE OR REPLACE FUNCTION get_chat_messages(p_group_id uuid, p_limit int DEFAULT 200)
RETURNS TABLE (
  id uuid, body text, created_at timestamptz, sender_portal_user_id uuid, sender_admin_user_id uuid, sender_name varchar,
  is_deleted boolean, reactions jsonb, kind varchar, attachment_path text, attachment_duration_seconds int,
  reply_to_message_id uuid, reply_to_body text, reply_to_sender_name varchar, seen boolean, mentions jsonb
) AS $$
DECLARE
  v_group chat_groups;
  v_my_portal_id uuid := current_portal_user_id();
  v_my_committee_id uuid := current_committee_admin_id();
BEGIN
  SELECT * INTO v_group FROM chat_groups WHERE chat_groups.id = p_group_id;
  IF NOT FOUND OR v_group.tenant_id IS DISTINCT FROM my_tenant_id() THEN
    RAISE EXCEPTION 'chat group not found';
  END IF;
  IF v_group.kind = 'general' AND v_my_portal_id IS NULL THEN
    RAISE EXCEPTION 'portal login required';
  ELSIF v_group.kind = 'committee' AND v_my_committee_id IS NULL THEN
    RAISE EXCEPTION 'committee access required';
  ELSIF v_group.kind = 'dm' AND NOT chat_dm_member(p_group_id) THEN
    RAISE EXCEPTION 'not a participant in this conversation';
  END IF;

  RETURN QUERY
    SELECT cm.id, cm.body, cm.created_at, cm.sender_portal_user_id, cm.sender_admin_user_id,
      resolve_chat_sender_name(cm.sender_portal_user_id, cm.sender_admin_user_id),
      cm.deleted_at IS NOT NULL,
      COALESCE((
        SELECT jsonb_agg(jsonb_build_object('emoji', r.emoji, 'count', r.cnt, 'reacted_by_me', r.reacted_by_me) ORDER BY r.emoji)
        FROM (
          SELECT cr.emoji, count(*) AS cnt,
            bool_or(
              (v_my_portal_id IS NOT NULL AND cr.reactor_portal_user_id = v_my_portal_id) OR
              (v_my_committee_id IS NOT NULL AND cr.reactor_admin_user_id = v_my_committee_id)
            ) AS reacted_by_me
          FROM chat_reactions cr WHERE cr.message_id = cm.id GROUP BY cr.emoji
        ) r
      ), '[]'::jsonb),
      cm.kind, cm.attachment_path, cm.attachment_duration_seconds,
      cm.reply_to_message_id, rt.body, resolve_chat_sender_name(rt.sender_portal_user_id, rt.sender_admin_user_id),
      EXISTS (
        SELECT 1 FROM chat_read_marks rm WHERE rm.thread_type = 'chat_group' AND rm.thread_ref_id = p_group_id
          AND rm.last_read_at >= cm.created_at
          AND NOT (
            (cm.sender_portal_user_id IS NOT NULL AND rm.portal_user_id = cm.sender_portal_user_id) OR
            (cm.sender_admin_user_id IS NOT NULL AND rm.admin_user_id = cm.sender_admin_user_id)
          )
      ),
      COALESCE((
        SELECT jsonb_agg(jsonb_build_object('id', COALESCE(mn.mentioned_portal_user_id, mn.mentioned_admin_user_id), 'name', resolve_chat_sender_name(mn.mentioned_portal_user_id, mn.mentioned_admin_user_id)))
        FROM chat_mentions mn WHERE mn.message_id = cm.id
      ), '[]'::jsonb)
    FROM chat_messages cm
    LEFT JOIN chat_messages rt ON rt.id = cm.reply_to_message_id
    WHERE cm.group_id = p_group_id ORDER BY cm.created_at ASC LIMIT p_limit;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;
