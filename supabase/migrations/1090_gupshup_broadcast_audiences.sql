-- Reusable, named broadcast audiences, modeled on WhatsApp Business's
-- own broadcast tool rather than plain WhatsApp's one-off manual
-- lists: a saved audience can be "all members of group X", "all
-- residents", "people I haven't messaged in N days", or a hand-picked
-- list -- built once, reused across future broadcasts. Membership for
-- the dynamic kinds (group/all_residents/inactive_chats) is always
-- computed live at read time, never frozen -- simpler to reason about
-- than a snapshot, and never goes stale (e.g. broadcasting to someone
-- who left the group).

CREATE TABLE chat_broadcast_audiences (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  owner_portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  owner_admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  name varchar NOT NULL,
  kind varchar NOT NULL CHECK (kind IN ('group', 'all_residents', 'inactive_chats', 'manual')),
  source_group_id uuid REFERENCES chat_groups(id) ON DELETE CASCADE,
  inactive_days int,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((owner_portal_user_id IS NOT NULL) <> (owner_admin_user_id IS NOT NULL)),
  CHECK (kind != 'group' OR source_group_id IS NOT NULL),
  CHECK (kind != 'inactive_chats' OR inactive_days IS NOT NULL)
);

CREATE INDEX idx_broadcast_audiences_owner ON chat_broadcast_audiences (tenant_id, owner_portal_user_id, owner_admin_user_id);

ALTER TABLE chat_broadcast_audiences ENABLE ROW LEVEL SECURITY;
CREATE POLICY chat_broadcast_audiences_owner ON chat_broadcast_audiences
  FOR SELECT USING (owner_portal_user_id = current_portal_user_id() OR owner_admin_user_id = current_committee_admin_id());

-- Only ever populated for kind = 'manual' -- the other kinds compute
-- their membership live from the tables they already describe.
CREATE TABLE chat_broadcast_audience_members (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  audience_id uuid NOT NULL REFERENCES chat_broadcast_audiences(id) ON DELETE CASCADE,
  portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  CHECK ((portal_user_id IS NOT NULL) <> (admin_user_id IS NOT NULL))
);
CREATE UNIQUE INDEX idx_broadcast_audience_members_portal ON chat_broadcast_audience_members (audience_id, portal_user_id) WHERE portal_user_id IS NOT NULL;
CREATE UNIQUE INDEX idx_broadcast_audience_members_admin ON chat_broadcast_audience_members (audience_id, admin_user_id) WHERE admin_user_id IS NOT NULL;

ALTER TABLE chat_broadcast_audience_members ENABLE ROW LEVEL SECURITY;
CREATE POLICY chat_broadcast_audience_members_owner ON chat_broadcast_audience_members
  FOR SELECT USING (EXISTS (
    SELECT 1 FROM chat_broadcast_audiences a WHERE a.id = audience_id
      AND (a.owner_portal_user_id = current_portal_user_id() OR a.owner_admin_user_id = current_committee_admin_id())
  ));

-- "Suggested audiences" -- live, unsaved candidates always on offer:
-- one row per group the caller administers, plus "all residents" and
-- "inactive chats" (fixed 30-day default; adjustable only by building
-- a named inactive_chats audience with a different value).
CREATE OR REPLACE FUNCTION list_broadcast_audience_candidates()
RETURNS TABLE (kind varchar, source_group_id uuid, name varchar, recipient_count bigint, inactive_days int) AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
  v_tenant_id uuid := my_tenant_id();
BEGIN
  IF NOT is_any_group_admin() THEN RAISE EXCEPTION 'only a group admin can create a broadcast audience'; END IF;
  IF v_tenant_id IS NULL THEN RETURN; END IF;

  RETURN QUERY
    SELECT 'group'::varchar, g.id, g.name,
      (SELECT count(*) FROM chat_group_members m WHERE m.group_id = g.id
        AND NOT ((m.portal_user_id IS NOT NULL AND m.portal_user_id = v_portal_id) OR (m.admin_user_id IS NOT NULL AND m.admin_user_id = v_admin_id))),
      NULL::int
    FROM chat_groups g
    JOIN chat_group_members m ON m.group_id = g.id AND m.is_admin = true
      AND ((m.portal_user_id IS NOT NULL AND m.portal_user_id = v_portal_id) OR (m.admin_user_id IS NOT NULL AND m.admin_user_id = v_admin_id))
    WHERE g.kind = 'custom' AND g.tenant_id = v_tenant_id;

  RETURN QUERY
    SELECT 'all_residents'::varchar, NULL::uuid, 'All residents'::varchar,
      (SELECT count(*) FROM portal_users p WHERE p.tenant_id = v_tenant_id AND p.is_active = true AND p.id IS DISTINCT FROM v_portal_id),
      NULL::int;

  RETURN QUERY
    SELECT 'inactive_chats'::varchar, NULL::uuid, 'Inactive chats'::varchar,
      (SELECT count(*) FROM (
        SELECT mine.group_id FROM chat_group_members mine
        JOIN chat_groups g2 ON g2.id = mine.group_id AND g2.kind = 'dm'
        WHERE ((mine.portal_user_id IS NOT NULL AND mine.portal_user_id = v_portal_id) OR (mine.admin_user_id IS NOT NULL AND mine.admin_user_id = v_admin_id))
          AND NOT EXISTS (SELECT 1 FROM chat_messages cm WHERE cm.group_id = mine.group_id AND cm.created_at > now() - interval '30 days')
      ) inactive),
      30;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION list_broadcast_audience_candidates() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION list_broadcast_audience_candidates() TO authenticated;

