-- Migration 1049: real bug found while testing 1048 live — a plain portal
-- user has no RLS visibility into other people's portal_users/admin_users
-- rows at all (read_admin_users and portal_users_read_own both restrict to
-- "yourself or an admin"), so the embedded admin_users(full_name) /
-- portal_users(full_name) joins chat_messages.page.tsx relies on silently
-- returned NULL for every sender who wasn't the viewer themselves. This
-- affected the already-shipped Village Chat too, not just Committee Chat --
-- caught before either was used for real by more than one account.

CREATE OR REPLACE FUNCTION resolve_chat_sender_name(p_sender_portal_user_id uuid, p_sender_admin_user_id uuid) RETURNS varchar AS $$
  SELECT COALESCE(
    (SELECT full_name FROM portal_users WHERE id = p_sender_portal_user_id),
    (SELECT full_name FROM admin_users WHERE id = p_sender_admin_user_id)
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION resolve_chat_sender_name(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION resolve_chat_sender_name(uuid, uuid) TO authenticated;

-- One round trip for the initial message list, names already resolved --
-- same access rule as chat_messages_read, checked explicitly since this
-- function reads past RLS internally.
CREATE OR REPLACE FUNCTION get_chat_messages(p_group_id uuid, p_limit int DEFAULT 200)
RETURNS TABLE (id uuid, body text, created_at timestamptz, sender_portal_user_id uuid, sender_admin_user_id uuid, sender_name varchar) AS $$
DECLARE v_group chat_groups;
BEGIN
  SELECT * INTO v_group FROM chat_groups WHERE chat_groups.id = p_group_id;
  IF NOT FOUND OR v_group.tenant_id IS DISTINCT FROM my_tenant_id() THEN
    RAISE EXCEPTION 'chat group not found';
  END IF;
  IF v_group.kind = 'general' AND current_portal_user_id() IS NULL THEN
    RAISE EXCEPTION 'portal login required';
  ELSIF v_group.kind = 'committee' AND current_committee_admin_id() IS NULL THEN
    RAISE EXCEPTION 'committee access required';
  END IF;

  RETURN QUERY
    SELECT cm.id, cm.body, cm.created_at, cm.sender_portal_user_id, cm.sender_admin_user_id,
      resolve_chat_sender_name(cm.sender_portal_user_id, cm.sender_admin_user_id)
    FROM chat_messages cm WHERE cm.group_id = p_group_id ORDER BY cm.created_at ASC LIMIT p_limit;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION get_chat_messages(uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION get_chat_messages(uuid, int) TO authenticated;
