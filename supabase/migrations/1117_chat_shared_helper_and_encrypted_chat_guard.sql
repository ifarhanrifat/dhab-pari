-- Security review (Batch 4): post_community_chat_message (plain) and
-- post_encrypted_chat_message (encrypted) each carry their own,
-- byte-for-byte copy of the business away-reply/catalogue-card logic
-- -- exactly the kind of duplication that let the review's earlier
-- finding happen (a fix landing on one send path but not the other).
-- Pulled it into one shared, locked-down helper both call.
--
-- Also closes a real gap: nothing stopped a person (or a modified
-- client) from calling post_community_chat_message directly for a DM
-- whose other member HAS uploaded e2ee device keys -- the client only
-- ever chooses the plain path today when it decides to
-- (prepareEncryptedSend in gupshup falls back to plain only when some
-- member has never uploaded a key at all), but the server never
-- enforced that choice. A message sent this way would sit in an
-- otherwise end-to-end-encrypted thread as unencrypted plaintext.
-- Added chat_group_is_e2ee_capable() and used it to refuse a
-- person-authored message on the plain path once every member of a
-- dm/custom group actually has a device key on file -- the client is
-- expected to use post_encrypted_chat_message in that case, matching
-- what prepareEncryptedSend already decides client-side.
--
-- Also refuses p_kind IN ('card', 'poll') on post_community_chat_message
-- outright: no legitimate caller ever passes these (cards come only
-- from the away-reply helper's own direct INSERT, polls only from the
-- separate create_poll RPC) -- without this, a person could manufacture
-- a message that LOOKS automatic (rendered as a catalogue card) but
-- is actually theirs.
--
-- NOT done here: the same enforcement for post_encrypted_chat_message
-- accepting image/voice/file/location attachments whose bytes were
-- never actually encrypted client-side -- the server has no way to
-- verify ciphertext is real ciphertext rather than plaintext relabeled
-- as such; that's a client-trust gap inherent to E2EE, not something
-- a server-side check can close, so it's not attempted.