-- "Existing audiences" -- previously saved, reusable.
CREATE OR REPLACE FUNCTION list_my_saved_broadcast_audiences()
RETURNS TABLE (id uuid, kind varchar, name varchar, recipient_count bigint, created_at timestamptz) AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
BEGIN
  RETURN QUERY
    SELECT a.id, a.kind, a.name,
      CASE a.kind
        WHEN 'manual' THEN (SELECT count(*) FROM chat_broadcast_audience_members mem WHERE mem.audience_id = a.id)
        WHEN 'group' THEN (SELECT count(*) FROM chat_group_members m WHERE m.group_id = a.source_group_id
          AND NOT ((m.portal_user_id IS NOT NULL AND m.portal_user_id = v_portal_id) OR (m.admin_user_id IS NOT NULL AND m.admin_user_id = v_admin_id)))
        WHEN 'all_residents' THEN (SELECT count(*) FROM portal_users p WHERE p.tenant_id = a.tenant_id AND p.is_active = true AND p.id IS DISTINCT FROM v_portal_id)
        WHEN 'inactive_chats' THEN (SELECT count(*) FROM (
          SELECT mine.group_id FROM chat_group_members mine
          JOIN chat_groups g2 ON g2.id = mine.group_id AND g2.kind = 'dm'
          WHERE ((mine.portal_user_id IS NOT NULL AND mine.portal_user_id = v_portal_id) OR (mine.admin_user_id IS NOT NULL AND mine.admin_user_id = v_admin_id))
            AND NOT EXISTS (SELECT 1 FROM chat_messages cm WHERE cm.group_id = mine.group_id AND cm.created_at > now() - make_interval(days => a.inactive_days))
        ) inactive)
      END,
      a.created_at
    FROM chat_broadcast_audiences a
    WHERE a.owner_portal_user_id = v_portal_id OR a.owner_admin_user_id = v_admin_id
    ORDER BY a.created_at DESC;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION list_my_saved_broadcast_audiences() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION list_my_saved_broadcast_audiences() TO authenticated;

CREATE OR REPLACE FUNCTION create_broadcast_audience(
  p_name varchar, p_kind varchar, p_source_group_id uuid DEFAULT NULL, p_inactive_days int DEFAULT NULL,
  p_member_portal_ids uuid[] DEFAULT NULL, p_member_admin_ids uuid[] DEFAULT NULL
) RETURNS uuid AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
  v_tenant_id uuid := my_tenant_id();
  v_id uuid;
  v_pid uuid;
  v_aid uuid;
