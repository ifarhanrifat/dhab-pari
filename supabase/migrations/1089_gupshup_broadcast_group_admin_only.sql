-- Restricts broadcast to portal/committee accounts who are a group
-- admin of at least one custom group -- not every portal account, and
-- not gated on the (removed) village-wide committee concept either.
-- Mirrors chat_group_admin(p_group_id)'s exact shape, just without a
-- specific group to check against.

CREATE OR REPLACE FUNCTION is_any_group_admin() RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_group_members m
    JOIN chat_groups g ON g.id = m.group_id
    WHERE g.kind = 'custom' AND m.is_admin = true AND (
      m.portal_user_id = current_portal_user_id() OR m.admin_user_id = current_committee_admin_id()
    )
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION is_any_group_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION is_any_group_admin() TO authenticated;

CREATE OR REPLACE FUNCTION post_encrypted_chat_message(
  p_group_id uuid, p_body_ciphertext text, p_body_iv text, p_recipient_keys jsonb,
  p_reply_to_message_id uuid DEFAULT NULL, p_kind varchar DEFAULT 'text',
  p_attachment_path text DEFAULT NULL, p_attachment_iv text DEFAULT NULL, p_attachment_duration_seconds int DEFAULT NULL,
  p_attachment_file_name_ciphertext text DEFAULT NULL, p_attachment_file_name_iv text DEFAULT NULL,
  p_attachment_file_size_bytes bigint DEFAULT NULL,
  p_mentioned_portal_ids uuid[] DEFAULT NULL, p_mentioned_admin_ids uuid[] DEFAULT NULL,
  p_forwarded boolean DEFAULT false,
  p_is_broadcast boolean DEFAULT false
) RETURNS uuid AS $$
DECLARE
  v_group chat_groups;
  v_portal_user_id uuid := current_portal_user_id();
  v_committee_admin_id uuid := current_committee_admin_id();
  v_reply chat_messages;
  v_id uuid;
  v_sender_name varchar;
  v_mention_portal_id uuid;
  v_mention_admin_id uuid;
  v_mention_admin admin_users;
  v_link text;
  v_preview text;
  v_recipient record;
  v_key jsonb;
  v_other record;
