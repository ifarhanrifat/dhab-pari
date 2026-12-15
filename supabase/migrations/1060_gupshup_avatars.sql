-- GupShup profile photos/avatars. portal_users.avatar_url already exists
-- (130_portal_users_profile_fields.sql) with a working upload flow in the
-- main portal; admin_users has no equivalent at all. This migration adds
-- it, plus an avatar-resolution helper mirroring resolve_chat_sender_name,
-- and threads avatar_url through every chat RPC that currently returns a
-- bare name. Each extended RETURNS TABLE function is DROPped first since
-- CREATE OR REPLACE cannot add output columns to an existing function.

ALTER TABLE admin_users ADD COLUMN IF NOT EXISTS avatar_url text;

CREATE OR REPLACE FUNCTION resolve_chat_sender_avatar(p_portal_user_id uuid, p_admin_user_id uuid) RETURNS text AS $$
  SELECT COALESCE(
    (SELECT avatar_url FROM portal_users WHERE id = p_portal_user_id),
    (SELECT avatar_url FROM admin_users WHERE id = p_admin_user_id)
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION resolve_chat_sender_avatar(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION resolve_chat_sender_avatar(uuid, uuid) TO authenticated;

-- Dedicated write RPC rather than a raw client-side table update, so this
-- doesn't depend on whatever self-update RLS does or doesn't exist on
-- portal_users/admin_users for this one column.
CREATE OR REPLACE FUNCTION set_my_avatar_url(p_avatar_url text) RETURNS void AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
BEGIN
  IF v_portal_id IS NULL AND v_admin_id IS NULL THEN
    RAISE EXCEPTION 'login required';
  END IF;
  IF v_portal_id IS NOT NULL THEN
    UPDATE portal_users SET avatar_url = p_avatar_url WHERE id = v_portal_id;
  ELSE
    UPDATE admin_users SET avatar_url = p_avatar_url WHERE id = v_admin_id;
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION set_my_avatar_url(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION set_my_avatar_url(text) TO authenticated;

-- get_chat_messages gains sender_avatar_url, reply_to_sender_avatar_url,
-- and an avatar_url key inside each mention's jsonb object.
DROP FUNCTION IF EXISTS get_chat_messages(uuid, int);
CREATE OR REPLACE FUNCTION get_chat_messages(p_group_id uuid, p_limit int DEFAULT 200)
RETURNS TABLE (
  id uuid, body text, created_at timestamptz, sender_portal_user_id uuid, sender_admin_user_id uuid, sender_name varchar,
  is_deleted boolean, reactions jsonb, kind varchar, attachment_path text, attachment_duration_seconds int,
  reply_to_message_id uuid, reply_to_body text, reply_to_sender_name varchar, seen boolean, mentions jsonb,
  sender_avatar_url text, reply_to_sender_avatar_url text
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
        SELECT jsonb_agg(jsonb_build_object(
          'id', COALESCE(mn.mentioned_portal_user_id, mn.mentioned_admin_user_id),
          'name', resolve_chat_sender_name(mn.mentioned_portal_user_id, mn.mentioned_admin_user_id),
          'avatar_url', resolve_chat_sender_avatar(mn.mentioned_portal_user_id, mn.mentioned_admin_user_id)
        ))
        FROM chat_mentions mn WHERE mn.message_id = cm.id
      ), '[]'::jsonb),
      resolve_chat_sender_avatar(cm.sender_portal_user_id, cm.sender_admin_user_id),
      resolve_chat_sender_avatar(rt.sender_portal_user_id, rt.sender_admin_user_id)
    FROM chat_messages cm
    LEFT JOIN chat_messages rt ON rt.id = cm.reply_to_message_id
    WHERE cm.group_id = p_group_id ORDER BY cm.created_at ASC LIMIT p_limit;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION get_chat_messages(uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION get_chat_messages(uuid, int) TO authenticated;

-- list_my_dms gains other_avatar_url.
DROP FUNCTION IF EXISTS list_my_dms();
CREATE OR REPLACE FUNCTION list_my_dms() RETURNS TABLE (
  group_id uuid, other_name varchar, last_body text, last_kind varchar, last_created_at timestamptz, unread boolean, other_avatar_url text
) AS $$
DECLARE
  v_my_portal_id uuid := current_portal_user_id();
  v_my_committee_id uuid := current_committee_admin_id();
BEGIN
  IF v_my_portal_id IS NULL AND v_my_committee_id IS NULL THEN RETURN; END IF;

  RETURN QUERY
    SELECT
      g.id,
      resolve_chat_sender_name(other.portal_user_id, other.admin_user_id),
      lm.body, lm.kind, lm.created_at,
      COALESCE(lm.created_at > (
        SELECT rm.last_read_at FROM chat_read_marks rm WHERE rm.thread_type = 'chat_group' AND rm.thread_ref_id = g.id
          AND (rm.portal_user_id = v_my_portal_id OR rm.admin_user_id = v_my_committee_id)
      ), lm.created_at IS NOT NULL),
      resolve_chat_sender_avatar(other.portal_user_id, other.admin_user_id)
    FROM chat_group_members me
    JOIN chat_group_members other ON other.group_id = me.group_id AND other.id <> me.id
    JOIN chat_groups g ON g.id = me.group_id AND g.kind = 'dm'
    LEFT JOIN LATERAL (
      SELECT body, kind, created_at FROM chat_messages cm WHERE cm.group_id = g.id ORDER BY cm.created_at DESC LIMIT 1
    ) lm ON true
    WHERE me.portal_user_id = v_my_portal_id OR me.admin_user_id = v_my_committee_id
    ORDER BY lm.created_at DESC NULLS LAST;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION list_my_dms() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION list_my_dms() TO authenticated;

-- list_chat_group_members gains avatar_url.
DROP FUNCTION IF EXISTS list_chat_group_members(uuid);
CREATE OR REPLACE FUNCTION list_chat_group_members(p_group_id uuid) RETURNS TABLE (
  portal_user_id uuid, admin_user_id uuid, name varchar, is_admin boolean, avatar_url text
) AS $$
BEGIN
  IF NOT chat_dm_member(p_group_id) THEN RAISE EXCEPTION 'not a member of this group'; END IF;
  RETURN QUERY
    SELECT m.portal_user_id, m.admin_user_id, resolve_chat_sender_name(m.portal_user_id, m.admin_user_id), m.is_admin,
      resolve_chat_sender_avatar(m.portal_user_id, m.admin_user_id)
    FROM chat_group_members m WHERE m.group_id = p_group_id
    ORDER BY m.is_admin DESC, m.created_at ASC;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION list_chat_group_members(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION list_chat_group_members(uuid) TO authenticated;

-- search_people_to_message gains avatar_url on both UNION branches.
DROP FUNCTION IF EXISTS search_people_to_message(varchar);
CREATE OR REPLACE FUNCTION search_people_to_message(p_query varchar) RETURNS TABLE (id uuid, name varchar, is_portal boolean, avatar_url text) AS $$
DECLARE
  v_tenant_id uuid := my_tenant_id();
  v_my_portal_id uuid := current_portal_user_id();
  v_my_committee_id uuid := current_committee_admin_id();
BEGIN
  IF v_tenant_id IS NULL THEN RETURN; END IF;

  RETURN QUERY
    SELECT * FROM (
      SELECT p.id AS id, p.full_name AS name, true AS is_portal, p.avatar_url AS avatar_url FROM portal_users p
      WHERE p.tenant_id = v_tenant_id AND p.is_active = true AND p.id IS DISTINCT FROM v_my_portal_id
        AND (p_query = '' OR p.full_name ILIKE '%' || p_query || '%')
      UNION ALL
      SELECT a.id AS id, a.full_name AS name, false AS is_portal, a.avatar_url AS avatar_url FROM admin_users a
      WHERE a.tenant_id = v_tenant_id AND a.is_active = true AND a.id IS DISTINCT FROM v_my_committee_id
        AND (p_query = '' OR a.full_name ILIKE '%' || p_query || '%')
    ) matches
    ORDER BY name LIMIT 15;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION search_people_to_message(varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION search_people_to_message(varchar) TO authenticated;

-- search_chat_members gains avatar_url on all 3 branches.
DROP FUNCTION IF EXISTS search_chat_members(uuid, varchar);
CREATE OR REPLACE FUNCTION search_chat_members(p_group_id uuid, p_query varchar) RETURNS TABLE (id uuid, name varchar, is_portal boolean, avatar_url text) AS $$
DECLARE v_group chat_groups;
BEGIN
  SELECT * INTO v_group FROM chat_groups WHERE chat_groups.id = p_group_id;
  IF NOT FOUND OR v_group.tenant_id IS DISTINCT FROM my_tenant_id() THEN
    RETURN;
  END IF;

  IF v_group.kind = 'general' THEN
    RETURN QUERY
      SELECT p.id, p.full_name, true, p.avatar_url FROM portal_users p
      WHERE p.tenant_id = v_group.tenant_id AND p.is_active = true
        AND (p_query = '' OR p.full_name ILIKE '%' || p_query || '%')
      ORDER BY p.full_name LIMIT 10;
  ELSIF v_group.kind = 'committee' THEN
    RETURN QUERY
      SELECT a.id, a.full_name, false, a.avatar_url FROM admin_users a
      WHERE a.tenant_id = v_group.tenant_id AND a.is_active = true
        AND (p_query = '' OR a.full_name ILIKE '%' || p_query || '%')
      ORDER BY a.full_name LIMIT 10;
  ELSIF v_group.kind = 'custom' THEN
    RETURN QUERY
      SELECT p.id, p.full_name, true, p.avatar_url FROM chat_group_members m JOIN portal_users p ON p.id = m.portal_user_id
      WHERE m.group_id = p_group_id AND p.is_active = true
        AND (p_query = '' OR p.full_name ILIKE '%' || p_query || '%')
      UNION ALL
      SELECT a.id, a.full_name, false, a.avatar_url FROM chat_group_members m JOIN admin_users a ON a.id = m.admin_user_id
      WHERE m.group_id = p_group_id AND a.is_active = true
        AND (p_query = '' OR a.full_name ILIKE '%' || p_query || '%')
      ORDER BY name LIMIT 10;
  END IF;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION search_chat_members(uuid, varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION search_chat_members(uuid, varchar) TO authenticated;

-- match_contacts_bulk gains avatar_url on both branches.
DROP FUNCTION IF EXISTS match_contacts_bulk(text[]);
CREATE OR REPLACE FUNCTION match_contacts_bulk(p_hashes text[]) RETURNS TABLE (
  hash text, user_id uuid, name varchar, is_portal boolean, avatar_url text
) AS $$
DECLARE
  v_tenant_id uuid := my_tenant_id();
  v_my_portal_id uuid := current_portal_user_id();
  v_my_committee_id uuid := current_committee_admin_id();
BEGIN
  IF v_tenant_id IS NULL OR p_hashes IS NULL THEN RETURN; END IF;

  RETURN QUERY
    SELECT p.mobile_core_hash::text, p.id, p.full_name, true, p.avatar_url
    FROM portal_users p
    WHERE p.tenant_id = v_tenant_id AND p.is_active = true AND p.auth_user_id IS NOT NULL
      AND p.id IS DISTINCT FROM v_my_portal_id
      AND p.mobile_core_hash = ANY(p_hashes)
    UNION ALL
    SELECT a.mobile_core_hash::text, a.id, a.full_name, false, a.avatar_url
    FROM admin_users a
    WHERE a.tenant_id = v_tenant_id AND a.is_active = true
      AND a.id IS DISTINCT FROM v_my_committee_id
      AND a.mobile_core_hash = ANY(p_hashes);
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION match_contacts_bulk(text[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION match_contacts_bulk(text[]) TO authenticated;