BEGIN
  IF NOT is_any_group_admin() THEN RAISE EXCEPTION 'only a group admin can create a broadcast audience'; END IF;
  IF v_tenant_id IS NULL THEN RAISE EXCEPTION 'no tenant context'; END IF;
  IF p_kind NOT IN ('group', 'all_residents', 'inactive_chats', 'manual') THEN RAISE EXCEPTION 'unknown audience kind'; END IF;
  IF char_length(trim(COALESCE(p_name, ''))) < 1 THEN RAISE EXCEPTION 'name required'; END IF;

  IF p_kind = 'group' THEN
    IF p_source_group_id IS NULL OR NOT chat_group_admin(p_source_group_id) THEN
      RAISE EXCEPTION 'you must be an admin of the source group';
    END IF;
  ELSIF p_kind = 'inactive_chats' THEN
    IF p_inactive_days IS NULL OR p_inactive_days < 1 THEN RAISE EXCEPTION 'inactive_days must be positive'; END IF;
  ELSIF p_kind = 'manual' THEN
    IF (COALESCE(array_length(p_member_portal_ids, 1), 0) + COALESCE(array_length(p_member_admin_ids, 1), 0)) < 1 THEN
      RAISE EXCEPTION 'at least one recipient is required';
    END IF;
  END IF;

  INSERT INTO chat_broadcast_audiences (tenant_id, owner_portal_user_id, owner_admin_user_id, name, kind, source_group_id, inactive_days)
  VALUES (
    v_tenant_id,
    CASE WHEN v_portal_id IS NOT NULL THEN v_portal_id END,
    CASE WHEN v_portal_id IS NULL THEN v_admin_id END,
    trim(p_name), p_kind,
    CASE WHEN p_kind = 'group' THEN p_source_group_id END,
    CASE WHEN p_kind = 'inactive_chats' THEN p_inactive_days END
  )
  RETURNING id INTO v_id;

  IF p_kind = 'manual' THEN
    IF p_member_portal_ids IS NOT NULL THEN
      FOREACH v_pid IN ARRAY p_member_portal_ids LOOP
        IF v_pid IS NULL THEN CONTINUE; END IF;
        INSERT INTO chat_broadcast_audience_members (audience_id, portal_user_id) VALUES (v_id, v_pid) ON CONFLICT DO NOTHING;
      END LOOP;
    END IF;
    IF p_member_admin_ids IS NOT NULL THEN
      FOREACH v_aid IN ARRAY p_member_admin_ids LOOP
        IF v_aid IS NULL THEN CONTINUE; END IF;
        INSERT INTO chat_broadcast_audience_members (audience_id, admin_user_id) VALUES (v_id, v_aid) ON CONFLICT DO NOTHING;
      END LOOP;
    END IF;
  END IF;

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION create_broadcast_audience(varchar, varchar, uuid, int, uuid[], uuid[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION create_broadcast_audience(varchar, varchar, uuid, int, uuid[], uuid[]) TO authenticated;

CREATE OR REPLACE FUNCTION get_broadcast_audience_recipients(p_audience_id uuid)
RETURNS TABLE (id uuid, name varchar, is_portal boolean, avatar_url text) AS $$
DECLARE
  v_audience chat_broadcast_audiences;
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
BEGIN
  SELECT * INTO v_audience FROM chat_broadcast_audiences
  WHERE chat_broadcast_audiences.id = p_audience_id
    AND (owner_portal_user_id = v_portal_id OR owner_admin_user_id = v_admin_id);
  IF NOT FOUND THEN RAISE EXCEPTION 'audience not found'; END IF;

  IF v_audience.kind = 'group' THEN
    IF NOT chat_group_admin(v_audience.source_group_id) THEN RAISE EXCEPTION 'you are no longer an admin of this group'; END IF;
    RETURN QUERY
      SELECT COALESCE(m.portal_user_id, m.admin_user_id), resolve_chat_sender_name(m.portal_user_id, m.admin_user_id),
        m.portal_user_id IS NOT NULL, resolve_chat_sender_avatar(m.portal_user_id, m.admin_user_id)
      FROM chat_group_members m
      WHERE m.group_id = v_audience.source_group_id
        AND NOT ((m.portal_user_id IS NOT NULL AND m.portal_user_id = v_portal_id) OR (m.admin_user_id IS NOT NULL AND m.admin_user_id = v_admin_id));

  ELSIF v_audience.kind = 'all_residents' THEN
    RETURN QUERY
      SELECT p.id, p.full_name, true, p.avatar_url
      FROM portal_users p WHERE p.tenant_id = v_audience.tenant_id AND p.is_active = true AND p.id IS DISTINCT FROM v_portal_id;

  ELSIF v_audience.kind = 'inactive_chats' THEN
    RETURN QUERY
      SELECT COALESCE(other.portal_user_id, other.admin_user_id), resolve_chat_sender_name(other.portal_user_id, other.admin_user_id),
        other.portal_user_id IS NOT NULL, resolve_chat_sender_avatar(other.portal_user_id, other.admin_user_id)
      FROM chat_group_members mine
      JOIN chat_groups g ON g.id = mine.group_id AND g.kind = 'dm'
      JOIN chat_group_members other ON other.group_id = mine.group_id
        AND NOT ((other.portal_user_id IS NOT NULL AND other.portal_user_id = v_portal_id) OR (other.admin_user_id IS NOT NULL AND other.admin_user_id = v_admin_id))
      WHERE ((mine.portal_user_id IS NOT NULL AND mine.portal_user_id = v_portal_id) OR (mine.admin_user_id IS NOT NULL AND mine.admin_user_id = v_admin_id))
        AND NOT EXISTS (
          SELECT 1 FROM chat_messages cm WHERE cm.group_id = mine.group_id AND cm.created_at > now() - make_interval(days => v_audience.inactive_days)
        );

  ELSIF v_audience.kind = 'manual' THEN
    RETURN QUERY
      SELECT COALESCE(mem.portal_user_id, mem.admin_user_id), resolve_chat_sender_name(mem.portal_user_id, mem.admin_user_id),
        mem.portal_user_id IS NOT NULL, resolve_chat_sender_avatar(mem.portal_user_id, mem.admin_user_id)
      FROM chat_broadcast_audience_members mem WHERE mem.audience_id = p_audience_id;
  END IF;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION get_broadcast_audience_recipients(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION get_broadcast_audience_recipients(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION delete_broadcast_audience(p_audience_id uuid) RETURNS void AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
BEGIN
  DELETE FROM chat_broadcast_audiences
  WHERE id = p_audience_id AND (owner_portal_user_id = v_portal_id OR owner_admin_user_id = v_admin_id);
  IF NOT FOUND THEN RAISE EXCEPTION 'audience not found'; END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION delete_broadcast_audience(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION delete_broadcast_audience(uuid) TO authenticated;