BEGIN
  SELECT * INTO v_group FROM chat_groups WHERE chat_groups.id = p_group_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'chat group not found'; END IF;
  IF v_group.tenant_id IS DISTINCT FROM my_tenant_id() THEN RAISE EXCEPTION 'not authorized for this tenant'; END IF;
  IF v_group.kind NOT IN ('dm', 'custom') THEN RAISE EXCEPTION 'encrypted messages are only supported in direct and group chats'; END IF;
  IF p_kind NOT IN ('text', 'image', 'voice', 'file', 'location') THEN RAISE EXCEPTION 'unknown message kind'; END IF;
  IF char_length(COALESCE(p_body_ciphertext, '')) < 1 THEN RAISE EXCEPTION 'message body required'; END IF;
  IF char_length(COALESCE(p_body_iv, '')) < 1 THEN RAISE EXCEPTION 'missing encryption nonce'; END IF;
  IF jsonb_typeof(p_recipient_keys) IS DISTINCT FROM 'array' OR jsonb_array_length(p_recipient_keys) < 1 THEN
    RAISE EXCEPTION 'at least one wrapped recipient key is required';
  END IF;
  IF p_kind IN ('image', 'voice', 'file') AND (p_attachment_path IS NULL OR p_attachment_iv IS NULL) THEN
    RAISE EXCEPTION 'attachment required';
  END IF;
  IF p_attachment_path IS NOT NULL AND p_attachment_path NOT LIKE (p_group_id::text || '/%') THEN
    RAISE EXCEPTION 'attachment path must belong to this group';
  END IF;
  IF p_is_broadcast AND NOT is_any_group_admin() THEN RAISE EXCEPTION 'only a group admin can send a broadcast'; END IF;

  IF NOT chat_dm_member(p_group_id) THEN RAISE EXCEPTION 'not a member of this chat'; END IF;
  IF v_group.kind = 'custom' AND v_group.admin_only_posting AND NOT chat_group_admin(p_group_id) THEN
    RAISE EXCEPTION 'only group admins can send messages in this group';
  END IF;
  IF v_group.kind = 'dm' THEN
    SELECT portal_user_id, admin_user_id INTO v_other FROM chat_group_members
    WHERE group_id = p_group_id
      AND NOT ((portal_user_id IS NOT NULL AND portal_user_id = v_portal_user_id) OR (admin_user_id IS NOT NULL AND admin_user_id = v_committee_admin_id));
    IF FOUND AND chat_person_has_blocked(v_other.portal_user_id, v_other.admin_user_id, v_portal_user_id, v_committee_admin_id) THEN
      RAISE EXCEPTION 'you can no longer message this person';
    END IF;
  END IF;
  IF p_reply_to_message_id IS NOT NULL THEN
    SELECT * INTO v_reply FROM chat_messages WHERE chat_messages.id = p_reply_to_message_id AND group_id = p_group_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'original message not found in this chat'; END IF;
  END IF;

  INSERT INTO chat_messages (
    group_id, tenant_id, sender_portal_user_id, sender_admin_user_id, body, body_iv, encrypted,
    reply_to_message_id, kind, attachment_path, attachment_iv, attachment_duration_seconds,
    attachment_file_name, attachment_file_name_iv, attachment_file_size_bytes, forwarded, is_broadcast
  ) VALUES (
    p_group_id, v_group.tenant_id,
    CASE WHEN v_portal_user_id IS NOT NULL THEN v_portal_user_id END,
    CASE WHEN v_portal_user_id IS NULL THEN v_committee_admin_id END,
    p_body_ciphertext, p_body_iv, true,
    p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_iv, p_attachment_duration_seconds,
    p_attachment_file_name_ciphertext, p_attachment_file_name_iv, p_attachment_file_size_bytes, p_forwarded, p_is_broadcast
  )
  RETURNING id INTO v_id;

  FOR v_key IN SELECT * FROM jsonb_array_elements(p_recipient_keys) LOOP
    INSERT INTO chat_message_keys (message_id, recipient_portal_user_id, recipient_admin_user_id, recipient_device_id, wrapped_key, wrap_iv, sender_public_key_jwk)
    VALUES (
      v_id,
      NULLIF(v_key->>'recipient_portal_user_id', '')::uuid,
      NULLIF(v_key->>'recipient_admin_user_id', '')::uuid,
      NULLIF(v_key->>'recipient_device_id', '')::uuid,
      v_key->>'wrapped_key', v_key->>'wrap_iv', v_key->'sender_public_key_jwk'
    );
  END LOOP;

  v_sender_name := resolve_chat_sender_name(v_portal_user_id, v_committee_admin_id);

  IF p_mentioned_portal_ids IS NOT NULL THEN
    FOREACH v_mention_portal_id IN ARRAY p_mentioned_portal_ids LOOP
      IF v_mention_portal_id IS NULL THEN CONTINUE; END IF;
      INSERT INTO chat_mentions (message_id, mentioned_portal_user_id) VALUES (v_id, v_mention_portal_id);
      INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
      SELECT v_mention_portal_id, 'chat_mention', COALESCE(v_sender_name, 'Someone') || ' mentioned you', 'Tap to view the message',
        CASE v_group.kind WHEN 'dm' THEN '/chats/dm/' || p_group_id::text ELSE '/chats/groups/' || p_group_id::text END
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
          VALUES (v_mention_admin.linked_portal_user_id, 'chat_mention', COALESCE(v_sender_name, 'Someone') || ' mentioned you', 'Tap to view the message',
            CASE v_group.kind WHEN 'dm' THEN '/chats/dm/' || p_group_id::text ELSE '/chats/groups/' || p_group_id::text END);
        ELSIF v_mention_admin.auth_user_id IS NOT NULL THEN
          INSERT INTO notifications (recipient_id, event_type, title, body, link)
          VALUES (v_mention_admin.id, 'chat_mention', COALESCE(v_sender_name, 'Someone') || ' mentioned you', 'Tap to view the message',
            CASE v_group.kind WHEN 'dm' THEN '/admin/chats/dm/' || p_group_id::text ELSE '/admin/chats/groups/' || p_group_id::text END);
        END IF;
      END IF;
    END LOOP;
  END IF;

  v_link := CASE v_group.kind WHEN 'dm' THEN '/chats/dm/' || p_group_id::text ELSE '/chats/groups/' || p_group_id::text END;
  v_preview := CASE p_kind
    WHEN 'image' THEN '📷 Photo'
    WHEN 'voice' THEN '🎤 Voice message'
    WHEN 'file' THEN '📄 Document'
    WHEN 'location' THEN '📍 Location'
    ELSE 'New message'
  END;

  FOR v_recipient IN
    SELECT portal_user_id, admin_user_id FROM chat_group_members WHERE group_id = p_group_id
      AND NOT ((portal_user_id IS NOT NULL AND portal_user_id = v_portal_user_id) OR (admin_user_id IS NOT NULL AND admin_user_id = v_committee_admin_id))
  LOOP
    IF NOT chat_thread_muted_by(p_group_id, v_recipient.portal_user_id, v_recipient.admin_user_id) THEN
      PERFORM notify_gupshup_push(v_group.tenant_id, v_recipient.portal_user_id, v_recipient.admin_user_id, COALESCE(v_sender_name, 'Someone'), v_preview, v_link);
    END IF;
  END LOOP;

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION post_community_chat_message(
  p_group_id uuid, p_body text, p_reply_to_message_id uuid DEFAULT NULL,
  p_kind varchar DEFAULT 'text', p_attachment_path text DEFAULT NULL, p_attachment_duration_seconds int DEFAULT NULL,
  p_mentioned_portal_ids uuid[] DEFAULT NULL, p_mentioned_admin_ids uuid[] DEFAULT NULL,
  p_forwarded boolean DEFAULT false,
  p_attachment_file_name text DEFAULT NULL, p_attachment_file_size_bytes bigint DEFAULT NULL,
  p_is_broadcast boolean DEFAULT false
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
  IF p_is_broadcast AND NOT is_any_group_admin() THEN RAISE EXCEPTION 'only a group admin can send a broadcast'; END IF;

  IF v_group.kind = 'general' THEN
    IF v_portal_user_id IS NULL THEN
      RAISE EXCEPTION 'portal login required to post in the general chat';
    END IF;
    IF EXISTS (SELECT 1 FROM chat_group_mutes WHERE group_id = p_group_id AND muted_portal_user_id = v_portal_user_id) THEN
      RAISE EXCEPTION 'you have been muted in this chat';
    END IF;
    INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds, forwarded, attachment_file_name, attachment_file_size_bytes, is_broadcast)
    VALUES (p_group_id, v_group.tenant_id, v_portal_user_id, v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds, p_forwarded, p_attachment_file_name, p_attachment_file_size_bytes, p_is_broadcast)
    RETURNING id INTO v_id;
  ELSIF v_group.kind = 'committee' THEN
    v_committee_admin_id := current_committee_admin_id();
    IF v_committee_admin_id IS NULL THEN
      RAISE EXCEPTION 'committee access required to post in the committee chat';
    END IF;
    IF EXISTS (SELECT 1 FROM chat_group_mutes WHERE group_id = p_group_id AND muted_admin_user_id = v_committee_admin_id) THEN
      RAISE EXCEPTION 'you have been muted in this chat';
    END IF;
    INSERT INTO chat_messages (group_id, tenant_id, sender_admin_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds, forwarded, attachment_file_name, attachment_file_size_bytes, is_broadcast)
    VALUES (p_group_id, v_group.tenant_id, v_committee_admin_id, v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds, p_forwarded, p_attachment_file_name, p_attachment_file_size_bytes, p_is_broadcast)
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
    INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, sender_admin_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds, forwarded, attachment_file_name, attachment_file_size_bytes, is_broadcast)
    VALUES (
      p_group_id, v_group.tenant_id,
      CASE WHEN v_portal_user_id IS NOT NULL THEN v_portal_user_id END,
      CASE WHEN v_portal_user_id IS NULL THEN v_committee_admin_id END,
      v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds, p_forwarded, p_attachment_file_name, p_attachment_file_size_bytes, p_is_broadcast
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
