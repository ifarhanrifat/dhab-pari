-- Real ask, 2026-12-10: committee notices (ilan) had no notification
-- mechanism at all -- purely a passive belt/notice-board item. Adding
-- a real opt-in push, same shape as notify_weather_alerts/
-- notify_general_appeals.
ALTER TABLE portal_users ADD COLUMN IF NOT EXISTS notify_committee_notices boolean NOT NULL DEFAULT true;

CREATE OR REPLACE FUNCTION notify_committee_note(p_note_id uuid) RETURNS void AS $$
DECLARE
  n committee_notes%ROWTYPE;
BEGIN
  IF current_admin_role() NOT IN ('super_admin', 'admin') THEN
    RAISE EXCEPTION 'You do not have permission to notify this note' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO n FROM committee_notes WHERE id = p_note_id;
  IF NOT FOUND OR NOT n.is_published THEN RAISE EXCEPTION 'Note not found or not published' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  SELECT u.id, 'committee_note', 'کمیٹی اعلان', n.body_ur, '/notice-board'
    FROM portal_users u
   WHERE u.tenant_id = n.tenant_id AND u.is_active = true AND u.notify_committee_notices = true AND u.auth_user_id IS NOT NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION notify_committee_note(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION notify_committee_note(uuid) TO authenticated;
