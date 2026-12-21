-- GupShup chat folders (WhatsApp's custom filter chips above the chat
-- list). Personal to each viewer, same ownership shape as
-- chat_thread_flags (pin/archive) and chat_folder_chats as a plain
-- membership join -- a chat can sit in any number of folders, a folder
-- can hold any number of chats.

CREATE TABLE chat_folders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  name varchar NOT NULL CHECK (char_length(trim(name)) BETWEEN 1 AND 40),
  "position" int NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((portal_user_id IS NOT NULL) <> (admin_user_id IS NOT NULL))
);

CREATE TABLE chat_folder_chats (
  folder_id uuid NOT NULL REFERENCES chat_folders(id) ON DELETE CASCADE,
  group_id uuid NOT NULL REFERENCES chat_groups(id) ON DELETE CASCADE,
  PRIMARY KEY (folder_id, group_id)
);

ALTER TABLE chat_folders ENABLE ROW LEVEL SECURITY;
ALTER TABLE chat_folder_chats ENABLE ROW LEVEL SECURITY;

CREATE POLICY chat_folders_self ON chat_folders FOR ALL
  USING (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id())
  WITH CHECK (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id());

CREATE POLICY chat_folder_chats_via_owner ON chat_folder_chats FOR ALL
  USING (EXISTS (SELECT 1 FROM chat_folders f WHERE f.id = folder_id AND (f.portal_user_id = current_portal_user_id() OR f.admin_user_id = current_committee_admin_id())))
  WITH CHECK (EXISTS (SELECT 1 FROM chat_folders f WHERE f.id = folder_id AND (f.portal_user_id = current_portal_user_id() OR f.admin_user_id = current_committee_admin_id())));

REVOKE ALL ON chat_folders, chat_folder_chats FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON chat_folders, chat_folder_chats TO authenticated;

CREATE FUNCTION list_my_chat_folders() RETURNS TABLE (id uuid, name varchar, "position" int, group_ids uuid[]) AS $$
  SELECT f.id, f.name, f.position, COALESCE(array_agg(fc.group_id) FILTER (WHERE fc.group_id IS NOT NULL), ARRAY[]::uuid[])
  FROM chat_folders f
  LEFT JOIN chat_folder_chats fc ON fc.folder_id = f.id
  WHERE f.portal_user_id = current_portal_user_id() OR f.admin_user_id = current_committee_admin_id()
  GROUP BY f.id, f.name, f.position
  ORDER BY f.position, f.created_at;
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

CREATE FUNCTION create_chat_folder(p_name varchar) RETURNS uuid AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
  v_id uuid;
  v_next_position int;
BEGIN
  IF v_portal_id IS NULL AND v_admin_id IS NULL THEN RAISE EXCEPTION 'not authorized'; END IF;
  SELECT COALESCE(MAX("position"), -1) + 1 INTO v_next_position FROM chat_folders
    WHERE portal_user_id = v_portal_id OR admin_user_id = v_admin_id;
  INSERT INTO chat_folders (portal_user_id, admin_user_id, name, "position")
  VALUES (v_portal_id, v_admin_id, trim(p_name), v_next_position)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE FUNCTION rename_chat_folder(p_folder_id uuid, p_name varchar) RETURNS void AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
BEGIN
  UPDATE chat_folders SET name = trim(p_name) WHERE id = p_folder_id
    AND (portal_user_id = v_portal_id OR admin_user_id = v_admin_id);
  IF NOT FOUND THEN RAISE EXCEPTION 'folder not found'; END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE FUNCTION delete_chat_folder(p_folder_id uuid) RETURNS void AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
BEGIN
  DELETE FROM chat_folders WHERE id = p_folder_id AND (portal_user_id = v_portal_id OR admin_user_id = v_admin_id);
  IF NOT FOUND THEN RAISE EXCEPTION 'folder not found'; END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE FUNCTION set_chat_in_folder(p_folder_id uuid, p_group_id uuid, p_in boolean) RETURNS void AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
BEGIN
  IF NOT EXISTS (SELECT 1 FROM chat_folders WHERE id = p_folder_id AND (portal_user_id = v_portal_id OR admin_user_id = v_admin_id)) THEN
    RAISE EXCEPTION 'folder not found';
  END IF;
  IF NOT chat_group_visible_to_me(p_group_id) THEN RAISE EXCEPTION 'chat not found'; END IF;
  IF p_in THEN
    INSERT INTO chat_folder_chats (folder_id, group_id) VALUES (p_folder_id, p_group_id) ON CONFLICT DO NOTHING;
  ELSE
    DELETE FROM chat_folder_chats WHERE folder_id = p_folder_id AND group_id = p_group_id;
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION list_my_chat_folders() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION create_chat_folder(varchar) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION rename_chat_folder(uuid, varchar) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION delete_chat_folder(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION set_chat_in_folder(uuid, uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION list_my_chat_folders() TO authenticated;
GRANT EXECUTE ON FUNCTION create_chat_folder(varchar) TO authenticated;
GRANT EXECUTE ON FUNCTION rename_chat_folder(uuid, varchar) TO authenticated;
GRANT EXECUTE ON FUNCTION delete_chat_folder(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION set_chat_in_folder(uuid, uuid, boolean) TO authenticated;
