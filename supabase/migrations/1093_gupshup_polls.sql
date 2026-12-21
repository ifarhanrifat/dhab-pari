-- GupShup polls. A poll is a chat_messages row like any other (kind =
-- 'poll', body = the question) so it rides the exact same send path,
-- routing, mentions-free notification fan-out, and chat-list preview
-- machinery that every other message kind already uses -- no duplicated
-- per-group-kind logic needed. post_community_chat_message's signature
-- is unchanged (only its body gains 'poll' in four places), so this is
-- a genuine CREATE OR REPLACE, not the add-a-param trap from migration
-- 1086/1087 that left duplicate overloads behind.
--
-- Poll content (question + option text) is always stored unencrypted,
-- even in an E2EE-capable dm/custom chat -- the same precedent already
-- set by call-log messages (log_call_message, migration 1072, inserts
-- plaintext 'call' bodies into encrypted DM threads). Polls are
-- overwhelmingly a group/village feature; accepting this for the rare
-- DM poll avoids building a second, encrypted poll-content path for a
-- case that barely occurs.

ALTER TABLE chat_messages DROP CONSTRAINT chat_messages_kind_check;
ALTER TABLE chat_messages ADD CONSTRAINT chat_messages_kind_check
  CHECK (kind::text = ANY (ARRAY['text', 'image', 'voice', 'call', 'file', 'location', 'poll']::text[]));

ALTER TABLE chat_messages DROP CONSTRAINT chat_messages_body_check;
ALTER TABLE chat_messages ADD CONSTRAINT chat_messages_body_check
  CHECK (
    (encrypted AND char_length(body) >= 1 AND char_length(body) <= 20000)
    OR (NOT encrypted AND kind::text = ANY (ARRAY['text', 'call', 'location', 'poll']::text[]) AND char_length(trim(body)) >= 1 AND char_length(trim(body)) <= 2000)
    OR (NOT encrypted AND kind::text = ANY (ARRAY['image', 'voice', 'file']::text[]) AND char_length(trim(body)) >= 0 AND char_length(trim(body)) <= 2000)
  );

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
  IF p_kind NOT IN ('text', 'image', 'voice', 'file', 'location', 'poll') THEN
    RAISE EXCEPTION 'unknown message kind';
  END IF;
  IF p_kind IN ('text', 'location', 'poll') AND (char_length(v_body) < 1 OR char_length(v_body) > 2000) THEN
    RAISE EXCEPTION 'message must be 1-2000 characters';
  END IF;
  IF p_kind NOT IN ('text', 'location', 'poll') AND char_length(v_body) > 2000 THEN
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

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE TABLE chat_polls (
  message_id uuid PRIMARY KEY REFERENCES chat_messages(id) ON DELETE CASCADE,
  allow_multiple boolean NOT NULL DEFAULT false,
  closed_at timestamptz
);

CREATE TABLE chat_poll_options (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  message_id uuid NOT NULL REFERENCES chat_polls(message_id) ON DELETE CASCADE,
  position int NOT NULL,
  option_text varchar NOT NULL CHECK (char_length(option_text) BETWEEN 1 AND 200)
);

CREATE TABLE chat_poll_votes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  option_id uuid NOT NULL REFERENCES chat_poll_options(id) ON DELETE CASCADE,
  portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((portal_user_id IS NOT NULL) <> (admin_user_id IS NOT NULL))
);
CREATE UNIQUE INDEX chat_poll_votes_portal_uniq ON chat_poll_votes (option_id, portal_user_id) WHERE portal_user_id IS NOT NULL;
CREATE UNIQUE INDEX chat_poll_votes_admin_uniq ON chat_poll_votes (option_id, admin_user_id) WHERE admin_user_id IS NOT NULL;

ALTER TABLE chat_polls ENABLE ROW LEVEL SECURITY;
ALTER TABLE chat_poll_options ENABLE ROW LEVEL SECURITY;
ALTER TABLE chat_poll_votes ENABLE ROW LEVEL SECURITY;

-- Visibility mirrors chat_messages_read exactly: if you can see the
-- message, you can see its poll structure and (for tallying) the vote
-- rows. No write policies -- every write goes through the RPCs below.
CREATE POLICY chat_polls_read ON chat_polls FOR SELECT USING (
  EXISTS (SELECT 1 FROM chat_messages m WHERE m.id = message_id AND m.tenant_id = my_tenant_id() AND chat_group_visible_to_me(m.group_id))
);
CREATE POLICY chat_poll_options_read ON chat_poll_options FOR SELECT USING (
  EXISTS (SELECT 1 FROM chat_messages m WHERE m.id = message_id AND m.tenant_id = my_tenant_id() AND chat_group_visible_to_me(m.group_id))
);
CREATE POLICY chat_poll_votes_read ON chat_poll_votes FOR SELECT USING (
  EXISTS (
    SELECT 1 FROM chat_poll_options o JOIN chat_messages m ON m.id = o.message_id
    WHERE o.id = option_id AND m.tenant_id = my_tenant_id() AND chat_group_visible_to_me(m.group_id)
  )
);

REVOKE ALL ON chat_polls, chat_poll_options, chat_poll_votes FROM PUBLIC, anon;
GRANT SELECT ON chat_polls, chat_poll_options, chat_poll_votes TO authenticated;

