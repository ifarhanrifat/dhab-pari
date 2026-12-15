-- 1060's set_my_avatar_url only wrote to the portal row when a caller had
-- both a portal and a committee identity (the "onboarded committee member
-- using their one real portal login" case this schema already supports
-- elsewhere). That left their committee-sent messages showing no avatar
-- even after setting one. Update both rows whenever both exist.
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
  END IF;
  IF v_admin_id IS NOT NULL THEN
    UPDATE admin_users SET avatar_url = p_avatar_url WHERE id = v_admin_id;
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
