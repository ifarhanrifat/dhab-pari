-- Migration 1058: User-created custom groups (GupShup), WhatsApp-style.
-- Extends chat_groups with a fourth kind='custom' instead of a parallel
-- schema -- reactions/replies/read-receipts/media/realtime/mentions all
-- keep working on day one, same reasoning as the dm kind added in 1056.
-- chat_group_members (built for dm) already has exactly the right shape
-- for a membership list; it only needed one new column to also carry
-- "who administers this group" (dm rows never use it -- defaults false).
--
-- Deliberate scope boundary: a custom group's admin controls membership
-- only (add/remove/promote/rename/delete-group). It does NOT get
-- message-moderation power (deleting others' messages, muting) -- that
-- stays the existing tenant-wide committee-admin-only mechanism
-- (mute_chat_member/delete_chat_message, gated on current_admin_role()).
-- Conflating "created a hobby group" with "has committee moderation
-- authority" would be a real privilege-escalation bug, not a feature.

ALTER TABLE chat_groups DROP CONSTRAINT IF EXISTS chat_groups_kind_check;
ALTER TABLE chat_groups ADD CONSTRAINT chat_groups_kind_check CHECK (kind IN ('general', 'committee', 'dm', 'custom'));
-- chat_groups_tenant_kind_singleton (1056) already only applies to
-- ('general','committee') -- many custom rows per tenant are already fine.

ALTER TABLE chat_group_members ADD COLUMN IF NOT EXISTS is_admin boolean NOT NULL DEFAULT false;

-- Extend the two visibility choke-points (1055, extended for dm in 1056)
-- to treat 'custom' exactly like 'dm' -- chat_dm_member() is already
-- generic ("is a row in chat_group_members for this group_id for me"),
-- despite its name; renaming it would touch 4 existing policies for zero
-- functional gain, so it stays as-is. chat_messages_read / chat_reactions_
-- read / chat_read_marks_group_visible / chat_mentions_read all route
-- through these two functions, so this cascades with no further policy
-- edits (confirmed from 1055's CREATE POLICY bodies).
CREATE OR REPLACE FUNCTION chat_group_visible_to_me(p_group_id uuid) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_groups g WHERE g.id = p_group_id AND (
      (g.kind = 'general' AND current_portal_user_id() IS NOT NULL) OR
      (g.kind = 'committee' AND current_committee_admin_id() IS NOT NULL) OR
      (g.kind IN ('dm', 'custom') AND chat_dm_member(g.id))
    )
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION chat_message_group_visible_to_me(p_message_id uuid) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_messages cm JOIN chat_groups g ON g.id = cm.group_id
    WHERE cm.id = p_message_id AND cm.tenant_id = my_tenant_id() AND (
      (g.kind = 'general' AND current_portal_user_id() IS NOT NULL) OR
      (g.kind = 'committee' AND current_committee_admin_id() IS NOT NULL) OR
      (g.kind IN ('dm', 'custom') AND chat_dm_member(g.id))
    )
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION chat_media_access_allowed(p_group_id text) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_groups g WHERE g.id::text = p_group_id AND g.tenant_id = my_tenant_id() AND (
      (g.kind = 'general' AND current_portal_user_id() IS NOT NULL) OR
      (g.kind = 'committee' AND current_committee_admin_id() IS NOT NULL) OR
      (g.kind IN ('dm', 'custom') AND chat_dm_member(g.id))
    )
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

DROP POLICY IF EXISTS chat_groups_read ON chat_groups;
CREATE POLICY chat_groups_read ON chat_groups FOR SELECT TO authenticated
  USING (
    tenant_id = COALESCE(my_tenant_id(), request_tenant_id())
    AND (
      (kind IN ('general', 'committee') AND (current_portal_user_id() IS NOT NULL OR current_admin_role() IS NOT NULL))
      OR (kind IN ('dm', 'custom') AND chat_dm_member(id))
    )
  );

-- search_chat_members (1052) gains a custom branch -- unlike general/
-- committee's whole-tenant candidate list, a custom group's @mention
-- candidates must be its actual members only.
CREATE OR REPLACE FUNCTION search_chat_members(p_group_id uuid, p_query varchar) RETURNS TABLE (id uuid, name varchar, is_portal boolean) AS $$
DECLARE v_group chat_groups;
BEGIN
  SELECT * INTO v_group FROM chat_groups WHERE chat_groups.id = p_group_id;
  IF NOT FOUND OR v_group.tenant_id IS DISTINCT FROM my_tenant_id() THEN
    RETURN;
  END IF;

  IF v_group.kind = 'general' THEN
    RETURN QUERY
      SELECT p.id, p.full_name, true FROM portal_users p
      WHERE p.tenant_id = v_group.tenant_id AND p.is_active = true
        AND (p_query = '' OR p.full_name ILIKE '%' || p_query || '%')
      ORDER BY p.full_name LIMIT 10;
  ELSIF v_group.kind = 'committee' THEN
    RETURN QUERY
      SELECT a.id, a.full_name, false FROM admin_users a
      WHERE a.tenant_id = v_group.tenant_id AND a.is_active = true
        AND (p_query = '' OR a.full_name ILIKE '%' || p_query || '%')
      ORDER BY a.full_name LIMIT 10;
  ELSIF v_group.kind = 'custom' THEN
    RETURN QUERY
      SELECT p.id, p.full_name, true FROM chat_group_members m JOIN portal_users p ON p.id = m.portal_user_id
      WHERE m.group_id = p_group_id AND p.is_active = true
        AND (p_query = '' OR p.full_name ILIKE '%' || p_query || '%')
      UNION ALL
      SELECT a.id, a.full_name, false FROM chat_group_members m JOIN admin_users a ON a.id = m.admin_user_id
      WHERE m.group_id = p_group_id AND a.is_active = true
        AND (p_query = '' OR a.full_name ILIKE '%' || p_query || '%')
      ORDER BY name LIMIT 10;
  END IF;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

-- post_community_chat_message gains a custom branch -- membership-gated
-- via chat_dm_member(), same sender-resolution shape as the dm branch
-- (exactly one of portal/admin identity populated). Mute checks don't
-- apply here (mute_chat_member is a committee-moderation concept, out of
-- scope for custom groups per this migration's header).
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
  ELSIF v_group.kind IN ('dm', 'custom') THEN
    IF NOT chat_dm_member(p_group_id) THEN
      RAISE EXCEPTION 'not a member of this chat';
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

-- get_chat_messages gains the same custom authorization branch. Column
-- list is unchanged from 1056, so CREATE OR REPLACE is fine (no DROP
-- FUNCTION needed -- that's only required when the return shape changes).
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
  ELSIF v_group.kind IN ('dm', 'custom') AND NOT chat_dm_member(p_group_id) THEN
    RAISE EXCEPTION 'not a member of this chat';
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

-- Create a custom group: caller becomes its first (and initially only)
-- admin; invalid/foreign-tenant/inactive member ids are silently skipped
-- rather than erroring, same forgiving style as match_contacts_bulk.
CREATE OR REPLACE FUNCTION create_chat_group(p_name varchar, p_member_portal_ids uuid[] DEFAULT NULL, p_member_admin_ids uuid[] DEFAULT NULL) RETURNS uuid AS $$
DECLARE
  v_tenant_id uuid := my_tenant_id();
  v_my_portal_id uuid := current_portal_user_id();
  v_my_committee_id uuid := current_committee_admin_id();
  v_group_id uuid;
  v_pid uuid;
  v_aid uuid;
BEGIN
  IF v_tenant_id IS NULL OR (v_my_portal_id IS NULL AND v_my_committee_id IS NULL) THEN
    RAISE EXCEPTION 'login required to create a group';
  END IF;
  IF char_length(trim(COALESCE(p_name, ''))) < 1 OR char_length(trim(p_name)) > 100 THEN
    RAISE EXCEPTION 'group name must be 1-100 characters';
  END IF;

  INSERT INTO chat_groups (tenant_id, kind, name) VALUES (v_tenant_id, 'custom', trim(p_name))
  RETURNING id INTO v_group_id;

  INSERT INTO chat_group_members (group_id, portal_user_id, admin_user_id, is_admin)
  VALUES (v_group_id, v_my_portal_id, v_my_committee_id, true);

  IF p_member_portal_ids IS NOT NULL THEN
    FOREACH v_pid IN ARRAY p_member_portal_ids LOOP
      IF v_pid IS DISTINCT FROM v_my_portal_id
        AND EXISTS (SELECT 1 FROM portal_users WHERE id = v_pid AND tenant_id = v_tenant_id AND is_active = true) THEN
        INSERT INTO chat_group_members (group_id, portal_user_id, is_admin) VALUES (v_group_id, v_pid, false)
        ON CONFLICT DO NOTHING;
      END IF;
    END LOOP;
  END IF;

  IF p_member_admin_ids IS NOT NULL THEN
    FOREACH v_aid IN ARRAY p_member_admin_ids LOOP
      IF v_aid IS DISTINCT FROM v_my_committee_id
        AND EXISTS (SELECT 1 FROM admin_users WHERE id = v_aid AND tenant_id = v_tenant_id AND is_active = true) THEN
        INSERT INTO chat_group_members (group_id, admin_user_id, is_admin) VALUES (v_group_id, v_aid, false)
        ON CONFLICT DO NOTHING;
      END IF;
    END LOOP;
  END IF;

  RETURN v_group_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Shared guard used by every admin-only group-management RPC below.
CREATE OR REPLACE FUNCTION chat_group_admin(p_group_id uuid) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_group_members m WHERE m.group_id = p_group_id AND m.is_admin = true AND (
      m.portal_user_id = current_portal_user_id() OR m.admin_user_id = current_committee_admin_id()
    )
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION add_chat_group_member(p_group_id uuid, p_target_portal_user_id uuid, p_target_admin_user_id uuid) RETURNS void AS $$
DECLARE v_tenant_id uuid;
BEGIN
  IF NOT chat_group_admin(p_group_id) THEN RAISE EXCEPTION 'only a group admin can add members'; END IF;
  SELECT tenant_id INTO v_tenant_id FROM chat_groups WHERE id = p_group_id AND kind = 'custom';
  IF v_tenant_id IS NULL THEN RAISE EXCEPTION 'group not found'; END IF;

  IF p_target_portal_user_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM portal_users WHERE id = p_target_portal_user_id AND tenant_id = v_tenant_id AND is_active = true) THEN
      RAISE EXCEPTION 'person not found';
    END IF;
    INSERT INTO chat_group_members (group_id, portal_user_id, is_admin) VALUES (p_group_id, p_target_portal_user_id, false)
    ON CONFLICT DO NOTHING;
  ELSIF p_target_admin_user_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM admin_users WHERE id = p_target_admin_user_id AND tenant_id = v_tenant_id AND is_active = true) THEN
      RAISE EXCEPTION 'person not found';
    END IF;
    INSERT INTO chat_group_members (group_id, admin_user_id, is_admin) VALUES (p_group_id, p_target_admin_user_id, false)
    ON CONFLICT DO NOTHING;
  ELSE
    RAISE EXCEPTION 'no target specified';
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION remove_chat_group_member(p_group_id uuid, p_target_portal_user_id uuid, p_target_admin_user_id uuid) RETURNS void AS $$
BEGIN
  IF NOT chat_group_admin(p_group_id) THEN RAISE EXCEPTION 'only a group admin can remove members'; END IF;
  DELETE FROM chat_group_members
    WHERE group_id = p_group_id
      AND ((p_target_portal_user_id IS NOT NULL AND portal_user_id = p_target_portal_user_id)
        OR (p_target_admin_user_id IS NOT NULL AND admin_user_id = p_target_admin_user_id));
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION set_chat_group_admin(p_group_id uuid, p_target_portal_user_id uuid, p_target_admin_user_id uuid, p_is_admin boolean) RETURNS void AS $$
BEGIN
  IF NOT chat_group_admin(p_group_id) THEN RAISE EXCEPTION 'only a group admin can change admin status'; END IF;
  UPDATE chat_group_members SET is_admin = p_is_admin
    WHERE group_id = p_group_id
      AND ((p_target_portal_user_id IS NOT NULL AND portal_user_id = p_target_portal_user_id)
        OR (p_target_admin_user_id IS NOT NULL AND admin_user_id = p_target_admin_user_id));
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION rename_chat_group(p_group_id uuid, p_name varchar) RETURNS void AS $$
BEGIN
  IF NOT chat_group_admin(p_group_id) THEN RAISE EXCEPTION 'only a group admin can rename this group'; END IF;
  IF char_length(trim(COALESCE(p_name, ''))) < 1 OR char_length(trim(p_name)) > 100 THEN
    RAISE EXCEPTION 'group name must be 1-100 characters';
  END IF;
  UPDATE chat_groups SET name = trim(p_name) WHERE id = p_group_id AND kind = 'custom';
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Cascades to chat_group_members/chat_messages/chat_reactions/
-- chat_mentions/chat_read_marks via their existing FKs.
CREATE OR REPLACE FUNCTION delete_chat_group(p_group_id uuid) RETURNS void AS $$
BEGIN
  IF NOT chat_group_admin(p_group_id) THEN RAISE EXCEPTION 'only a group admin can delete this group'; END IF;
  DELETE FROM chat_groups WHERE id = p_group_id AND kind = 'custom';
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Self-removal. If the leaver was the group's only admin and other
-- members remain, auto-promotes the longest-standing remaining member --
-- mirrors WhatsApp's own behavior rather than leaving a group
-- permanently adminless.
CREATE OR REPLACE FUNCTION leave_chat_group(p_group_id uuid) RETURNS void AS $$
DECLARE
  v_my_portal_id uuid := current_portal_user_id();
  v_my_committee_id uuid := current_committee_admin_id();
  v_was_admin boolean;
  v_remaining_admins int;
  v_next_member_id uuid;
BEGIN
  IF v_my_portal_id IS NULL AND v_my_committee_id IS NULL THEN RAISE EXCEPTION 'login required'; END IF;

  SELECT is_admin INTO v_was_admin FROM chat_group_members
    WHERE group_id = p_group_id AND (portal_user_id = v_my_portal_id OR admin_user_id = v_my_committee_id);
  IF NOT FOUND THEN RAISE EXCEPTION 'not a member of this group'; END IF;

  DELETE FROM chat_group_members
    WHERE group_id = p_group_id AND (portal_user_id = v_my_portal_id OR admin_user_id = v_my_committee_id);

  IF v_was_admin THEN
    SELECT count(*) INTO v_remaining_admins FROM chat_group_members WHERE group_id = p_group_id AND is_admin = true;
    IF v_remaining_admins = 0 THEN
      SELECT id INTO v_next_member_id FROM chat_group_members WHERE group_id = p_group_id ORDER BY created_at ASC LIMIT 1;
      IF v_next_member_id IS NOT NULL THEN
        UPDATE chat_group_members SET is_admin = true WHERE id = v_next_member_id;
      END IF;
    END IF;
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- "My groups" list -- same shape as list_my_dms() (1056), joined through
-- chat_groups.name directly instead of inferring "the other person"
-- (not meaningful once a group has >2 members), plus a live member_count
-- and the caller's own is_admin flag for the frontend's settings-icon gate.
CREATE OR REPLACE FUNCTION list_my_groups() RETURNS TABLE (
  group_id uuid, name varchar, last_body text, last_kind varchar, last_created_at timestamptz,
  unread boolean, member_count int, is_admin boolean
) AS $$
DECLARE
  v_my_portal_id uuid := current_portal_user_id();
  v_my_committee_id uuid := current_committee_admin_id();
BEGIN
  IF v_my_portal_id IS NULL AND v_my_committee_id IS NULL THEN RETURN; END IF;

  RETURN QUERY
    SELECT
      g.id, g.name, lm.body, lm.kind, lm.created_at,
      COALESCE(lm.created_at > (
        SELECT rm.last_read_at FROM chat_read_marks rm WHERE rm.thread_type = 'chat_group' AND rm.thread_ref_id = g.id
          AND (rm.portal_user_id = v_my_portal_id OR rm.admin_user_id = v_my_committee_id)
      ), lm.created_at IS NOT NULL),
      (SELECT count(*)::int FROM chat_group_members cm2 WHERE cm2.group_id = g.id),
      me.is_admin
    FROM chat_group_members me
    JOIN chat_groups g ON g.id = me.group_id AND g.kind = 'custom'
    LEFT JOIN LATERAL (
      SELECT body, kind, created_at FROM chat_messages cm WHERE cm.group_id = g.id ORDER BY cm.created_at DESC LIMIT 1
    ) lm ON true
    WHERE me.portal_user_id = v_my_portal_id OR me.admin_user_id = v_my_committee_id
    ORDER BY lm.created_at DESC NULLS LAST;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

-- Member roster for the group-info screen -- gated by chat_dm_member()
-- (must already be a member to see who else is in it).
CREATE OR REPLACE FUNCTION list_chat_group_members(p_group_id uuid) RETURNS TABLE (
  portal_user_id uuid, admin_user_id uuid, name varchar, is_admin boolean
) AS $$
BEGIN
  IF NOT chat_dm_member(p_group_id) THEN RAISE EXCEPTION 'not a member of this group'; END IF;
  RETURN QUERY
    SELECT m.portal_user_id, m.admin_user_id, resolve_chat_sender_name(m.portal_user_id, m.admin_user_id), m.is_admin
    FROM chat_group_members m WHERE m.group_id = p_group_id
    ORDER BY m.is_admin DESC, m.created_at ASC;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION create_chat_group(varchar, uuid[], uuid[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION add_chat_group_member(uuid, uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION remove_chat_group_member(uuid, uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION set_chat_group_admin(uuid, uuid, uuid, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION rename_chat_group(uuid, varchar) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION delete_chat_group(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION leave_chat_group(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION list_my_groups() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION list_chat_group_members(uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION create_chat_group(varchar, uuid[], uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION add_chat_group_member(uuid, uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION remove_chat_group_member(uuid, uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION set_chat_group_admin(uuid, uuid, uuid, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION rename_chat_group(uuid, varchar) TO authenticated;
GRANT EXECUTE ON FUNCTION delete_chat_group(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION leave_chat_group(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION list_my_groups() TO authenticated;
GRANT EXECUTE ON FUNCTION list_chat_group_members(uuid) TO authenticated;
