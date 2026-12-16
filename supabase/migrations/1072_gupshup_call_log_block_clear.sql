-- Three independent features requested after comparing GupShup's chat
-- menu to WhatsApp's real one: (1) a call leaves zero trace in the chat
-- once it ends -- add a call-log chat_messages row, same bubble flow as
-- every other message kind; (2) block a person (one-directional: stops
-- them messaging/calling you, doesn't require removing the chat_group_
-- members row or touching history); (3) clear chat (hide history before
-- now for the viewer only, everyone else's copy is untouched).

-- 1. Call log -------------------------------------------------------

ALTER TABLE calls ADD COLUMN IF NOT EXISTS accepted_at timestamptz;

ALTER TABLE chat_messages DROP CONSTRAINT chat_messages_kind_check;
ALTER TABLE chat_messages ADD CONSTRAINT chat_messages_kind_check
  CHECK (kind IN ('text', 'image', 'voice', 'call'));

ALTER TABLE chat_messages DROP CONSTRAINT chat_messages_body_check;
ALTER TABLE chat_messages ADD CONSTRAINT chat_messages_body_check CHECK (
  (kind IN ('text', 'call') AND char_length(trim(body)) BETWEEN 1 AND 2000) OR
  (kind IN ('image', 'voice') AND char_length(trim(body)) BETWEEN 0 AND 2000)
);

-- Inserts a call-log chat_messages row attributed to the caller (same
-- side WhatsApp's own call bubbles are attributed to) so it flows
-- through get_chat_messages/ChatThread exactly like any other message,
-- no separate fetch/merge logic needed client-side.
CREATE OR REPLACE FUNCTION log_call_message(p_call calls, p_outcome varchar, p_duration_seconds int) RETURNS void AS $$
DECLARE
  v_body text;
BEGIN
  v_body := jsonb_build_object('call_kind', p_call.kind, 'outcome', p_outcome, 'duration_seconds', COALESCE(p_duration_seconds, 0))::text;
  INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, sender_admin_user_id, body, kind)
  VALUES (p_call.group_id, p_call.tenant_id, p_call.caller_portal_user_id, p_call.caller_admin_user_id, v_body, 'call');
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION accept_call(p_call_id uuid) RETURNS void AS $$
DECLARE
  v_call calls;
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
BEGIN
  SELECT * INTO v_call FROM calls WHERE id = p_call_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'call not found'; END IF;
  IF NOT ((v_call.callee_portal_user_id IS NOT NULL AND v_call.callee_portal_user_id = v_portal_id) OR (v_call.callee_admin_user_id IS NOT NULL AND v_call.callee_admin_user_id = v_admin_id)) THEN
    RAISE EXCEPTION 'only the callee can accept this call';
  END IF;
  IF v_call.status <> 'ringing' THEN RAISE EXCEPTION 'this call is no longer ringing'; END IF;
  UPDATE calls SET status = 'accepted', accepted_at = now() WHERE id = p_call_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION decline_call(p_call_id uuid) RETURNS void AS $$
DECLARE
  v_call calls;
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
BEGIN
  SELECT * INTO v_call FROM calls WHERE id = p_call_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'call not found'; END IF;
  IF NOT ((v_call.callee_portal_user_id IS NOT NULL AND v_call.callee_portal_user_id = v_portal_id) OR (v_call.callee_admin_user_id IS NOT NULL AND v_call.callee_admin_user_id = v_admin_id)) THEN
    RAISE EXCEPTION 'only the callee can decline this call';
  END IF;
  IF v_call.status <> 'ringing' THEN RAISE EXCEPTION 'this call is no longer ringing'; END IF;
  UPDATE calls SET status = 'declined', ended_at = now() WHERE id = p_call_id;
  PERFORM log_call_message(v_call, 'declined', 0);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION end_call(p_call_id uuid) RETURNS void AS $$
DECLARE
  v_call calls;
  v_outcome varchar;
  v_duration int;
BEGIN
  SELECT * INTO v_call FROM calls WHERE id = p_call_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'call not found'; END IF;
  IF NOT call_participant(p_call_id) THEN RAISE EXCEPTION 'not authorized'; END IF;
  IF v_call.status IN ('ended', 'declined', 'missed', 'failed') THEN RETURN; END IF;

  IF v_call.status = 'ringing' THEN
    v_outcome := 'missed';
    v_duration := 0;
  ELSE
    v_outcome := 'ended';
    v_duration := GREATEST(0, EXTRACT(EPOCH FROM (now() - v_call.accepted_at))::int);
  END IF;
  UPDATE calls SET status = v_outcome, ended_at = now() WHERE id = p_call_id;
  PERFORM log_call_message(v_call, v_outcome, v_duration);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION log_call_message(calls, varchar, int) FROM PUBLIC, anon;
-- No GRANT -- only called internally by accept/decline/end_call, never directly by a client.

-- 2. Block a person --------------------------------------------------

CREATE TABLE IF NOT EXISTS chat_blocks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  blocker_portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  blocker_admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  blocked_portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  blocked_admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((blocker_portal_user_id IS NOT NULL) <> (blocker_admin_user_id IS NOT NULL)),
  CHECK ((blocked_portal_user_id IS NOT NULL) <> (blocked_admin_user_id IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS chat_blocks_blocker_idx ON chat_blocks (blocker_portal_user_id, blocker_admin_user_id);

ALTER TABLE chat_blocks ENABLE ROW LEVEL SECURITY;

-- Only the blocker can see their own block rows -- the blocked party
-- never gets to directly query "who has blocked me" via this table; they
-- only ever learn it indirectly, the same way WhatsApp surfaces it (their
-- message/call attempt fails), via the SECURITY DEFINER helpers below.
CREATE POLICY chat_blocks_blocker_only ON chat_blocks FOR SELECT TO authenticated
  USING (blocker_portal_user_id = current_portal_user_id() OR blocker_admin_user_id = current_committee_admin_id());

REVOKE ALL ON chat_blocks FROM PUBLIC, anon;
GRANT SELECT ON chat_blocks TO authenticated;

CREATE OR REPLACE FUNCTION chat_person_blocked_by_me(p_target_portal_user_id uuid, p_target_admin_user_id uuid) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_blocks b WHERE
      (b.blocker_portal_user_id = current_portal_user_id() OR b.blocker_admin_user_id = current_committee_admin_id()) AND
      ((p_target_portal_user_id IS NOT NULL AND b.blocked_portal_user_id = p_target_portal_user_id) OR
       (p_target_admin_user_id IS NOT NULL AND b.blocked_admin_user_id = p_target_admin_user_id))
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

-- Generic (not tied to the calling session) -- "has p_actor blocked
-- p_target", used internally by post_community_chat_message/start_call
-- to check "has the recipient blocked the sender", which the sender has
-- no business reading directly via chat_blocks_blocker_only above.
CREATE OR REPLACE FUNCTION chat_person_has_blocked(p_actor_portal_user_id uuid, p_actor_admin_user_id uuid, p_target_portal_user_id uuid, p_target_admin_user_id uuid) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_blocks b WHERE
      ((p_actor_portal_user_id IS NOT NULL AND b.blocker_portal_user_id = p_actor_portal_user_id) OR
       (p_actor_admin_user_id IS NOT NULL AND b.blocker_admin_user_id = p_actor_admin_user_id)) AND
      ((p_target_portal_user_id IS NOT NULL AND b.blocked_portal_user_id = p_target_portal_user_id) OR
       (p_target_admin_user_id IS NOT NULL AND b.blocked_admin_user_id = p_target_admin_user_id))
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION block_chat_person(p_target_portal_user_id uuid, p_target_admin_user_id uuid) RETURNS void AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
  v_tenant_id uuid := my_tenant_id();
BEGIN
  IF (p_target_portal_user_id IS NOT NULL) = (p_target_admin_user_id IS NOT NULL) THEN
    RAISE EXCEPTION 'exactly one of portal/admin target must be set';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM chat_blocks WHERE
      (blocker_portal_user_id = v_portal_id OR blocker_admin_user_id = v_admin_id) AND
      ((p_target_portal_user_id IS NOT NULL AND blocked_portal_user_id = p_target_portal_user_id) OR
       (p_target_admin_user_id IS NOT NULL AND blocked_admin_user_id = p_target_admin_user_id))
  ) THEN
    INSERT INTO chat_blocks (tenant_id, blocker_portal_user_id, blocker_admin_user_id, blocked_portal_user_id, blocked_admin_user_id)
    VALUES (v_tenant_id, v_portal_id, v_admin_id, p_target_portal_user_id, p_target_admin_user_id);
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION unblock_chat_person(p_target_portal_user_id uuid, p_target_admin_user_id uuid) RETURNS void AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
BEGIN
  DELETE FROM chat_blocks WHERE
    (blocker_portal_user_id = v_portal_id OR blocker_admin_user_id = v_admin_id) AND
    ((p_target_portal_user_id IS NOT NULL AND blocked_portal_user_id = p_target_portal_user_id) OR
     (p_target_admin_user_id IS NOT NULL AND blocked_admin_user_id = p_target_admin_user_id));
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION chat_person_blocked_by_me(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION chat_person_has_blocked(uuid, uuid, uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION block_chat_person(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION unblock_chat_person(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION chat_person_blocked_by_me(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION block_chat_person(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION unblock_chat_person(uuid, uuid) TO authenticated;
-- chat_person_has_blocked is internal-only (called from other SECURITY
-- DEFINER functions), never granted directly to authenticated.

-- Enforce it where it actually matters: the recipient side of a DM post,
-- and starting a call. A custom (multi-member) group has no single
-- "the other person" so block only applies to real 1:1 DMs.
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
  v_other record;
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
    IF v_group.kind = 'dm' THEN
      SELECT portal_user_id, admin_user_id INTO v_other FROM chat_group_members
      WHERE group_id = p_group_id
        AND NOT ((portal_user_id IS NOT NULL AND portal_user_id = v_portal_user_id) OR (admin_user_id IS NOT NULL AND admin_user_id = v_committee_admin_id));
      IF FOUND AND chat_person_has_blocked(v_other.portal_user_id, v_other.admin_user_id, v_portal_user_id, v_committee_admin_id) THEN
        RAISE EXCEPTION 'you can no longer message this person';
      END IF;
    END IF;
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

CREATE OR REPLACE FUNCTION start_call(p_group_id uuid, p_kind varchar)
RETURNS uuid AS $$
DECLARE
  v_group chat_groups;
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
  v_callee record;
  v_caller_name varchar;
  v_id uuid;
BEGIN
  IF p_kind NOT IN ('voice', 'video') THEN
    RAISE EXCEPTION 'unknown call kind';
  END IF;
  SELECT * INTO v_group FROM chat_groups WHERE chat_groups.id = p_group_id;
  IF NOT FOUND OR v_group.kind <> 'dm' THEN
    RAISE EXCEPTION 'calls are only supported in a direct message chat';
  END IF;
  IF NOT chat_dm_member(p_group_id) THEN
    RAISE EXCEPTION 'not a member of this chat';
  END IF;

  SELECT portal_user_id, admin_user_id INTO v_callee
  FROM chat_group_members
  WHERE group_id = p_group_id
    AND NOT ((portal_user_id IS NOT NULL AND portal_user_id = v_portal_id) OR (admin_user_id IS NOT NULL AND admin_user_id = v_admin_id))
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'the other person in this chat could not be found';
  END IF;
  IF chat_person_has_blocked(v_callee.portal_user_id, v_callee.admin_user_id, v_portal_id, v_admin_id) THEN
    RAISE EXCEPTION 'you can no longer call this person';
  END IF;

  INSERT INTO calls (group_id, tenant_id, caller_portal_user_id, caller_admin_user_id, callee_portal_user_id, callee_admin_user_id, kind)
  VALUES (p_group_id, v_group.tenant_id, v_portal_id, v_admin_id, v_callee.portal_user_id, v_callee.admin_user_id, p_kind)
  RETURNING id INTO v_id;

  v_caller_name := resolve_chat_sender_name(v_portal_id, v_admin_id);
  PERFORM notify_gupshup_push(
    v_group.tenant_id, v_callee.portal_user_id, v_callee.admin_user_id,
    COALESCE(v_caller_name, 'Someone') || ' is calling you',
    CASE WHEN p_kind = 'video' THEN '📹 Video call' ELSE '📞 Voice call' END,
    '/chats/dm/' || p_group_id::text, 'call'
  );

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- 3. Clear chat -------------------------------------------------------

CREATE TABLE IF NOT EXISTS chat_thread_clears (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id uuid NOT NULL REFERENCES chat_groups(id) ON DELETE CASCADE,
  portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  cleared_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((portal_user_id IS NOT NULL) <> (admin_user_id IS NOT NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS chat_thread_clears_portal_uniq ON chat_thread_clears (group_id, portal_user_id) WHERE portal_user_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS chat_thread_clears_admin_uniq ON chat_thread_clears (group_id, admin_user_id) WHERE admin_user_id IS NOT NULL;

ALTER TABLE chat_thread_clears ENABLE ROW LEVEL SECURITY;

CREATE POLICY chat_thread_clears_self ON chat_thread_clears FOR ALL
  USING (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id())
  WITH CHECK (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id());

REVOKE ALL ON chat_thread_clears FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON chat_thread_clears TO authenticated;

-- Same UPDATE-then-insert-if-zero-rows pattern as mute/pin/archive --
-- two partial unique indexes (portal vs admin) can't both be targeted by
-- one ON CONFLICT clause.
CREATE OR REPLACE FUNCTION clear_chat_thread(p_group_id uuid) RETURNS void AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
  v_updated int;
BEGIN
  IF NOT chat_group_visible_to_me(p_group_id) THEN
    RAISE EXCEPTION 'not a member of this chat';
  END IF;
  UPDATE chat_thread_clears SET cleared_at = now()
  WHERE group_id = p_group_id AND (portal_user_id = v_portal_id OR admin_user_id = v_admin_id);
  GET DIAGNOSTICS v_updated = ROW_COUNT;
  IF v_updated = 0 THEN
    INSERT INTO chat_thread_clears (group_id, portal_user_id, admin_user_id) VALUES (p_group_id, v_portal_id, v_admin_id);
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION clear_chat_thread(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION clear_chat_thread(uuid) TO authenticated;

-- get_chat_messages gains the per-viewer clear-chat cutoff.
DROP FUNCTION IF EXISTS get_chat_messages(uuid, int);
CREATE OR REPLACE FUNCTION get_chat_messages(p_group_id uuid, p_limit int DEFAULT 200)
RETURNS TABLE (
  id uuid, body text, created_at timestamptz, sender_portal_user_id uuid, sender_admin_user_id uuid, sender_name varchar,
  is_deleted boolean, reactions jsonb, kind varchar, attachment_path text, attachment_duration_seconds int,
  reply_to_message_id uuid, reply_to_body text, reply_to_sender_name varchar, seen boolean, mentions jsonb,
  sender_avatar_url text, reply_to_sender_avatar_url text, forwarded boolean, edited boolean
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
      cm.edited_at IS NOT NULL
    FROM chat_messages cm
    LEFT JOIN chat_messages rt ON rt.id = cm.reply_to_message_id
    WHERE cm.group_id = p_group_id AND (v_cleared_at IS NULL OR cm.created_at > v_cleared_at)
    ORDER BY cm.created_at ASC LIMIT p_limit;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION get_chat_messages(uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION get_chat_messages(uuid, int) TO authenticated;
