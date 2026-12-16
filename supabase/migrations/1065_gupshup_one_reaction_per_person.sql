-- toggle_chat_reaction looked up an existing row scoped to (message_id,
-- reactor, emoji), so a person could react with multiple different emojis
-- on the same message at once (each insert was a distinct unique-index
-- row). WhatsApp allows only one reaction per person per message: picking
-- a new emoji replaces their previous one. Change the lookup to be scoped
-- to (message_id, reactor) only, so any existing reaction -- regardless of
-- emoji -- is what gets toggled off or replaced.

CREATE OR REPLACE FUNCTION toggle_chat_reaction(p_message_id uuid, p_emoji varchar) RETURNS boolean AS $$
DECLARE
  v_msg chat_messages;
  v_group chat_groups;
  v_portal_id uuid := current_portal_user_id();
  v_committee_id uuid := current_committee_admin_id();
  v_existing_id uuid;
  v_existing_emoji varchar;
  v_added boolean := false;
BEGIN
  SELECT * INTO v_msg FROM chat_messages WHERE chat_messages.id = p_message_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'message not found'; END IF;
  SELECT * INTO v_group FROM chat_groups WHERE chat_groups.id = v_msg.group_id;
  IF v_group.tenant_id IS DISTINCT FROM my_tenant_id() THEN RAISE EXCEPTION 'not authorized'; END IF;
  IF trim(COALESCE(p_emoji, '')) = '' THEN RAISE EXCEPTION 'emoji required'; END IF;

  IF v_group.kind = 'general' THEN
    IF v_portal_id IS NULL THEN RAISE EXCEPTION 'portal login required'; END IF;
  ELSIF v_group.kind = 'committee' THEN
    IF v_committee_id IS NULL THEN RAISE EXCEPTION 'committee access required'; END IF;
  ELSIF v_group.kind IN ('dm', 'custom') THEN
    IF NOT chat_dm_member(v_group.id) THEN RAISE EXCEPTION 'not a member of this chat'; END IF;
  ELSE
    RAISE EXCEPTION 'reactions not supported in this chat';
  END IF;

  IF v_portal_id IS NOT NULL AND (v_group.kind = 'general' OR v_group.kind IN ('dm', 'custom')) THEN
    SELECT id, emoji INTO v_existing_id, v_existing_emoji FROM chat_reactions WHERE message_id = p_message_id AND reactor_portal_user_id = v_portal_id;
    IF v_existing_id IS NOT NULL THEN
      DELETE FROM chat_reactions WHERE id = v_existing_id;
    END IF;
    IF v_existing_emoji IS DISTINCT FROM p_emoji THEN
      INSERT INTO chat_reactions (message_id, reactor_portal_user_id, emoji) VALUES (p_message_id, v_portal_id, p_emoji);
      v_added := true;
    END IF;
  ELSIF v_committee_id IS NOT NULL THEN
    SELECT id, emoji INTO v_existing_id, v_existing_emoji FROM chat_reactions WHERE message_id = p_message_id AND reactor_admin_user_id = v_committee_id;
    IF v_existing_id IS NOT NULL THEN
      DELETE FROM chat_reactions WHERE id = v_existing_id;
    END IF;
    IF v_existing_emoji IS DISTINCT FROM p_emoji THEN
      INSERT INTO chat_reactions (message_id, reactor_admin_user_id, emoji) VALUES (p_message_id, v_committee_id, p_emoji);
      v_added := true;
    END IF;
  ELSE
    RAISE EXCEPTION 'not authorized';
  END IF;

  RETURN v_added;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