CREATE OR REPLACE FUNCTION chat_group_is_e2ee_capable(p_group_id uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT g.kind IN ('dm', 'custom')
    AND EXISTS (SELECT 1 FROM chat_group_members WHERE group_id = p_group_id)
    AND NOT EXISTS (
      SELECT 1 FROM chat_group_members m
      WHERE m.group_id = p_group_id
        AND NOT EXISTS (
          SELECT 1 FROM chat_e2e_public_keys k
          WHERE (m.portal_user_id IS NOT NULL AND k.portal_user_id = m.portal_user_id)
             OR (m.admin_user_id IS NOT NULL AND k.admin_user_id = m.admin_user_id)
        )
    )
  FROM chat_groups g WHERE g.id = p_group_id;
$$;
REVOKE ALL ON FUNCTION chat_group_is_e2ee_capable(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION chat_group_is_e2ee_capable(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION apply_business_away_reply(
  p_group_id uuid, p_tenant_id uuid, p_other_portal_user_id uuid,
  p_sender_portal_user_id uuid, p_sender_committee_admin_id uuid, p_link text
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_away_message text; v_away_shop_id uuid; v_away_shop_name text; v_last_sent timestamptz; v_away_id uuid;
BEGIN
  IF p_other_portal_user_id IS NULL THEN RETURN; END IF;

  SELECT bp.away_message, bp.shop_id, COALESCE(bp.display_name, s.name) INTO v_away_message, v_away_shop_id, v_away_shop_name
  FROM business_profiles bp
  JOIN shops s ON s.id = bp.shop_id
  WHERE s.portal_user_id = p_other_portal_user_id
    AND bp.away_message IS NOT NULL
    AND EXISTS (
      SELECT 1 FROM gupshup_business_subscriptions
      WHERE portal_user_id = p_other_portal_user_id AND status IN ('trialing', 'active', 'past_due')
    )
  LIMIT 1;
  IF v_away_message IS NULL THEN RETURN; END IF;

  SELECT last_sent_at INTO v_last_sent FROM business_away_reply_log WHERE group_id = p_group_id;
  IF v_last_sent IS NOT NULL AND v_last_sent > now() - interval '24 hours' THEN RETURN; END IF;

  INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, body, kind)
  VALUES (p_group_id, p_tenant_id, p_other_portal_user_id, v_away_message, 'text')
  RETURNING id INTO v_away_id;

  INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, body, kind, card_type, card_record_id)
  VALUES (p_group_id, p_tenant_id, p_other_portal_user_id, '📦 ' || v_away_shop_name, 'card', 'shop_catalogue', v_away_shop_id);

  INSERT INTO business_away_reply_log (group_id, last_sent_at) VALUES (p_group_id, now())
  ON CONFLICT (group_id) DO UPDATE SET last_sent_at = now();

  IF NOT chat_thread_muted_by(p_group_id, p_sender_portal_user_id, p_sender_committee_admin_id) THEN
    PERFORM notify_gupshup_push(p_tenant_id, p_sender_portal_user_id, p_sender_committee_admin_id,
      COALESCE(v_away_shop_name, 'Business'), left(v_away_message, 150), p_link);
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION apply_business_away_reply(uuid, uuid, uuid, uuid, uuid, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.post_community_chat_message(p_group_id uuid, p_body text, p_reply_to_message_id uuid DEFAULT NULL::uuid, p_kind character varying DEFAULT 'text'::character varying, p_attachment_path text DEFAULT NULL::text, p_attachment_duration_seconds integer DEFAULT NULL::integer, p_mentioned_portal_ids uuid[] DEFAULT NULL::uuid[], p_mentioned_admin_ids uuid[] DEFAULT NULL::uuid[], p_forwarded boolean DEFAULT false, p_attachment_file_name text DEFAULT NULL::text, p_attachment_file_size_bytes bigint DEFAULT NULL::bigint, p_is_broadcast boolean DEFAULT false)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  IF p_kind NOT IN ('text', 'image', 'voice', 'file', 'location', 'poll', 'card') THEN
    RAISE EXCEPTION 'unknown message kind';
  END IF;
  IF p_kind IN ('poll', 'card') THEN
    RAISE EXCEPTION 'this message type cannot be sent directly' USING ERRCODE = 'P0001';
  END IF;
  IF chat_group_is_e2ee_capable(p_group_id) THEN
    RAISE EXCEPTION 'this chat is end-to-end encrypted -- send your message through the encrypted path' USING ERRCODE = 'P0001';
  END IF;
  IF p_kind IN ('text', 'location', 'poll', 'card') AND (char_length(v_body) < 1 OR char_length(v_body) > 2000) THEN
    RAISE EXCEPTION 'message must be 1-2000 characters';
  END IF;
  IF p_kind NOT IN ('text', 'location', 'poll', 'card') AND char_length(v_body) > 2000 THEN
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
    WHEN 'poll' THEN '📊 ' || left(v_body, 100)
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

  IF v_group.kind = 'dm' THEN
    PERFORM apply_business_away_reply(p_group_id, v_group.tenant_id, v_other.portal_user_id, v_portal_user_id, v_committee_admin_id, v_link);
  END IF;

  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.post_encrypted_chat_message(p_group_id uuid, p_body_ciphertext text, p_body_iv text, p_recipient_keys jsonb, p_reply_to_message_id uuid DEFAULT NULL::uuid, p_kind character varying DEFAULT 'text'::character varying, p_attachment_path text DEFAULT NULL::text, p_attachment_iv text DEFAULT NULL::text, p_attachment_duration_seconds integer DEFAULT NULL::integer, p_attachment_file_name_ciphertext text DEFAULT NULL::text, p_attachment_file_name_iv text DEFAULT NULL::text, p_attachment_file_size_bytes bigint DEFAULT NULL::bigint, p_mentioned_portal_ids uuid[] DEFAULT NULL::uuid[], p_mentioned_admin_ids uuid[] DEFAULT NULL::uuid[], p_forwarded boolean DEFAULT false, p_is_broadcast boolean DEFAULT false)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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

  IF v_group.kind = 'dm' THEN
    PERFORM apply_business_away_reply(p_group_id, v_group.tenant_id, v_other.portal_user_id, v_portal_user_id, v_committee_admin_id, v_link);
  END IF;

  RETURN v_id;
END;
$function$;
