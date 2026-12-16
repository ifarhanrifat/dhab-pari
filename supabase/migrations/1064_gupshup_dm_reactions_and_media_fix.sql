-- toggle_chat_reaction() and chat_media_access_allowed() were written before
-- DMs/custom groups existed (1056/1058) and were never extended to cover
-- kind IN ('dm', 'custom'). toggle_chat_reaction had no ELSE branch for
-- those kinds, so reacting in a DM silently did nothing (no error, no row).
-- chat_media_access_allowed returned false for those kinds, so nobody could
-- read (or even upload) chat media in a DM/custom group.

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
  ELSIF v_group.kind IN ('dm', 'custom') THEN
    IF NOT chat_dm_member(v_group.id) THEN RAISE EXCEPTION 'not a member of this chat'; END IF;
    IF v_portal_id IS NOT NULL THEN
      SELECT chat_reactions.id INTO v_existing FROM chat_reactions WHERE message_id = p_message_id AND reactor_portal_user_id = v_portal_id AND emoji = p_emoji;
      IF v_existing IS NOT NULL THEN
        DELETE FROM chat_reactions WHERE chat_reactions.id = v_existing;
      ELSE
        INSERT INTO chat_reactions (message_id, reactor_portal_user_id, emoji) VALUES (p_message_id, v_portal_id, p_emoji);
        v_added := true;
      END IF;
    ELSIF v_committee_id IS NOT NULL THEN
      SELECT chat_reactions.id INTO v_existing FROM chat_reactions WHERE message_id = p_message_id AND reactor_admin_user_id = v_committee_id AND emoji = p_emoji;
      IF v_existing IS NOT NULL THEN
        DELETE FROM chat_reactions WHERE chat_reactions.id = v_existing;
      ELSE
        INSERT INTO chat_reactions (message_id, reactor_admin_user_id, emoji) VALUES (p_message_id, v_committee_id, p_emoji);
        v_added := true;
      END IF;
    ELSE
      RAISE EXCEPTION 'not authorized';
    END IF;
  END IF;

  RETURN v_added;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION chat_media_access_allowed(p_group_id text) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_groups g WHERE g.id::text = p_group_id AND g.tenant_id = my_tenant_id() AND (
      (g.kind = 'general' AND current_portal_user_id() IS NOT NULL) OR
      (g.kind = 'committee' AND current_committee_admin_id() IS NOT NULL) OR
      (g.kind IN ('dm', 'custom') AND chat_dm_member(g.id))
    )
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;
