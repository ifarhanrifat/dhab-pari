-- Wires business_profiles.away_message up to an actual auto-reply --
-- until now it was stored but never read anywhere. Same precedent as
-- call-log/poll/card/appeal messages: this is plaintext, injected
-- directly into chat_messages, since it's a routine business reply,
-- not sensitive content.
--
-- Throttled to once per 24h per DM thread (business_away_reply_log) so
-- an active back-and-forth conversation doesn't get the away message
-- re-injected on every single message. Requires the owner's Business
-- subscription to still be active at send time -- checked directly
-- against gupshup_business_subscriptions by the OTHER party's id, not
-- gupshup_business_plan_active() (which is scoped to the CALLER's own
-- identity, wrong direction here).

CREATE TABLE business_away_reply_log (
  group_id uuid PRIMARY KEY REFERENCES chat_groups(id) ON DELETE CASCADE,
  last_sent_at timestamptz NOT NULL
);

REVOKE ALL ON business_away_reply_log FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION post_community_chat_message(p_group_id uuid, p_body text, p_reply_to_message_id uuid DEFAULT NULL::uuid, p_kind character varying DEFAULT 'text'::character varying, p_attachment_path text DEFAULT NULL::text, p_attachment_duration_seconds integer DEFAULT NULL::integer, p_mentioned_portal_ids uuid[] DEFAULT NULL::uuid[], p_mentioned_admin_ids uuid[] DEFAULT NULL::uuid[], p_forwarded boolean DEFAULT false, p_attachment_file_name text DEFAULT NULL::text, p_attachment_file_size_bytes bigint DEFAULT NULL::bigint, p_is_broadcast boolean DEFAULT false)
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

  -- Business away-message auto-reply: once per 24h per DM thread, only
  -- while the recipient's own Business subscription is still active.
  IF v_group.kind = 'dm' AND v_other.portal_user_id IS NOT NULL THEN
    DECLARE
      v_away_message text;
      v_last_sent timestamptz;
      v_away_id uuid;
    BEGIN
      SELECT bp.away_message INTO v_away_message
      FROM business_profiles bp
      JOIN shops s ON s.id = bp.shop_id
      WHERE s.portal_user_id = v_other.portal_user_id
        AND bp.away_message IS NOT NULL
        AND EXISTS (
          SELECT 1 FROM gupshup_business_subscriptions
          WHERE portal_user_id = v_other.portal_user_id AND status IN ('trialing', 'active', 'past_due')
        )
      LIMIT 1;

      IF v_away_message IS NOT NULL THEN
        SELECT last_sent_at INTO v_last_sent FROM business_away_reply_log WHERE group_id = p_group_id;
        IF v_last_sent IS NULL OR v_last_sent <= now() - interval '24 hours' THEN
          INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, body, kind)
          VALUES (p_group_id, v_group.tenant_id, v_other.portal_user_id, v_away_message, 'text')
          RETURNING id INTO v_away_id;

          INSERT INTO business_away_reply_log (group_id, last_sent_at) VALUES (p_group_id, now())
          ON CONFLICT (group_id) DO UPDATE SET last_sent_at = now();

          IF NOT chat_thread_muted_by(p_group_id, v_portal_user_id, v_committee_admin_id) THEN
            PERFORM notify_gupshup_push(v_group.tenant_id, v_portal_user_id, v_committee_admin_id,
              COALESCE(resolve_chat_sender_name(v_other.portal_user_id, NULL), 'Business'), left(v_away_message, 150), v_link);
          END IF;
        END IF;
      END IF;
    END;
  END IF;

  RETURN v_id;
END;
$function$;
