-- list_my_chats() has never returned what a client needs to decrypt an
-- encrypted last message -- it just hands back cm.body raw, which for
-- an E2EE thread is ciphertext. The thread view (get_chat_messages)
-- already does this correctly by joining chat_message_keys for the
-- viewer's own device; this gives the chat-list preview the same
-- columns so ChatRow can decrypt it the same way. Broadcast is what
-- surfaced this: several DMs created back-to-back landed side by side
-- in the list, some encrypted (device registered) and some not
-- (fallback plaintext), making the raw-ciphertext preview visible for
-- the first time -- but the bug applies to any encrypted DM, not just
-- broadcasts.
--
-- Adding p_my_device_id changes list_my_chats' signature, and Postgres
-- won't let CREATE OR REPLACE change a function's argument list any
-- more than its return type -- so the old zero-arg version is dropped
-- first, same as get_chat_messages in an earlier migration.
DROP FUNCTION IF EXISTS list_my_chats();

CREATE FUNCTION list_my_chats(p_my_device_id uuid DEFAULT NULL) RETURNS TABLE (
  group_id uuid, kind varchar, title varchar, avatar_url text,
  last_body text, last_kind varchar, last_created_at timestamptz, unread boolean, muted boolean,
  pinned boolean, archived boolean,
  last_encrypted boolean, last_body_iv text, last_my_wrapped_key text, last_my_wrap_iv text, last_sender_public_key_jwk jsonb
) AS $$
DECLARE
  v_my_portal_id uuid := current_portal_user_id();
  v_my_committee_id uuid := current_committee_admin_id();
  v_tenant_id uuid := my_tenant_id();
