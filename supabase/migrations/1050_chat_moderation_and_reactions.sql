-- Migration 1050: Phase 2a of the Community App plan -- message deletion
-- (self or real admin-tier moderation), emoji reactions, and per-group
-- muting. Mentions and media attachments are a separate, larger slice,
-- deliberately not bundled in here.

ALTER TABLE chat_messages
  ADD COLUMN IF NOT EXISTS deleted_at timestamptz,
  ADD COLUMN IF NOT EXISTS deleted_by_admin_user_id uuid REFERENCES admin_users(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS deleted_by_portal_user_id uuid REFERENCES portal_users(id) ON DELETE SET NULL;

CREATE TABLE IF NOT EXISTS chat_reactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  message_id uuid NOT NULL REFERENCES chat_messages(id) ON DELETE CASCADE,
  reactor_portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  reactor_admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  emoji varchar NOT NULL CHECK (char_length(emoji) BETWEEN 1 AND 8),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (
    (reactor_portal_user_id IS NOT NULL AND reactor_admin_user_id IS NULL) OR
    (reactor_admin_user_id IS NOT NULL AND reactor_portal_user_id IS NULL)
  )
);
CREATE UNIQUE INDEX IF NOT EXISTS chat_reactions_unique_portal ON chat_reactions(message_id, reactor_portal_user_id, emoji) WHERE reactor_portal_user_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS chat_reactions_unique_admin ON chat_reactions(message_id, reactor_admin_user_id, emoji) WHERE reactor_admin_user_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS chat_reactions_message_idx ON chat_reactions(message_id);

ALTER TABLE chat_reactions ENABLE ROW LEVEL SECURITY;
CREATE POLICY chat_reactions_read ON chat_reactions FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM chat_messages cm JOIN chat_groups g ON g.id = cm.group_id
      WHERE cm.id = chat_reactions.message_id AND cm.tenant_id = my_tenant_id() AND (
        (g.kind = 'general' AND current_portal_user_id() IS NOT NULL) OR
        (g.kind = 'committee' AND current_committee_admin_id() IS NOT NULL)
      )
    )
  );
-- No direct INSERT/UPDATE/DELETE policy -- only through toggle_chat_reaction().

CREATE TABLE IF NOT EXISTS chat_group_mutes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id uuid NOT NULL REFERENCES chat_groups(id) ON DELETE CASCADE,
  muted_portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  muted_admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  muted_by_admin_user_id uuid NOT NULL REFERENCES admin_users(id) ON DELETE SET NULL,
  reason text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (
    (muted_portal_user_id IS NOT NULL AND muted_admin_user_id IS NULL) OR
    (muted_admin_user_id IS NOT NULL AND muted_portal_user_id IS NULL)
  )
);
CREATE UNIQUE INDEX IF NOT EXISTS chat_group_mutes_unique_portal ON chat_group_mutes(group_id, muted_portal_user_id) WHERE muted_portal_user_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS chat_group_mutes_unique_admin ON chat_group_mutes(group_id, muted_admin_user_id) WHERE muted_admin_user_id IS NOT NULL;

ALTER TABLE chat_group_mutes ENABLE ROW LEVEL SECURITY;
CREATE POLICY chat_group_mutes_read ON chat_group_mutes FOR SELECT TO authenticated
  USING (
    EXISTS (SELECT 1 FROM chat_groups g WHERE g.id = chat_group_mutes.group_id AND g.tenant_id = my_tenant_id())
    AND (
      current_admin_role() IS NOT NULL
      OR muted_portal_user_id = current_portal_user_id()
      OR muted_admin_user_id = current_committee_admin_id()
    )
  );
-- No direct write policy -- only through mute_chat_member()/unmute_chat_member().

CREATE OR REPLACE FUNCTION delete_chat_message(p_message_id uuid) RETURNS void AS $$
DECLARE
  v_msg chat_messages;
  v_portal_id uuid := current_portal_user_id();
  v_committee_id uuid := current_committee_admin_id();
