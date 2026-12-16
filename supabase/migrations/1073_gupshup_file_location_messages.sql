-- Document and location sharing, matching WhatsApp's "Document"/"Location"
-- attach options -- GupShup only had photo + voice note before this.

ALTER TABLE chat_messages ADD COLUMN IF NOT EXISTS attachment_file_name text;
ALTER TABLE chat_messages ADD COLUMN IF NOT EXISTS attachment_file_size_bytes bigint;

ALTER TABLE chat_messages DROP CONSTRAINT chat_messages_kind_check;
ALTER TABLE chat_messages ADD CONSTRAINT chat_messages_kind_check
  CHECK (kind IN ('text', 'image', 'voice', 'call', 'file', 'location'));

ALTER TABLE chat_messages DROP CONSTRAINT chat_messages_body_check;
ALTER TABLE chat_messages ADD CONSTRAINT chat_messages_body_check CHECK (
  (kind IN ('text', 'call', 'location') AND char_length(trim(body)) BETWEEN 1 AND 2000) OR
  (kind IN ('image', 'voice', 'file') AND char_length(trim(body)) BETWEEN 0 AND 2000)
);

CREATE OR REPLACE FUNCTION post_community_chat_message(
  p_group_id uuid, p_body text, p_reply_to_message_id uuid DEFAULT NULL,
  p_kind varchar DEFAULT 'text', p_attachment_path text DEFAULT NULL, p_attachment_duration_seconds int DEFAULT NULL,
  p_mentioned_portal_ids uuid[] DEFAULT NULL, p_mentioned_admin_ids uuid[] DEFAULT NULL,
  p_forwarded boolean DEFAULT false,
  p_attachment_file_name text DEFAULT NULL, p_attachment_file_size_bytes bigint DEFAULT NULL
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
  v_other record;
BEGIN
  SELECT * INTO v_group FROM chat_groups WHERE chat_groups.id = p_group_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'chat group not found';
  END IF;
  IF v_group.tenant_id IS DISTINCT FROM COALESCE(my_tenant_id(), request_tenant_id()) THEN
    RAISE EXCEPTION 'not authorized for this tenant';
  END IF;
  IF p_kind NOT IN ('text', 'image', 'voice', 'file', 'location') THEN
    RAISE EXCEPTION 'unknown message kind';
  END IF;
  IF p_kind IN ('text', 'location') AND (char_length(v_body) < 1 OR char_length(v_body) > 2000) THEN
    RAISE EXCEPTION 'message must be 1-2000 characters';
  END IF;
  IF p_kind NOT IN ('text', 'location') AND char_length(v_body) > 2000 THEN
    RAISE EXCEPTION 'caption too long';
  END IF;
  IF p_kind IN ('image', 'voice', 'file') AND p_attachment_path IS NULL THEN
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
    INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds, forwarded, attachment_file_name, attachment_file_size_bytes)
    VALUES (p_group_id, v_group.tenant_id, v_portal_user_id, v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds, p_forwarded, p_attachment_file_name, p_attachment_file_size_bytes)
    RETURNING id INTO v_id;
  ELSIF v_group.kind = 'committee' THEN
    v_committee_admin_id := current_committee_admin_id();
    IF v_committee_admin_id IS NULL THEN
      RAISE EXCEPTION 'committee access required to post in the committee chat';
    END IF;
    IF EXISTS (SELECT 1 FROM chat_group_mutes WHERE group_id = p_group_id AND muted_admin_user_id = v_committee_admin_id) THEN
      RAISE EXCEPTION 'you have been muted in this chat';
    END IF;
    INSERT INTO chat_messages (group_id, tenant_id, sender_admin_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds, forwarded, attachment_file_name, attachment_file_size_bytes)
    VALUES (p_group_id, v_group.tenant_id, v_committee_admin_id, v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds, p_forwarded, p_attachment_file_name, p_attachment_file_size_bytes)
    RETURNING id INTO v_id;
  ELSIF v_group.kind IN ('dm', 'custom') THEN
    IF NOT chat_dm_member(p_group_id) THEN
      RAISE EXCEPTION 'not a member of this chat';
    END IF;
    IF v_group.kind = 'custom' AND v_group.admin_only_posting AND NOT chat_group_admin(p_group_id) THEN
      RAISE EXCEPTION 'only group admins can send messages in this group';
    END IF;
    v_committee_admin_id := current_committee_admin_id();
    IF v_group.kind = 'dm' THEN
      SELECT portal_user_id, admin_user_id INTO v_other FROM chat_group_members
      WHERE group_id = p_group_id
        AND NOT ((portal_user_id IS NOT NULL AND portal_user_id = v_portal_user_id) OR (admin_user_id IS NOT NULL AND admin_user_id = v_committee_admin_id));
      IF FOUND AND chat_person_has_blocked(v_other.portal_user_id, v_other.admin_user_id, v_portal_user_id, v_committee_admin_id) THEN
        RAISE EXCEPTION 'you can no longer message this person';
      END IF;
    END IF;
    INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, sender_admin_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds, forwarded, attachment_file_name, attachment_file_size_bytes)
    VALUES (
      p_group_id, v_group.tenant_id,
      CASE WHEN v_portal_user_id IS NOT NULL THEN v_portal_user_id END,
      CASE WHEN v_portal_user_id IS NULL THEN v_committee_admin_id END,
      v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds, p_forwarded, p_attachment_file_name, p_attachment_file_size_bytes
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
    WHEN 'file' THEN '📄 ' || COALESCE(p_attachment_file_name, 'Document')
    WHEN 'location' THEN '📍 Location'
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

REVOKE ALL ON FUNCTION post_community_chat_message(uuid, text, uuid, varchar, text, int, uuid[], uuid[], boolean, text, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION post_community_chat_message(uuid, text, uuid, varchar, text, int, uuid[], uuid[], boolean, text, bigint) TO authenticated;

-- The old 9-arg overload is now shadowed by the 11-arg one above for any
-- call that passes all args positionally, but PostgREST/supabase-js always
-- calls by named parameter, so drop it outright rather than leave a second
-- overload around to accidentally resolve to.
DROP FUNCTION IF EXISTS post_community_chat_message(uuid, text, uuid, varchar, text, int, uuid[], uuid[], boolean);

-- get_chat_messages gains the file metadata columns.
DROP FUNCTION IF EXISTS get_chat_messages(uuid, int);
CREATE OR REPLACE FUNCTION get_chat_messages(p_group_id uuid, p_limit int DEFAULT 200)
RETURNS TABLE (
  id uuid, body text, created_at timestamptz, sender_portal_user_id uuid, sender_admin_user_id uuid, sender_name varchar,
  is_deleted boolean, reactions jsonb, kind varchar, attachment_path text, attachment_duration_seconds int,
  reply_to_message_id uuid, reply_to_body text, reply_to_sender_name varchar, seen boolean, mentions jsonb,
  sender_avatar_url text, reply_to_sender_avatar_url text, forwarded boolean, edited boolean,
  attachment_file_name text, attachment_file_size_bytes bigint
) AS $$
DECLARE
  v_group chat_groups;
  v_my_portal_id uuid := current_portal_user_id();
  v_my_committee_id uuid := current_committee_admin_id();
  v_cleared_at timestamptz;
BEGIN
  SELECT * INTO v_group FROM chat_groups WHERE chat_groups.id = p_group_id;
  IF NOT FOUND OR v_group.tenant_id IS DISTINCT FROM my_tenant_id() THEN
    RAISE EXCEPTION 'chat group not found';
  END IF;
  IF v_group.kind = 'general' AND v_my_portal_id IS NULL THEN
    RAISE EXCEPTION 'portal login required';
  ELSIF v_group.kind = 'committee' AND v_my_committee_id IS NULL THEN
    RAISE EXCEPTION 'committee access required';
  ELSIF v_group.kind IN ('dm', 'custom') AND NOT chat_dm_member(p_group_id) THEN
    RAISE EXCEPTION 'not a member of this chat';
  END IF;

  SELECT cleared_at INTO v_cleared_at FROM chat_thread_clears
  WHERE group_id = p_group_id AND (portal_user_id = v_my_portal_id OR admin_user_id = v_my_committee_id);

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
        SELECT jsonb_agg(jsonb_build_object(
          'id', COALESCE(mn.mentioned_portal_user_id, mn.mentioned_admin_user_id),
          'name', resolve_chat_sender_name(mn.mentioned_portal_user_id, mn.mentioned_admin_user_id),
          'avatar_url', resolve_chat_sender_avatar(mn.mentioned_portal_user_id, mn.mentioned_admin_user_id)
        ))
        FROM chat_mentions mn WHERE mn.message_id = cm.id
      ), '[]'::jsonb),
      resolve_chat_sender_avatar(cm.sender_portal_user_id, cm.sender_admin_user_id),
      resolve_chat_sender_avatar(rt.sender_portal_user_id, rt.sender_admin_user_id),
      cm.forwarded,
      cm.edited_at IS NOT NULL,
      cm.attachment_file_name, cm.attachment_file_size_bytes
    FROM chat_messages cm
    LEFT JOIN chat_messages rt ON rt.id = cm.reply_to_message_id
    WHERE cm.group_id = p_group_id AND (v_cleared_at IS NULL OR cm.created_at > v_cleared_at)
    ORDER BY cm.created_at ASC LIMIT p_limit;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION get_chat_messages(uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION get_chat_messages(uuid, int) TO authenticated;
