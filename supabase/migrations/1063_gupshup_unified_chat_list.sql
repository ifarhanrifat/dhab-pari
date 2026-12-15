-- GupShup unified chat list: real WhatsApp's main screen is one list
-- mixing every conversation by recency, not separate screens per chat
-- kind. Merges general/committee/dm/custom into one feed, reusing the
-- exact last-message/unread patterns already in list_my_dms (1056) and
-- list_my_groups (1058/1062).
CREATE OR REPLACE FUNCTION list_my_chats() RETURNS TABLE (
  group_id uuid, kind varchar, title varchar, avatar_url text,
  last_body text, last_kind varchar, last_created_at timestamptz, unread boolean
) AS $$
DECLARE
  v_my_portal_id uuid := current_portal_user_id();
  v_my_committee_id uuid := current_committee_admin_id();
  v_tenant_id uuid := my_tenant_id();
BEGIN
  IF v_tenant_id IS NULL OR (v_my_portal_id IS NULL AND v_my_committee_id IS NULL) THEN RETURN; END IF;

  RETURN QUERY
    -- general (Village Chat) -- one row, only if the viewer is a portal resident.
    SELECT
      g.id, g.kind, g.name, NULL::text,
      lm.body, lm.kind, lm.created_at,
      COALESCE(lm.created_at > (
        SELECT rm.last_read_at FROM chat_read_marks rm WHERE rm.thread_type = 'chat_group' AND rm.thread_ref_id = g.id AND rm.portal_user_id = v_my_portal_id
      ), lm.created_at IS NOT NULL)
    FROM chat_groups g
    LEFT JOIN LATERAL (
      SELECT cm.body, cm.kind, cm.created_at FROM chat_messages cm WHERE cm.group_id = g.id ORDER BY cm.created_at DESC LIMIT 1
    ) lm ON true
    WHERE g.tenant_id = v_tenant_id AND g.kind = 'general' AND v_my_portal_id IS NOT NULL

    UNION ALL

    -- committee (Committee Chat) -- one row, only if the viewer is a committee admin.
    SELECT
      g.id, g.kind, g.name, NULL::text,
      lm.body, lm.kind, lm.created_at,
      COALESCE(lm.created_at > (
        SELECT rm.last_read_at FROM chat_read_marks rm WHERE rm.thread_type = 'chat_group' AND rm.thread_ref_id = g.id AND rm.admin_user_id = v_my_committee_id
      ), lm.created_at IS NOT NULL)
    FROM chat_groups g
    LEFT JOIN LATERAL (
      SELECT cm.body, cm.kind, cm.created_at FROM chat_messages cm WHERE cm.group_id = g.id ORDER BY cm.created_at DESC LIMIT 1
    ) lm ON true
    WHERE g.tenant_id = v_tenant_id AND g.kind = 'committee' AND v_my_committee_id IS NOT NULL

    UNION ALL

    -- dm -- same shape as list_my_dms.
    SELECT
      g.id, g.kind,
      resolve_chat_sender_name(other.portal_user_id, other.admin_user_id),
      resolve_chat_sender_avatar(other.portal_user_id, other.admin_user_id),
      lm.body, lm.kind, lm.created_at,
      COALESCE(lm.created_at > (
        SELECT rm.last_read_at FROM chat_read_marks rm WHERE rm.thread_type = 'chat_group' AND rm.thread_ref_id = g.id
          AND (rm.portal_user_id = v_my_portal_id OR rm.admin_user_id = v_my_committee_id)
      ), lm.created_at IS NOT NULL)
    FROM chat_group_members me
    JOIN chat_group_members other ON other.group_id = me.group_id AND other.id <> me.id
    JOIN chat_groups g ON g.id = me.group_id AND g.kind = 'dm'
    LEFT JOIN LATERAL (
      SELECT cm.body, cm.kind, cm.created_at FROM chat_messages cm WHERE cm.group_id = g.id ORDER BY cm.created_at DESC LIMIT 1
    ) lm ON true
    WHERE me.portal_user_id = v_my_portal_id OR me.admin_user_id = v_my_committee_id

    UNION ALL

    -- custom -- same shape as list_my_groups.
    SELECT
      g.id, g.kind, g.name, g.avatar_url,
      lm.body, lm.kind, lm.created_at,
      COALESCE(lm.created_at > (
        SELECT rm.last_read_at FROM chat_read_marks rm WHERE rm.thread_type = 'chat_group' AND rm.thread_ref_id = g.id
          AND (rm.portal_user_id = v_my_portal_id OR rm.admin_user_id = v_my_committee_id)
      ), lm.created_at IS NOT NULL)
    FROM chat_group_members me
    JOIN chat_groups g ON g.id = me.group_id AND g.kind = 'custom'
    LEFT JOIN LATERAL (
      SELECT cm.body, cm.kind, cm.created_at FROM chat_messages cm WHERE cm.group_id = g.id ORDER BY cm.created_at DESC LIMIT 1
    ) lm ON true
    WHERE me.portal_user_id = v_my_portal_id OR me.admin_user_id = v_my_committee_id

    ORDER BY 7 DESC NULLS LAST;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION list_my_chats() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION list_my_chats() TO authenticated;