BEGIN
  IF v_tenant_id IS NULL OR (v_my_portal_id IS NULL AND v_my_committee_id IS NULL) THEN RETURN; END IF;

  RETURN QUERY
    SELECT
      g.id, g.kind, g.name, NULL::text,
      lm.body, lm.kind, lm.created_at,
      COALESCE(lm.created_at > (
        SELECT rm.last_read_at FROM chat_read_marks rm WHERE rm.thread_type = 'chat_group' AND rm.thread_ref_id = g.id AND rm.portal_user_id = v_my_portal_id
      ), lm.created_at IS NOT NULL),
      chat_thread_muted_for_me(g.id), chat_thread_pinned_for_me(g.id), chat_thread_archived_for_me(g.id),
      lm.encrypted, lm.body_iv, lm.wrapped_key, lm.wrap_iv, lm.sender_public_key_jwk
    FROM chat_groups g
    LEFT JOIN LATERAL (
      SELECT cm.body, cm.kind, cm.created_at, cm.encrypted, cm.body_iv, mk.wrapped_key, mk.wrap_iv, mk.sender_public_key_jwk
      FROM chat_messages cm
      LEFT JOIN chat_message_keys mk ON mk.message_id = cm.id
        AND ((v_my_portal_id IS NOT NULL AND mk.recipient_portal_user_id = v_my_portal_id) OR (v_my_committee_id IS NOT NULL AND mk.recipient_admin_user_id = v_my_committee_id))
        AND (mk.recipient_device_id = p_my_device_id OR mk.recipient_device_id IS NULL)
      WHERE cm.group_id = g.id ORDER BY cm.created_at DESC LIMIT 1
    ) lm ON true
    WHERE g.tenant_id = v_tenant_id AND g.kind = 'general' AND v_my_portal_id IS NOT NULL

    UNION ALL

    SELECT
      g.id, g.kind, g.name, NULL::text,
      lm.body, lm.kind, lm.created_at,
      COALESCE(lm.created_at > (
        SELECT rm.last_read_at FROM chat_read_marks rm WHERE rm.thread_type = 'chat_group' AND rm.thread_ref_id = g.id AND rm.admin_user_id = v_my_committee_id
      ), lm.created_at IS NOT NULL),
      chat_thread_muted_for_me(g.id), chat_thread_pinned_for_me(g.id), chat_thread_archived_for_me(g.id),
      lm.encrypted, lm.body_iv, lm.wrapped_key, lm.wrap_iv, lm.sender_public_key_jwk
    FROM chat_groups g
    LEFT JOIN LATERAL (
      SELECT cm.body, cm.kind, cm.created_at, cm.encrypted, cm.body_iv, mk.wrapped_key, mk.wrap_iv, mk.sender_public_key_jwk
      FROM chat_messages cm
      LEFT JOIN chat_message_keys mk ON mk.message_id = cm.id
        AND ((v_my_portal_id IS NOT NULL AND mk.recipient_portal_user_id = v_my_portal_id) OR (v_my_committee_id IS NOT NULL AND mk.recipient_admin_user_id = v_my_committee_id))
        AND (mk.recipient_device_id = p_my_device_id OR mk.recipient_device_id IS NULL)
      WHERE cm.group_id = g.id ORDER BY cm.created_at DESC LIMIT 1
    ) lm ON true
    WHERE g.tenant_id = v_tenant_id AND g.kind = 'committee' AND v_my_committee_id IS NOT NULL

    UNION ALL

    SELECT
      g.id, g.kind,
      resolve_chat_sender_name(other.portal_user_id, other.admin_user_id),
      resolve_chat_sender_avatar(other.portal_user_id, other.admin_user_id),
      lm.body, lm.kind, lm.created_at,
      COALESCE(lm.created_at > (
        SELECT rm.last_read_at FROM chat_read_marks rm WHERE rm.thread_type = 'chat_group' AND rm.thread_ref_id = g.id
          AND (rm.portal_user_id = v_my_portal_id OR rm.admin_user_id = v_my_committee_id)
      ), lm.created_at IS NOT NULL),
      chat_thread_muted_for_me(g.id), chat_thread_pinned_for_me(g.id), chat_thread_archived_for_me(g.id),
      lm.encrypted, lm.body_iv, lm.wrapped_key, lm.wrap_iv, lm.sender_public_key_jwk
    FROM chat_group_members me
    JOIN chat_group_members other ON other.group_id = me.group_id AND other.id <> me.id
    JOIN chat_groups g ON g.id = me.group_id AND g.kind = 'dm'
    LEFT JOIN LATERAL (
      SELECT cm.body, cm.kind, cm.created_at, cm.encrypted, cm.body_iv, mk.wrapped_key, mk.wrap_iv, mk.sender_public_key_jwk
      FROM chat_messages cm
      LEFT JOIN chat_message_keys mk ON mk.message_id = cm.id
        AND ((v_my_portal_id IS NOT NULL AND mk.recipient_portal_user_id = v_my_portal_id) OR (v_my_committee_id IS NOT NULL AND mk.recipient_admin_user_id = v_my_committee_id))
        AND (mk.recipient_device_id = p_my_device_id OR mk.recipient_device_id IS NULL)
      WHERE cm.group_id = g.id ORDER BY cm.created_at DESC LIMIT 1
    ) lm ON true
    WHERE me.portal_user_id = v_my_portal_id OR me.admin_user_id = v_my_committee_id

    UNION ALL

    SELECT
      g.id, g.kind, g.name, g.avatar_url,
      lm.body, lm.kind, lm.created_at,
      COALESCE(lm.created_at > (
        SELECT rm.last_read_at FROM chat_read_marks rm WHERE rm.thread_type = 'chat_group' AND rm.thread_ref_id = g.id
          AND (rm.portal_user_id = v_my_portal_id OR rm.admin_user_id = v_my_committee_id)
      ), lm.created_at IS NOT NULL),
      chat_thread_muted_for_me(g.id), chat_thread_pinned_for_me(g.id), chat_thread_archived_for_me(g.id),
      lm.encrypted, lm.body_iv, lm.wrapped_key, lm.wrap_iv, lm.sender_public_key_jwk
    FROM chat_group_members me
    JOIN chat_groups g ON g.id = me.group_id AND g.kind = 'custom'
    LEFT JOIN LATERAL (
      SELECT cm.body, cm.kind, cm.created_at, cm.encrypted, cm.body_iv, mk.wrapped_key, mk.wrap_iv, mk.sender_public_key_jwk
      FROM chat_messages cm
      LEFT JOIN chat_message_keys mk ON mk.message_id = cm.id
        AND ((v_my_portal_id IS NOT NULL AND mk.recipient_portal_user_id = v_my_portal_id) OR (v_my_committee_id IS NOT NULL AND mk.recipient_admin_user_id = v_my_committee_id))
        AND (mk.recipient_device_id = p_my_device_id OR mk.recipient_device_id IS NULL)
      WHERE cm.group_id = g.id ORDER BY cm.created_at DESC LIMIT 1
    ) lm ON true
    WHERE me.portal_user_id = v_my_portal_id OR me.admin_user_id = v_my_committee_id

    ORDER BY 10 DESC, 7 DESC NULLS LAST;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION list_my_chats(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION list_my_chats(uuid) TO authenticated;
