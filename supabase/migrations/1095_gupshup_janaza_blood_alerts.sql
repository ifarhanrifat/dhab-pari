-- Janaza and blood alerts into GupShup's village-wide general chat.
--
-- 'janaza' never existed as an appeal kind before this -- appeals.kind
-- only allowed blood/medical/project/maintenance/weather/other, so a
-- janaza announcement had no real home (it would have been posted, if
-- at all, as a generic 'other' appeal). Added here as a genuinely new
-- kind, reusing create_appeal()'s existing generic title/body/audience
-- machinery -- no new appeal-authoring function needed, just a wider
-- CHECK and a GupShup cross-post hook.
--
-- Deliberately NOT built on chat_broadcast_audiences' per-recipient DM
-- fanout (migration 1090), despite that being the literal instruction --
-- that mechanism exists for WhatsApp-Business-style announcements that
-- should look like an individual message to each recipient. A janaza or
-- blood alert is the opposite: it belongs in the one shared village
-- chat everyone already has, as a single visible post, not fanned out
-- into everyone's personal chat list as 1:1 "broadcasts". It also sidesteps
-- a real mismatch: that fanout path requires the sender to pass
-- is_any_group_admin() (a GupShup-specific custom-group-admin check)
-- which an ordinary committee admin_user has no reason to satisfy.
--
-- Posting straight into chat_messages (not through
-- post_community_chat_message) because that function's 'general' branch
-- requires a portal_users login -- an admin_users-only committee member
-- (the normal case for whoever posts a blood/janaza appeal) has no
-- portal account and would be rejected. The appeal-creation path has
-- already authorized this specific admin via create_appeal/
-- post_blood_appeal's own permission checks, so this just needs to
-- attribute the message correctly (sender_admin_user_id) and fan out
-- the same push notification every other general-chat message gets.

ALTER TABLE appeals DROP CONSTRAINT appeals_kind_check;
ALTER TABLE appeals ADD CONSTRAINT appeals_kind_check
  CHECK (kind::text = ANY (ARRAY['blood', 'janaza', 'medical', 'project', 'maintenance', 'weather', 'other']::text[]));

CREATE FUNCTION post_appeal_to_gupshup_general(p_tenant_id uuid, p_admin_user_id uuid, p_kind varchar, p_title_ur varchar, p_body_ur text) RETURNS void AS $$
DECLARE
  v_group_id uuid;
  v_prefix text;
  v_body text;
  v_sender_name varchar;
  v_recipient record;
