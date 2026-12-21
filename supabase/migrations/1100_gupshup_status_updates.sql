-- GupShup Status (WhatsApp-style ephemeral updates): text or photo,
-- visible to the whole village for 24 hours, with per-viewer tracking
-- the poster alone can see (same privacy as WhatsApp's own Status).
--
-- Content is always plaintext, same precedent as call-log/poll/card
-- messages -- status is a village-wide broadcast concept by nature, not
-- a 1:1/E2EE one. Images reuse the existing public 'images' storage
-- bucket (the same one avatars already use) rather than chat_media's
-- private signed-path scheme, since status photos are openly
-- village-visible, not access-gated.
--
-- No cleanup cron: expired rows (expires_at <= now()) are simply
-- filtered out of every query, same as how appeals' own expiry works.
-- The table grows unboundedly over time -- a storage-hygiene decision
-- for later, not a correctness issue now.

CREATE TABLE status_updates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  kind varchar NOT NULL CHECK (kind IN ('text', 'image')),
  body text,
  background_color varchar,
  attachment_url text,
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL DEFAULT (now() + interval '24 hours'),
  CHECK ((portal_user_id IS NOT NULL) <> (admin_user_id IS NOT NULL)),
  CHECK (
    (kind = 'text' AND body IS NOT NULL AND char_length(trim(body)) BETWEEN 1 AND 700 AND attachment_url IS NULL)
    OR (kind = 'image' AND attachment_url IS NOT NULL AND (body IS NULL OR char_length(trim(body)) <= 700))
  )
);

CREATE INDEX status_updates_tenant_active_idx ON status_updates (tenant_id, expires_at);

ALTER TABLE status_updates ENABLE ROW LEVEL SECURITY;

-- Visible tenant-wide while active; the poster can still see (and
-- delete) their own after it expires.
CREATE POLICY status_updates_read ON status_updates FOR SELECT TO authenticated
  USING (
    tenant_id = my_tenant_id()
    AND (expires_at > now()
      OR (portal_user_id IS NOT NULL AND portal_user_id = current_portal_user_id())
      OR (admin_user_id IS NOT NULL AND admin_user_id = current_committee_admin_id()))
  );

REVOKE ALL ON status_updates FROM PUBLIC, anon;
GRANT SELECT ON status_updates TO authenticated;

CREATE TABLE status_views (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  status_id uuid NOT NULL REFERENCES status_updates(id) ON DELETE CASCADE,
  portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  viewed_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((portal_user_id IS NOT NULL) <> (admin_user_id IS NOT NULL))
);

-- Same XOR-safe uniqueness pattern as chat_poll_votes: a plain
-- multi-column UNIQUE wouldn't catch repeat views, since Postgres never
-- treats two NULLs as equal.
CREATE UNIQUE INDEX status_views_portal_uniq ON status_views (status_id, portal_user_id) WHERE portal_user_id IS NOT NULL;
CREATE UNIQUE INDEX status_views_admin_uniq ON status_views (status_id, admin_user_id) WHERE admin_user_id IS NOT NULL;

ALTER TABLE status_views ENABLE ROW LEVEL SECURITY;

-- Only the status's own poster can see who viewed it -- matches
-- WhatsApp's own privacy model for Status views.
CREATE POLICY status_views_poster_read ON status_views FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM status_updates s WHERE s.id = status_views.status_id
      AND ((s.portal_user_id IS NOT NULL AND s.portal_user_id = current_portal_user_id())
        OR (s.admin_user_id IS NOT NULL AND s.admin_user_id = current_committee_admin_id()))
  ));

REVOKE ALL ON status_views FROM PUBLIC, anon;
GRANT SELECT ON status_views TO authenticated;

CREATE FUNCTION post_status(p_kind varchar, p_body text DEFAULT NULL, p_background_color varchar DEFAULT NULL, p_attachment_url text DEFAULT NULL) RETURNS uuid AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
  v_id uuid;
BEGIN
  IF v_portal_id IS NULL AND v_admin_id IS NULL THEN RAISE EXCEPTION 'not authorized'; END IF;
  INSERT INTO status_updates (tenant_id, portal_user_id, admin_user_id, kind, body, background_color, attachment_url)
  VALUES (my_tenant_id(), v_portal_id, v_admin_id, p_kind, nullif(trim(coalesce(p_body, '')), ''), p_background_color, p_attachment_url)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- One row per active status, grouped/sorted by poster on the client;
