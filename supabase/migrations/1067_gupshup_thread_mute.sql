-- GupShup per-chat "Mute notifications" (distinct from chat_group_mutes,
-- which silences a specific PERSON in a group for everyone -- this lets a
-- viewer silence push notifications for one whole chat for themselves only,
-- same as WhatsApp's own per-conversation mute).

CREATE TABLE IF NOT EXISTS chat_thread_mutes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id uuid NOT NULL REFERENCES chat_groups(id) ON DELETE CASCADE,
  portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  muted_until timestamptz, -- NULL = muted indefinitely
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((portal_user_id IS NOT NULL) <> (admin_user_id IS NOT NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS chat_thread_mutes_portal_uniq ON chat_thread_mutes (group_id, portal_user_id) WHERE portal_user_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS chat_thread_mutes_admin_uniq ON chat_thread_mutes (group_id, admin_user_id) WHERE admin_user_id IS NOT NULL;

ALTER TABLE chat_thread_mutes ENABLE ROW LEVEL SECURITY;

CREATE POLICY chat_thread_mutes_self ON chat_thread_mutes FOR ALL
  USING (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id())
  WITH CHECK (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id());

REVOKE ALL ON chat_thread_mutes FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON chat_thread_mutes TO authenticated;

CREATE OR REPLACE FUNCTION mute_chat_thread(p_group_id uuid, p_duration text DEFAULT 'always')
RETURNS void AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
  v_until timestamptz;
BEGIN
  IF v_portal_id IS NULL AND v_admin_id IS NULL THEN
    RAISE EXCEPTION 'not authorized';
  END IF;
  IF p_duration NOT IN ('8h', '1week', 'always') THEN
    RAISE EXCEPTION 'unknown mute duration';
  END IF;
  v_until := CASE p_duration WHEN '8h' THEN now() + interval '8 hours' WHEN '1week' THEN now() + interval '7 days' ELSE NULL END;
  DELETE FROM chat_thread_mutes WHERE group_id = p_group_id
    AND ((v_portal_id IS NOT NULL AND portal_user_id = v_portal_id) OR (v_admin_id IS NOT NULL AND admin_user_id = v_admin_id));
  INSERT INTO chat_thread_mutes (group_id, portal_user_id, admin_user_id, muted_until) VALUES (p_group_id, v_portal_id, v_admin_id, v_until);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION unmute_chat_thread(p_group_id uuid)
RETURNS void AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
BEGIN
  DELETE FROM chat_thread_mutes WHERE group_id = p_group_id
    AND ((v_portal_id IS NOT NULL AND portal_user_id = v_portal_id) OR (v_admin_id IS NOT NULL AND admin_user_id = v_admin_id));
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- For the frontend: "is this chat muted for me right now".
CREATE OR REPLACE FUNCTION chat_thread_muted_for_me(p_group_id uuid)
RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_thread_mutes
    WHERE group_id = p_group_id AND (muted_until IS NULL OR muted_until > now())
      AND ((portal_user_id IS NOT NULL AND portal_user_id = current_portal_user_id())
        OR (admin_user_id IS NOT NULL AND admin_user_id = current_committee_admin_id()))
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

-- For the push-notification loop inside post_community_chat_message: "is
-- this chat muted for this specific recipient" (explicit ids, since the
-- loop is iterating OTHER members, not the caller).
CREATE OR REPLACE FUNCTION chat_thread_muted_by(p_group_id uuid, p_portal_user_id uuid, p_admin_user_id uuid)
RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_thread_mutes
    WHERE group_id = p_group_id AND (muted_until IS NULL OR muted_until > now())
      AND ((p_portal_user_id IS NOT NULL AND portal_user_id = p_portal_user_id)
        OR (p_admin_user_id IS NOT NULL AND admin_user_id = p_admin_user_id))
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION mute_chat_thread(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION unmute_chat_thread(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION chat_thread_muted_for_me(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION chat_thread_muted_by(uuid, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION mute_chat_thread(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION unmute_chat_thread(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION chat_thread_muted_for_me(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION chat_thread_muted_by(uuid, uuid, uuid) TO authenticated;

-- post_community_chat_message: skip push (not the message itself) for any
-- recipient who has this one chat muted. Same body as 1066, with each
-- push-recipient loop guarded by chat_thread_muted_by().
CREATE OR REPLACE FUNCTION post_community_chat_message(
  p_group_id uuid, p_body text, p_reply_to_message_id uuid DEFAULT NULL,
  p_kind varchar DEFAULT 'text', p_attachment_path text DEFAULT NULL, p_attachment_duration_seconds int DEFAULT NULL,
  p_mentioned_portal_ids uuid[] DEFAULT NULL, p_mentioned_admin_ids uuid[] DEFAULT NULL,
  p_forwarded boolean DEFAULT false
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
  v_link text;
  v_preview text;
  v_recipient record;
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
    INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds, forwarded)
    VALUES (p_group_id, v_group.tenant_id, v_portal_user_id, v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds, p_forwarded)
    RETURNING id INTO v_id;
  ELSIF v_group.kind = 'committee' THEN
    v_committee_admin_id := current_committee_admin_id();
    IF v_committee_admin_id IS NULL THEN
      RAISE EXCEPTION 'committee access required to post in the committee chat';
    END IF;
    IF EXISTS (SELECT 1 FROM chat_group_mutes WHERE group_id = p_group_id AND muted_admin_user_id = v_committee_admin_id) THEN
      RAISE EXCEPTION 'you have been muted in this chat';
    END IF;
    INSERT INTO chat_messages (group_id, tenant_id, sender_admin_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds, forwarded)
    VALUES (p_group_id, v_group.tenant_id, v_committee_admin_id, v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds, p_forwarded)
    RETURNING id INTO v_id;
  ELSIF v_group.kind IN ('dm', 'custom') THEN
    IF NOT chat_dm_member(p_group_id) THEN
      RAISE EXCEPTION 'not a member of this chat';
    END IF;
    IF v_group.kind = 'custom' AND v_group.admin_only_posting AND NOT chat_group_admin(p_group_id) THEN
      RAISE EXCEPTION 'only group admins can send messages in this group';
    END IF;
    v_committee_admin_id := current_committee_admin_id();
    INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, sender_admin_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds, forwarded)
    VALUES (
      p_group_id, v_group.tenant_id,
      CASE WHEN v_portal_user_id IS NOT NULL THEN v_portal_user_id END,
      CASE WHEN v_portal_user_id IS NULL THEN v_committee_admin_id END,
      v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds, p_forwarded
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

  v_link := CASE v_group.kind
    WHEN 'general' THEN '/chats/village'
    WHEN 'committee' THEN '/chats/committee'
    WHEN 'dm' THEN '/chats/dm/' || p_group_id::text
    WHEN 'custom' THEN '/chats/groups/' || p_group_id::text
  END;
  v_preview := CASE p_kind
    WHEN 'image' THEN '📷 Photo'
    WHEN 'voice' THEN '🎤 Voice message'
    ELSE left(v_body, 150)
  END;

  IF v_group.kind = 'general' THEN
    FOR v_recipient IN
      SELECT id AS portal_user_id, NULL::uuid AS admin_user_id FROM portal_users
      WHERE tenant_id = v_group.tenant_id AND is_active = true AND id IS DISTINCT FROM v_portal_user_id
    LOOP
      IF NOT chat_thread_muted_by(p_group_id, v_recipient.portal_user_id, v_recipient.admin_user_id) THEN
        PERFORM notify_gupshup_push(v_group.tenant_id, v_recipient.portal_user_id, v_recipient.admin_user_id, COALESCE(v_sender_name, 'Someone'), v_preview, v_link);
      END IF;
    END LOOP;
  ELSIF v_group.kind = 'committee' THEN
    FOR v_recipient IN
      SELECT NULL::uuid AS portal_user_id, id AS admin_user_id FROM admin_users
      WHERE tenant_id = v_group.tenant_id AND is_active = true AND id IS DISTINCT FROM v_committee_admin_id
    LOOP
      IF NOT chat_thread_muted_by(p_group_id, v_recipient.portal_user_id, v_recipient.admin_user_id) THEN
        PERFORM notify_gupshup_push(v_group.tenant_id, v_recipient.portal_user_id, v_recipient.admin_user_id, COALESCE(v_sender_name, 'Someone'), v_preview, v_link);
      END IF;
    END LOOP;
  ELSIF v_group.kind IN ('dm', 'custom') THEN
    FOR v_recipient IN
      SELECT portal_user_id, admin_user_id FROM chat_group_members WHERE group_id = p_group_id
        AND NOT ((portal_user_id IS NOT NULL AND portal_user_id = v_portal_user_id) OR (admin_user_id IS NOT NULL AND admin_user_id = v_committee_admin_id))
    LOOP
      IF NOT chat_thread_muted_by(p_group_id, v_recipient.portal_user_id, v_recipient.admin_user_id) THEN
        PERFORM notify_gupshup_push(v_group.tenant_id, v_recipient.portal_user_id, v_recipient.admin_user_id, COALESCE(v_sender_name, 'Someone'), v_preview, v_link);
      END IF;
    END LOOP;
  END IF;

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION post_community_chat_message(uuid, text, uuid, varchar, text, int, uuid[], uuid[], boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION post_community_chat_message(uuid, text, uuid, varchar, text, int, uuid[], uuid[], boolean) TO authenticated;

-- list_my_chats gains muted, so the chat list can show a mute icon.
DROP FUNCTION IF EXISTS list_my_chats();
CREATE OR REPLACE FUNCTION list_my_chats() RETURNS TABLE (
  group_id uuid, kind varchar, title varchar, avatar_url text,
  last_body text, last_kind varchar, last_created_at timestamptz, unread boolean, muted boolean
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
      chat_thread_muted_for_me(g.id)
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
      chat_thread_muted_for_me(g.id)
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
      chat_thread_muted_for_me(g.id)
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
      chat_thread_muted_for_me(g.id)
    FROM chat_group_members me
    JOIN chat_groups g ON g.id = me.group_id AND g.kind = 'custom'
    LEFT JOIN LATERAL (
      SELECT cm.body, cm.kind, cm.created_at FROM chat_messages cm WHERE cm.group_id = g.id ORDER BY cm.created_at DESC LIMIT 1
    ) lm ON true
    WHERE me.portal_user_id = v_my_portal_id OR me.admin_user_id = v_my_committee_id

    ORDER BY 7 DESC NULLS LAST;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION list_my_chats() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION list_my_chats() TO authenticated;