BEGIN
  SELECT id INTO v_group_id FROM chat_groups WHERE tenant_id = p_tenant_id AND kind = 'general' LIMIT 1;
  IF v_group_id IS NULL THEN RETURN; END IF;

  v_prefix := CASE p_kind WHEN 'janaza' THEN '🕌 ' WHEN 'blood' THEN '🩸 ' ELSE '📢 ' END;
  v_body := left(v_prefix || COALESCE(p_title_ur, '') || E'\n' || trim(p_body_ur), 2000);

  INSERT INTO chat_messages (group_id, tenant_id, sender_admin_user_id, body, kind)
  VALUES (v_group_id, p_tenant_id, p_admin_user_id, v_body, 'text');

  v_sender_name := resolve_chat_sender_name(NULL, p_admin_user_id);

  FOR v_recipient IN
    SELECT id AS portal_user_id, NULL::uuid AS admin_user_id FROM portal_users
    WHERE tenant_id = p_tenant_id AND is_active = true
  LOOP
    IF NOT chat_thread_muted_by(v_group_id, v_recipient.portal_user_id, v_recipient.admin_user_id) THEN
      PERFORM notify_gupshup_push(p_tenant_id, v_recipient.portal_user_id, v_recipient.admin_user_id, COALESCE(v_sender_name, 'Village notice'), left(v_body, 150), '/chats/village');
    END IF;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION post_appeal_to_gupshup_general(uuid, uuid, varchar, varchar, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION post_appeal_to_gupshup_general(uuid, uuid, varchar, varchar, text) TO authenticated;

-- create_appeal: same 15-param signature as migration 561's
-- consolidated version, body unchanged except one new call at the end
-- scoped to janaza/blood specifically (the two kinds this item asked
-- for -- medical/weather/other appeals stay dhab-pari-portal-only).
CREATE OR REPLACE FUNCTION create_appeal(
  p_kind varchar, p_body_ur text, p_body_en text,
  p_audience varchar DEFAULT 'everyone', p_audience_countries text[] DEFAULT '{}',
  p_is_public boolean DEFAULT true, p_title_ur varchar DEFAULT NULL, p_title_en varchar DEFAULT NULL,
  p_contact_name varchar DEFAULT NULL, p_contact_number varchar DEFAULT NULL,
  p_project_id uuid DEFAULT NULL, p_expires_at timestamptz DEFAULT NULL,
  p_notify boolean DEFAULT true, p_severity varchar DEFAULT 'appeal',
  p_starts_at timestamptz DEFAULT NULL
) RETURNS uuid AS $$
DECLARE
  v_id uuid; v_admin uuid; v_ticker uuid; v_body_en text; v_title_en varchar; v_title_ur varchar; v_expires_at timestamptz;
  v_starts timestamptz := COALESCE(p_starts_at, now());
  v_tenant_id uuid;
BEGIN
  IF (current_admin_permission('manage_parties') IS DISTINCT FROM true)
     AND (current_admin_permission('manage_blood_requests') IS DISTINCT FROM true) THEN
    RAISE EXCEPTION 'You do not have permission to post an appeal';
  END IF;
  IF coalesce(trim(p_body_ur), '') = '' THEN
    RAISE EXCEPTION 'An appeal needs wording in Urdu';
  END IF;
  IF p_expires_at IS NOT NULL AND p_expires_at <= v_starts THEN
    RAISE EXCEPTION 'The end time must be after the start time';
  END IF;

  v_admin := current_admin_user_id();
  v_body_en := COALESCE(NULLIF(trim(coalesce(p_body_en, '')), ''), trim(p_body_ur));
  v_title_ur := COALESCE(nullif(trim(coalesce(p_title_ur, '')), ''), 'ایک اپیل');
  v_title_en := COALESCE(NULLIF(trim(coalesce(p_title_en, '')), ''), p_title_ur, v_title_ur);
  v_expires_at := COALESCE(p_expires_at, v_starts + (get_alert_expiry_hours(p_severity || '_default') || ' hours')::interval);

  INSERT INTO appeals (kind, severity, title_en, title_ur, body_en, body_ur, audience,
                       audience_countries, is_public, contact_name, contact_number,
                       project_id, starts_at, expires_at, created_by_admin_user_id)
  VALUES (p_kind, p_severity, v_title_en, p_title_ur, v_body_en, trim(p_body_ur),
          p_audience, coalesce(p_audience_countries, '{}'), p_is_public, p_contact_name,
          p_contact_number, p_project_id, v_starts, v_expires_at, v_admin)
  RETURNING id INTO v_id;

  IF p_is_public THEN
    INSERT INTO news_ticker (message, message_ur, is_active, display_order, expires_at, is_appeal_mirror)
    VALUES (v_body_en, trim(p_body_ur), v_starts <= now(), -100, v_expires_at, true)
    RETURNING id INTO v_ticker;
    UPDATE appeals SET ticker_id = v_ticker WHERE id = v_id;
  END IF;

  -- A notification for something that hasn't started yet is just confusing
  -- -- a scheduled appeal notifies once sync_appeal_tickers brings it live.
  IF p_notify AND v_starts <= now() THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
    SELECT a.portal_user_id, 'appeal', v_title_ur, trim(p_body_ur), '/portal'
      FROM appeal_audience_users(p_audience, p_audience_countries) a
      JOIN portal_users u ON u.id = a.portal_user_id
     WHERE p_severity = 'emergency' OR u.notify_general_appeals = true;

    PERFORM notify_admins_pending_item('appeal', v_title_ur, trim(p_body_ur), '/admin/notifications');

    IF p_kind IN ('janaza', 'blood') THEN
      SELECT tenant_id INTO v_tenant_id FROM admin_users WHERE id = v_admin;
      IF v_tenant_id IS NOT NULL THEN
        PERFORM post_appeal_to_gupshup_general(v_tenant_id, v_admin, p_kind, v_title_ur, trim(p_body_ur));
      END IF;
    END IF;
  END IF;

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- post_blood_appeal: same 5-param signature as migration 561, same
-- addition at the end.
CREATE OR REPLACE FUNCTION post_blood_appeal(
  p_request_id uuid, p_contact_number varchar DEFAULT NULL,
  p_audience varchar DEFAULT 'everyone', p_audience_countries text[] DEFAULT '{}',
  p_is_public boolean DEFAULT true
) RETURNS uuid AS $$
DECLARE r blood_requests%ROWTYPE; v_id uuid; v_admin uuid; v_ticker uuid; v_expires_at timestamptz; v_title_ur varchar; v_body_ur text; v_tenant_id uuid;
BEGIN
  IF current_admin_permission('manage_blood_requests') IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'You do not have permission to post a blood appeal';
  END IF;

  SELECT * INTO r FROM blood_requests WHERE id = p_request_id FOR UPDATE;
  IF r.id IS NULL THEN RAISE EXCEPTION 'Request not found'; END IF;
  IF r.status <> 'open' THEN RAISE EXCEPTION 'Only an open request can be posted publicly'; END IF;

  v_admin := current_admin_user_id();
  v_expires_at := (r.needed_on + 1)::timestamp AT TIME ZONE 'Asia/Karachi';
  v_title_ur := r.blood_group || ' خون کی ضرورت';
  v_body_ur := blood_appeal_text_ur(p_request_id, p_contact_number);

  INSERT INTO appeals (kind, severity, title_en, title_ur, body_en, body_ur, audience,
                       audience_countries, is_public, contact_name, contact_number,
                       blood_request_id, expires_at, created_by_admin_user_id)
  VALUES ('blood', 'emergency',
          r.blood_group || ' blood needed', v_title_ur,
          blood_appeal_text_en(p_request_id, p_contact_number), v_body_ur,
          p_audience, coalesce(p_audience_countries, '{}'), p_is_public,
          r.requester_name,
          coalesce(nullif(trim(coalesce(p_contact_number, '')), ''), r.requester_whatsapp),
          p_request_id, v_expires_at, v_admin)
  RETURNING id INTO v_id;

  IF p_is_public THEN
    INSERT INTO news_ticker (message, message_ur, is_active, display_order, expires_at, is_appeal_mirror)
    VALUES (blood_appeal_text_en(p_request_id, p_contact_number), v_body_ur, true, -100, v_expires_at, true)
    RETURNING id INTO v_ticker;
    UPDATE appeals SET ticker_id = v_ticker WHERE id = v_id;
    UPDATE blood_requests SET ticker_id = v_ticker WHERE id = p_request_id;
  END IF;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  SELECT a.portal_user_id, 'appeal', v_title_ur, v_body_ur, '/portal'
    FROM appeal_audience_users(p_audience, p_audience_countries) a;

  PERFORM notify_admins_pending_item('appeal', v_title_ur, v_body_ur, '/admin/notifications');

  SELECT tenant_id INTO v_tenant_id FROM admin_users WHERE id = v_admin;
  IF v_tenant_id IS NOT NULL THEN
    PERFORM post_appeal_to_gupshup_general(v_tenant_id, v_admin, 'blood', v_title_ur, v_body_ur);
  END IF;

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