-- viewed_by_me lets the UI distinguish seen/unseen rings per poster.
CREATE FUNCTION list_active_statuses() RETURNS TABLE (
  id uuid, poster_portal_user_id uuid, poster_admin_user_id uuid, poster_name varchar, poster_avatar_url text,
  kind varchar, body text, background_color varchar, attachment_url text,
  created_at timestamptz, expires_at timestamptz, is_mine boolean, viewed_by_me boolean
) AS $$
  SELECT s.id, s.portal_user_id, s.admin_user_id,
    resolve_chat_sender_name(s.portal_user_id, s.admin_user_id), resolve_chat_sender_avatar(s.portal_user_id, s.admin_user_id),
    s.kind, s.body, s.background_color, s.attachment_url, s.created_at, s.expires_at,
    (s.portal_user_id = current_portal_user_id() OR s.admin_user_id = current_committee_admin_id()),
    EXISTS (
      SELECT 1 FROM status_views v WHERE v.status_id = s.id
        AND ((current_portal_user_id() IS NOT NULL AND v.portal_user_id = current_portal_user_id())
          OR (current_committee_admin_id() IS NOT NULL AND v.admin_user_id = current_committee_admin_id()))
    )
  FROM status_updates s
  WHERE s.tenant_id = my_tenant_id() AND s.expires_at > now()
  ORDER BY s.created_at DESC;
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

CREATE FUNCTION mark_status_viewed(p_status_id uuid) RETURNS void AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
  v_status status_updates%ROWTYPE;
BEGIN
  IF v_portal_id IS NULL AND v_admin_id IS NULL THEN RAISE EXCEPTION 'not authorized'; END IF;
  SELECT * INTO v_status FROM status_updates WHERE id = p_status_id AND tenant_id = my_tenant_id() AND expires_at > now();
  IF NOT FOUND THEN RETURN; END IF;
  -- Viewing your own status never counts as a "view".
  IF (v_status.portal_user_id IS NOT NULL AND v_status.portal_user_id = v_portal_id)
    OR (v_status.admin_user_id IS NOT NULL AND v_status.admin_user_id = v_admin_id) THEN
    RETURN;
  END IF;
  INSERT INTO status_views (status_id, portal_user_id, admin_user_id) VALUES (p_status_id, v_portal_id, v_admin_id)
  ON CONFLICT DO NOTHING;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE FUNCTION get_status_viewers(p_status_id uuid) RETURNS TABLE (
  viewer_name varchar, viewer_avatar_url text, viewed_at timestamptz
) AS $$
  SELECT resolve_chat_sender_name(v.portal_user_id, v.admin_user_id), resolve_chat_sender_avatar(v.portal_user_id, v.admin_user_id), v.viewed_at
  FROM status_views v
  JOIN status_updates s ON s.id = v.status_id
  WHERE v.status_id = p_status_id
    AND ((s.portal_user_id IS NOT NULL AND s.portal_user_id = current_portal_user_id())
      OR (s.admin_user_id IS NOT NULL AND s.admin_user_id = current_committee_admin_id()))
  ORDER BY v.viewed_at DESC;
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

CREATE FUNCTION delete_status(p_status_id uuid) RETURNS void AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
BEGIN
  DELETE FROM status_updates WHERE id = p_status_id
    AND ((portal_user_id IS NOT NULL AND portal_user_id = v_portal_id) OR (admin_user_id IS NOT NULL AND admin_user_id = v_admin_id));
  IF NOT FOUND THEN RAISE EXCEPTION 'status not found'; END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION post_status(varchar, text, varchar, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION list_active_statuses() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION mark_status_viewed(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION get_status_viewers(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION delete_status(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION post_status(varchar, text, varchar, text) TO authenticated;
GRANT EXECUTE ON FUNCTION list_active_statuses() TO authenticated;
GRANT EXECUTE ON FUNCTION mark_status_viewed(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION get_status_viewers(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION delete_status(uuid) TO authenticated;
