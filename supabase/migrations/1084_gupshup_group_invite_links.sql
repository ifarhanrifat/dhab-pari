-- Shareable invite links for custom GupShup groups, mirroring WhatsApp's
-- "share group invite" -- today the only way into a custom group is an
-- admin manually adding people one at a time via search.

ALTER TABLE chat_groups ADD COLUMN IF NOT EXISTS invite_code varchar UNIQUE;

-- Returns the group's existing invite code, minting one on first use.
CREATE OR REPLACE FUNCTION get_or_create_group_invite_code(p_group_id uuid) RETURNS varchar AS $$
DECLARE
  v_code varchar;
BEGIN
  IF NOT chat_group_admin(p_group_id) THEN RAISE EXCEPTION 'only a group admin can share an invite link'; END IF;
  SELECT invite_code INTO v_code FROM chat_groups WHERE id = p_group_id AND kind = 'custom';
  IF v_code IS NULL THEN
    LOOP
      v_code := encode(gen_random_bytes(6), 'hex');
      BEGIN
        UPDATE chat_groups SET invite_code = v_code WHERE id = p_group_id AND kind = 'custom';
        EXIT;
      EXCEPTION WHEN unique_violation THEN
        -- extremely unlikely collision -- loop and mint a new one
      END;
    END LOOP;
  END IF;
  IF v_code IS NULL THEN RAISE EXCEPTION 'group not found'; END IF;
  RETURN v_code;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Invalidates any previously shared link (e.g. it leaked) and mints a
-- fresh one.
CREATE OR REPLACE FUNCTION regenerate_group_invite_code(p_group_id uuid) RETURNS varchar AS $$
DECLARE
  v_code varchar;
  v_found boolean;
BEGIN
  IF NOT chat_group_admin(p_group_id) THEN RAISE EXCEPTION 'only a group admin can reset the invite link'; END IF;
  LOOP
    v_code := encode(gen_random_bytes(6), 'hex');
    BEGIN
      UPDATE chat_groups SET invite_code = v_code WHERE id = p_group_id AND kind = 'custom';
      v_found := FOUND;
      EXIT;
    EXCEPTION WHEN unique_violation THEN
    END;
  END LOOP;
  IF NOT v_found THEN RAISE EXCEPTION 'group not found'; END IF;
  RETURN v_code;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Lets someone who isn't a member yet see what they're about to join --
-- chat_groups_read requires membership for 'custom' groups, so this has
-- to run as SECURITY DEFINER rather than go through RLS.
CREATE OR REPLACE FUNCTION preview_group_invite(p_invite_code varchar) RETURNS TABLE(
  group_id uuid, name varchar, avatar_url text, description text, member_count bigint, already_member boolean
) AS $$
  SELECT g.id, g.name, g.avatar_url, g.description,
    (SELECT count(*) FROM chat_group_members m WHERE m.group_id = g.id),
    chat_dm_member(g.id)
  FROM chat_groups g WHERE g.invite_code = p_invite_code AND g.kind = 'custom';
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION join_group_via_invite(p_invite_code varchar) RETURNS uuid AS $$
DECLARE
  v_group_id uuid;
  v_tenant_id uuid;
  v_my_portal uuid := current_portal_user_id();
  v_my_committee uuid := current_committee_admin_id();
BEGIN
  SELECT id, tenant_id INTO v_group_id, v_tenant_id FROM chat_groups WHERE invite_code = p_invite_code AND kind = 'custom';
  IF v_group_id IS NULL THEN RAISE EXCEPTION 'this invite link is invalid or has expired'; END IF;
  IF v_my_portal IS NULL AND v_my_committee IS NULL THEN RAISE EXCEPTION 'no account linked'; END IF;

  IF v_my_portal IS NOT NULL AND NOT EXISTS (SELECT 1 FROM portal_users WHERE id = v_my_portal AND tenant_id = v_tenant_id) THEN
    RAISE EXCEPTION 'this invite is for a different village';
  END IF;
  IF v_my_committee IS NOT NULL AND NOT EXISTS (SELECT 1 FROM admin_users WHERE id = v_my_committee AND tenant_id = v_tenant_id) THEN
    RAISE EXCEPTION 'this invite is for a different village';
  END IF;

  INSERT INTO chat_group_members (group_id, portal_user_id, admin_user_id, is_admin)
    VALUES (v_group_id, v_my_portal, v_my_committee, false)
    ON CONFLICT DO NOTHING;
  RETURN v_group_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION get_or_create_group_invite_code(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION regenerate_group_invite_code(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION preview_group_invite(varchar) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION join_group_via_invite(varchar) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION get_or_create_group_invite_code(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION regenerate_group_invite_code(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION preview_group_invite(varchar) TO authenticated;
GRANT EXECUTE ON FUNCTION join_group_via_invite(varchar) TO authenticated;