CREATE FUNCTION create_poll(p_group_id uuid, p_question varchar, p_options varchar[], p_allow_multiple boolean DEFAULT false) RETURNS uuid AS $$
DECLARE
  v_id uuid;
  v_option varchar;
  v_position int := 0;
  v_option_count int;
BEGIN
  IF p_options IS NULL THEN RAISE EXCEPTION 'a poll needs options'; END IF;
  v_option_count := array_length(p_options, 1);
  IF v_option_count IS NULL OR v_option_count < 2 OR v_option_count > 12 THEN
    RAISE EXCEPTION 'a poll needs between 2 and 12 options';
  END IF;
  FOREACH v_option IN ARRAY p_options LOOP
    IF char_length(trim(COALESCE(v_option, ''))) < 1 OR char_length(trim(v_option)) > 200 THEN
      RAISE EXCEPTION 'each poll option must be 1-200 characters';
    END IF;
  END LOOP;

  v_id := post_community_chat_message(p_group_id := p_group_id, p_body := p_question, p_kind := 'poll');

  INSERT INTO chat_polls (message_id, allow_multiple) VALUES (v_id, p_allow_multiple);
  FOREACH v_option IN ARRAY p_options LOOP
    INSERT INTO chat_poll_options (message_id, position, option_text) VALUES (v_id, v_position, trim(v_option));
    v_position := v_position + 1;
  END LOOP;

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE FUNCTION cast_poll_vote(p_option_id uuid) RETURNS void AS $$
DECLARE
  v_poll chat_polls;
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
BEGIN
  IF v_portal_id IS NULL AND v_admin_id IS NULL THEN RAISE EXCEPTION 'not authorized'; END IF;
  SELECT p.* INTO v_poll FROM chat_polls p JOIN chat_poll_options o ON o.message_id = p.message_id WHERE o.id = p_option_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'poll option not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM chat_messages m WHERE m.id = v_poll.message_id AND chat_group_visible_to_me(m.group_id)) THEN
    RAISE EXCEPTION 'not authorized for this poll';
  END IF;
  IF v_poll.closed_at IS NOT NULL THEN RAISE EXCEPTION 'this poll is closed'; END IF;

  IF NOT v_poll.allow_multiple THEN
    DELETE FROM chat_poll_votes WHERE option_id IN (SELECT id FROM chat_poll_options WHERE message_id = v_poll.message_id)
      AND ((v_portal_id IS NOT NULL AND portal_user_id = v_portal_id) OR (v_admin_id IS NOT NULL AND admin_user_id = v_admin_id));
  END IF;
  INSERT INTO chat_poll_votes (option_id, portal_user_id, admin_user_id) VALUES (p_option_id, v_portal_id, v_admin_id)
  ON CONFLICT DO NOTHING;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE FUNCTION retract_poll_vote(p_option_id uuid) RETURNS void AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
BEGIN
  DELETE FROM chat_poll_votes WHERE option_id = p_option_id
    AND ((v_portal_id IS NOT NULL AND portal_user_id = v_portal_id) OR (v_admin_id IS NOT NULL AND admin_user_id = v_admin_id));
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE FUNCTION close_poll(p_message_id uuid) RETURNS void AS $$
DECLARE
  v_msg chat_messages;
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
BEGIN
  SELECT * INTO v_msg FROM chat_messages WHERE id = p_message_id AND kind = 'poll';
  IF NOT FOUND THEN RAISE EXCEPTION 'poll not found'; END IF;
  IF NOT ((v_msg.sender_portal_user_id IS NOT NULL AND v_msg.sender_portal_user_id = v_portal_id) OR (v_msg.sender_admin_user_id IS NOT NULL AND v_msg.sender_admin_user_id = v_admin_id)) THEN
    RAISE EXCEPTION 'only the poll creator can close it';
  END IF;
  UPDATE chat_polls SET closed_at = now() WHERE message_id = p_message_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE FUNCTION get_poll_results(p_message_id uuid) RETURNS TABLE (
  option_id uuid, option_text varchar, "position" int, vote_count bigint, voted_by_me boolean
) AS $$
  SELECT o.id, o.option_text, o.position, COUNT(v.id),
    EXISTS (
      SELECT 1 FROM chat_poll_votes v2 WHERE v2.option_id = o.id
        AND ((v2.portal_user_id IS NOT NULL AND v2.portal_user_id = current_portal_user_id())
          OR (v2.admin_user_id IS NOT NULL AND v2.admin_user_id = current_committee_admin_id()))
    )
  FROM chat_poll_options o
  LEFT JOIN chat_poll_votes v ON v.option_id = o.id
  WHERE o.message_id = p_message_id
    AND EXISTS (SELECT 1 FROM chat_messages m WHERE m.id = p_message_id AND chat_group_visible_to_me(m.group_id))
  GROUP BY o.id, o.option_text, o.position
  ORDER BY o.position;
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION create_poll(uuid, varchar, varchar[], boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION cast_poll_vote(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION retract_poll_vote(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION close_poll(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION get_poll_results(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION create_poll(uuid, varchar, varchar[], boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION cast_poll_vote(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION retract_poll_vote(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION close_poll(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION get_poll_results(uuid) TO authenticated;