BEGIN
  SELECT * INTO v_msg FROM chat_messages WHERE chat_messages.id = p_message_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'message not found'; END IF;
  IF v_msg.tenant_id IS DISTINCT FROM my_tenant_id() THEN RAISE EXCEPTION 'not authorized'; END IF;
  IF v_msg.deleted_at IS NOT NULL THEN RETURN; END IF;

  IF v_msg.sender_portal_user_id IS NOT NULL AND v_msg.sender_portal_user_id = v_portal_id THEN
    UPDATE chat_messages SET deleted_at = now(), deleted_by_portal_user_id = v_portal_id, body = '[message deleted]' WHERE chat_messages.id = p_message_id;
  ELSIF v_msg.sender_admin_user_id IS NOT NULL AND v_msg.sender_admin_user_id = v_committee_id THEN
    UPDATE chat_messages SET deleted_at = now(), deleted_by_admin_user_id = current_admin_user_id(), body = '[message deleted]' WHERE chat_messages.id = p_message_id;
  ELSIF current_admin_role() IS NOT NULL THEN
    UPDATE chat_messages SET deleted_at = now(), deleted_by_admin_user_id = current_admin_user_id(), body = '[message deleted]' WHERE chat_messages.id = p_message_id;
  ELSE
    RAISE EXCEPTION 'not authorized to delete this message';
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION delete_chat_message(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION delete_chat_message(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION toggle_chat_reaction(p_message_id uuid, p_emoji varchar) RETURNS boolean AS $$
DECLARE
  v_msg chat_messages;
  v_group chat_groups;
  v_portal_id uuid := current_portal_user_id();
  v_committee_id uuid := current_committee_admin_id();
  v_existing uuid;
  v_added boolean := false;
BEGIN
  SELECT * INTO v_msg FROM chat_messages WHERE chat_messages.id = p_message_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'message not found'; END IF;
  SELECT * INTO v_group FROM chat_groups WHERE chat_groups.id = v_msg.group_id;
  IF v_group.tenant_id IS DISTINCT FROM my_tenant_id() THEN RAISE EXCEPTION 'not authorized'; END IF;
  IF trim(COALESCE(p_emoji, '')) = '' THEN RAISE EXCEPTION 'emoji required'; END IF;

  IF v_group.kind = 'general' THEN
    IF v_portal_id IS NULL THEN RAISE EXCEPTION 'portal login required'; END IF;
    SELECT chat_reactions.id INTO v_existing FROM chat_reactions WHERE message_id = p_message_id AND reactor_portal_user_id = v_portal_id AND emoji = p_emoji;
    IF v_existing IS NOT NULL THEN
      DELETE FROM chat_reactions WHERE chat_reactions.id = v_existing;
    ELSE
      INSERT INTO chat_reactions (message_id, reactor_portal_user_id, emoji) VALUES (p_message_id, v_portal_id, p_emoji);
      v_added := true;
    END IF;
  ELSIF v_group.kind = 'committee' THEN
    IF v_committee_id IS NULL THEN RAISE EXCEPTION 'committee access required'; END IF;
    SELECT chat_reactions.id INTO v_existing FROM chat_reactions WHERE message_id = p_message_id AND reactor_admin_user_id = v_committee_id AND emoji = p_emoji;
    IF v_existing IS NOT NULL THEN
      DELETE FROM chat_reactions WHERE chat_reactions.id = v_existing;
    ELSE
      INSERT INTO chat_reactions (message_id, reactor_admin_user_id, emoji) VALUES (p_message_id, v_committee_id, p_emoji);
      v_added := true;
    END IF;
  END IF;

  RETURN v_added;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION toggle_chat_reaction(uuid, varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION toggle_chat_reaction(uuid, varchar) TO authenticated;

CREATE OR REPLACE FUNCTION mute_chat_member(p_group_id uuid, p_portal_user_id uuid, p_admin_user_id uuid, p_reason text) RETURNS void AS $$
BEGIN
  IF current_admin_role() IS NULL THEN RAISE EXCEPTION 'not authorized to mute'; END IF;
  IF (p_portal_user_id IS NULL) = (p_admin_user_id IS NULL) THEN RAISE EXCEPTION 'specify exactly one identity to mute'; END IF;
  IF NOT EXISTS (SELECT 1 FROM chat_groups WHERE chat_groups.id = p_group_id AND tenant_id = my_tenant_id()) THEN
    RAISE EXCEPTION 'chat group not found';
  END IF;
  INSERT INTO chat_group_mutes (group_id, muted_portal_user_id, muted_admin_user_id, muted_by_admin_user_id, reason)
  VALUES (p_group_id, p_portal_user_id, p_admin_user_id, current_admin_user_id(), NULLIF(trim(COALESCE(p_reason, '')), ''))
  ON CONFLICT DO NOTHING;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION mute_chat_member(uuid, uuid, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION mute_chat_member(uuid, uuid, uuid, text) TO authenticated;

CREATE OR REPLACE FUNCTION unmute_chat_member(p_group_id uuid, p_portal_user_id uuid, p_admin_user_id uuid) RETURNS void AS $$
BEGIN
  IF current_admin_role() IS NULL THEN RAISE EXCEPTION 'not authorized to unmute'; END IF;
  DELETE FROM chat_group_mutes WHERE group_id = p_group_id
    AND muted_portal_user_id IS NOT DISTINCT FROM p_portal_user_id
    AND muted_admin_user_id IS NOT DISTINCT FROM p_admin_user_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION unmute_chat_member(uuid, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION unmute_chat_member(uuid, uuid, uuid) TO authenticated;

-- post_community_chat_message now also checks mute status.
CREATE OR REPLACE FUNCTION post_community_chat_message(p_group_id uuid, p_body text) RETURNS uuid AS $$
DECLARE
  v_group chat_groups;
  v_portal_user_id uuid := current_portal_user_id();
  v_committee_admin_id uuid;
  v_id uuid;
BEGIN
  SELECT * INTO v_group FROM chat_groups WHERE chat_groups.id = p_group_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'chat group not found';
  END IF;
  IF v_group.tenant_id IS DISTINCT FROM COALESCE(my_tenant_id(), request_tenant_id()) THEN
    RAISE EXCEPTION 'not authorized for this tenant';
  END IF;
  IF char_length(trim(COALESCE(p_body, ''))) < 1 OR char_length(trim(p_body)) > 2000 THEN
    RAISE EXCEPTION 'message must be 1-2000 characters';
  END IF;

  IF v_group.kind = 'general' THEN
    IF v_portal_user_id IS NULL THEN
      RAISE EXCEPTION 'portal login required to post in the general chat';
    END IF;
    IF EXISTS (SELECT 1 FROM chat_group_mutes WHERE group_id = p_group_id AND muted_portal_user_id = v_portal_user_id) THEN
      RAISE EXCEPTION 'you have been muted in this chat';
    END IF;
    INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, body)
    VALUES (p_group_id, v_group.tenant_id, v_portal_user_id, trim(p_body))
    RETURNING id INTO v_id;
  ELSIF v_group.kind = 'committee' THEN
    v_committee_admin_id := current_committee_admin_id();
    IF v_committee_admin_id IS NULL THEN
      RAISE EXCEPTION 'committee access required to post in the committee chat';
    END IF;
    IF EXISTS (SELECT 1 FROM chat_group_mutes WHERE group_id = p_group_id AND muted_admin_user_id = v_committee_admin_id) THEN
      RAISE EXCEPTION 'you have been muted in this chat';
    END IF;
    INSERT INTO chat_messages (group_id, tenant_id, sender_admin_user_id, body)
    VALUES (p_group_id, v_group.tenant_id, v_committee_admin_id, trim(p_body))
    RETURNING id INTO v_id;
  ELSE
    RAISE EXCEPTION 'unknown group kind';
  END IF;

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION post_community_chat_message(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION post_community_chat_message(uuid, text) TO authenticated;

-- get_chat_messages now also returns deletion state and aggregated reactions
-- -- a changed RETURNS TABLE column set requires dropping the old signature
-- first, CREATE OR REPLACE refuses it.
DROP FUNCTION IF EXISTS get_chat_messages(uuid, int);
CREATE FUNCTION get_chat_messages(p_group_id uuid, p_limit int DEFAULT 200)
RETURNS TABLE (id uuid, body text, created_at timestamptz, sender_portal_user_id uuid, sender_admin_user_id uuid, sender_name varchar, is_deleted boolean, reactions jsonb) AS $$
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
      ), '[]'::jsonb)
    FROM chat_messages cm WHERE cm.group_id = p_group_id ORDER BY cm.created_at ASC LIMIT p_limit;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION get_chat_messages(uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION get_chat_messages(uuid, int) TO authenticated;

ALTER PUBLICATION supabase_realtime ADD TABLE chat_reactions;
