-- GupShup Settings additions: a central "Blocked accounts" list (Privacy
-- sub-page) and per-category (Messages / Groups / Calls) notification
-- on-off preferences, mirroring WhatsApp's Settings layout at the
-- user's request.

-- 1. Blocked accounts list -----------------------------------------------
-- chat_blocks + chat_person_blocked_by_me already exist (1072); this is
-- just the first place anything reads "all of my blocks" rather than
-- "is this one person blocked", so the Privacy page can list them.
CREATE OR REPLACE FUNCTION list_my_blocked_people()
RETURNS TABLE (
  blocked_portal_user_id uuid, blocked_admin_user_id uuid,
  name varchar, avatar_url text, blocked_at timestamptz
) AS $$
  SELECT b.blocked_portal_user_id, b.blocked_admin_user_id,
    resolve_chat_sender_name(b.blocked_portal_user_id, b.blocked_admin_user_id),
    resolve_chat_sender_avatar(b.blocked_portal_user_id, b.blocked_admin_user_id),
    b.created_at
  FROM chat_blocks b
  WHERE b.blocker_portal_user_id = current_portal_user_id() OR b.blocker_admin_user_id = current_committee_admin_id()
  ORDER BY b.created_at DESC;
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION list_my_blocked_people() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION list_my_blocked_people() TO authenticated;

-- 2. Per-category notification preferences --------------------------------
-- WhatsApp's Messages / Groups / Calls split. "Messages" = a dm chat,
-- "Groups" = a custom/village/committee chat -- notify_gupshup_push below
-- derives which one a given push belongs to from the link it already
-- builds (every call site already passes a /chats/dm/... or
-- /chats/groups|village|committee/... link), so no existing call site
-- needs to change. Device-level tone selection lives client-side
-- (there's no server reason to know it); this table only has to answer
-- "should this category page this person at all".
CREATE TABLE IF NOT EXISTS gupshup_notification_prefs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  messages_enabled boolean NOT NULL DEFAULT true,
  groups_enabled boolean NOT NULL DEFAULT true,
  calls_enabled boolean NOT NULL DEFAULT true,
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((portal_user_id IS NOT NULL) <> (admin_user_id IS NOT NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS gupshup_notification_prefs_unique_portal ON gupshup_notification_prefs(portal_user_id) WHERE portal_user_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS gupshup_notification_prefs_unique_admin ON gupshup_notification_prefs(admin_user_id) WHERE admin_user_id IS NOT NULL;

ALTER TABLE gupshup_notification_prefs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS gupshup_notification_prefs_own ON gupshup_notification_prefs;
CREATE POLICY gupshup_notification_prefs_own ON gupshup_notification_prefs FOR ALL TO authenticated
  USING (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id())
  WITH CHECK (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id());

CREATE OR REPLACE FUNCTION get_my_notification_prefs()
RETURNS TABLE (messages_enabled boolean, groups_enabled boolean, calls_enabled boolean) AS $$
  SELECT COALESCE(p.messages_enabled, true), COALESCE(p.groups_enabled, true), COALESCE(p.calls_enabled, true)
  FROM (SELECT 1) dummy
  LEFT JOIN gupshup_notification_prefs p
    ON p.portal_user_id = current_portal_user_id() OR p.admin_user_id = current_committee_admin_id();
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION get_my_notification_prefs() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION get_my_notification_prefs() TO authenticated;

CREATE OR REPLACE FUNCTION set_my_notification_pref(p_category varchar, p_enabled boolean) RETURNS void AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
  v_updated int;
BEGIN
  IF v_portal_id IS NULL AND v_admin_id IS NULL THEN RAISE EXCEPTION 'not authorized'; END IF;
  IF p_category NOT IN ('messages', 'groups', 'calls') THEN RAISE EXCEPTION 'unknown notification category'; END IF;

  -- Two different partial unique indexes (one per owner column) can't
  -- both be named as a single ON CONFLICT target, so this upserts by
  -- hand instead: update-then-insert-if-nothing-updated, the same
  -- owner-column OR pattern used throughout this schema (e.g.
  -- block_chat_person).
  UPDATE gupshup_notification_prefs SET
    messages_enabled = CASE WHEN p_category = 'messages' THEN p_enabled ELSE messages_enabled END,
    groups_enabled = CASE WHEN p_category = 'groups' THEN p_enabled ELSE groups_enabled END,
    calls_enabled = CASE WHEN p_category = 'calls' THEN p_enabled ELSE calls_enabled END,
    updated_at = now()
  WHERE portal_user_id = v_portal_id OR admin_user_id = v_admin_id;
  GET DIAGNOSTICS v_updated = ROW_COUNT;

  IF v_updated = 0 THEN
    INSERT INTO gupshup_notification_prefs (portal_user_id, admin_user_id, messages_enabled, groups_enabled, calls_enabled)
    VALUES (
      v_portal_id, v_admin_id,
      CASE WHEN p_category = 'messages' THEN p_enabled ELSE true END,
      CASE WHEN p_category = 'groups' THEN p_enabled ELSE true END,
      CASE WHEN p_category = 'calls' THEN p_enabled ELSE true END
    );
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION set_my_notification_pref(varchar, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION set_my_notification_pref(varchar, boolean) TO authenticated;

-- notify_gupshup_push now honors these prefs -- a disabled category is a
-- true no-op (no gupshup_notifications row at all, so no push, same as
-- the existing per-thread mute check callers already do before calling
-- this). Category is derived from p_link/p_event_type rather than adding
-- a new parameter, so none of the ~9 existing call sites across prior
-- migrations need to change.
CREATE OR REPLACE FUNCTION notify_gupshup_push(
  p_tenant_id uuid, p_portal_user_id uuid, p_admin_user_id uuid,
  p_title varchar, p_body text, p_link text, p_event_type varchar DEFAULT 'chat_message'
) RETURNS void AS $$
DECLARE
  v_category varchar;
  v_enabled boolean;
BEGIN
  v_category := CASE
    WHEN p_event_type = 'call' THEN 'calls'
    WHEN p_link LIKE '/chats/dm/%' THEN 'messages'
    ELSE 'groups'
  END;

  SELECT CASE v_category
    WHEN 'calls' THEN COALESCE(p.calls_enabled, true)
    WHEN 'messages' THEN COALESCE(p.messages_enabled, true)
    ELSE COALESCE(p.groups_enabled, true)
  END INTO v_enabled
  FROM (SELECT 1) dummy
  LEFT JOIN gupshup_notification_prefs p
    ON (p_portal_user_id IS NOT NULL AND p.portal_user_id = p_portal_user_id) OR (p_admin_user_id IS NOT NULL AND p.admin_user_id = p_admin_user_id);

  IF NOT COALESCE(v_enabled, true) THEN RETURN; END IF;

  INSERT INTO gupshup_notifications (tenant_id, portal_user_id, admin_user_id, title, body, link, event_type)
  VALUES (p_tenant_id, p_portal_user_id, p_admin_user_id, p_title, p_body, p_link, p_event_type);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION notify_gupshup_push(uuid, uuid, uuid, varchar, text, text, varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION notify_gupshup_push(uuid, uuid, uuid, varchar, text, text, varchar) TO authenticated;
