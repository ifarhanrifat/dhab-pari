-- Migration 1059: Native push notifications for GupShup. Mirrors dhab-
-- pari's own device-verified pattern (fcm_device_tokens -> trigger ->
-- pg_net -> /api/push/dispatch -> firebase-admin, migrations 348/558/766)
-- as a PARALLEL copy, not shared code -- GupShup is a separate app/Vercel
-- deployment/Android package (com.dhabpari.gupshup) with its own Firebase
-- project, even though it shares this Postgres instance. A real FCM
-- device token is tied to one specific app+Firebase-project pairing, so
-- dhab-pari's own fcm_device_tokens/dispatch_push_notification()/route
-- cannot be reused directly -- hence new tables, a new trigger function
-- reading differently-named vault secrets, and (separately, in the
-- gupshup repo) a new dispatch route pointed at GupShup's own Firebase
-- project. Confirmed with the user: Village/Committee chat pushes on
-- EVERY message (like a real WhatsApp group), not just @mentions.

CREATE TABLE IF NOT EXISTS gupshup_fcm_tokens (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL DEFAULT my_tenant_id() REFERENCES tenants(id) ON DELETE CASCADE,
  portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  token text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((portal_user_id IS NOT NULL) <> (admin_user_id IS NOT NULL)),
  UNIQUE (tenant_id, token)
);
CREATE INDEX IF NOT EXISTS gupshup_fcm_tokens_portal_idx ON gupshup_fcm_tokens(portal_user_id) WHERE portal_user_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS gupshup_fcm_tokens_admin_idx ON gupshup_fcm_tokens(admin_user_id) WHERE admin_user_id IS NOT NULL;

ALTER TABLE gupshup_fcm_tokens ENABLE ROW LEVEL SECURITY;
CREATE POLICY gupshup_fcm_tokens_own ON gupshup_fcm_tokens FOR ALL TO authenticated
  USING (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id())
  WITH CHECK (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id());

CREATE TABLE IF NOT EXISTS gupshup_notifications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  title varchar NOT NULL,
  body text NOT NULL,
  link text,
  event_type varchar NOT NULL DEFAULT 'chat_message',
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((portal_user_id IS NOT NULL) <> (admin_user_id IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS gupshup_notifications_portal_idx ON gupshup_notifications(portal_user_id) WHERE portal_user_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS gupshup_notifications_admin_idx ON gupshup_notifications(admin_user_id) WHERE admin_user_id IS NOT NULL;

ALTER TABLE gupshup_notifications ENABLE ROW LEVEL SECURITY;
CREATE POLICY gupshup_notifications_read_own ON gupshup_notifications FOR SELECT TO authenticated
  USING (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id());
-- No client write policy -- only through notify_gupshup_push() below.

CREATE OR REPLACE FUNCTION notify_gupshup_push(
  p_tenant_id uuid, p_portal_user_id uuid, p_admin_user_id uuid,
  p_title varchar, p_body text, p_link text, p_event_type varchar DEFAULT 'chat_message'
) RETURNS void AS $$
BEGIN
  INSERT INTO gupshup_notifications (tenant_id, portal_user_id, admin_user_id, title, body, link, event_type)
  VALUES (p_tenant_id, p_portal_user_id, p_admin_user_id, p_title, p_body, p_link, p_event_type);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION notify_gupshup_push(uuid, uuid, uuid, varchar, text, text, varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION notify_gupshup_push(uuid, uuid, uuid, varchar, text, text, varchar) TO authenticated;

-- Direct copy of dhab-pari's own dispatch_push_notification() (348/766),
-- reading differently-named vault secrets so they can't collide with
-- dhab-pari's own in the same vault. Silently no-ops (same guard) until
-- gupshup_push_api_url/gupshup_push_trigger_secret are actually set --
-- that happens once GupShup's own Firebase project exists.
CREATE OR REPLACE FUNCTION dispatch_gupshup_push_notification() RETURNS trigger AS $$
DECLARE
  v_url text;
  v_secret text;
BEGIN
  SELECT decrypted_secret INTO v_url FROM vault.decrypted_secrets WHERE name = 'gupshup_push_api_url';
  SELECT decrypted_secret INTO v_secret FROM vault.decrypted_secrets WHERE name = 'gupshup_push_trigger_secret';
  IF v_url IS NULL OR v_secret IS NULL THEN RETURN NEW; END IF;

  PERFORM net.http_post(
    url := v_url,
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || v_secret),
    body := jsonb_build_object('table', 'gupshup_notifications', 'id', NEW.id),
    timeout_milliseconds := 15000
  );
  RETURN NEW;
EXCEPTION WHEN OTHERS THEN
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, vault, net;

DROP TRIGGER IF EXISTS trg_dispatch_gupshup_push ON gupshup_notifications;
CREATE TRIGGER trg_dispatch_gupshup_push AFTER INSERT ON gupshup_notifications
  FOR EACH ROW EXECUTE FUNCTION dispatch_gupshup_push_notification();

-- post_community_chat_message gains a push step after the message insert:
-- notify every other member of the chat, WhatsApp-style (every message,
-- confirmed with the user -- village scale is low-volume today). Column
-- list/signature unchanged from 1058, only the body grows.
CREATE OR REPLACE FUNCTION post_community_chat_message(
  p_group_id uuid, p_body text, p_reply_to_message_id uuid DEFAULT NULL,
  p_kind varchar DEFAULT 'text', p_attachment_path text DEFAULT NULL, p_attachment_duration_seconds int DEFAULT NULL,
  p_mentioned_portal_ids uuid[] DEFAULT NULL, p_mentioned_admin_ids uuid[] DEFAULT NULL
) RETURNS uuid AS $$
DECLARE
  v_group chat_groups;
  v_portal_user_id uuid := current_portal_user_id();
  v_committee_admin_id uuid;
  v_reply chat_messages;
  v_id uuid;
  v_body text := trim(COALESCE(p_body, ''));
  v_sender_name varchar;
  v_mention_portal_id uuid;
  v_mention_admin_id uuid;
  v_mention_admin admin_users;
  v_link text;
  v_preview text;
  v_recipient record;
BEGIN
  SELECT * INTO v_group FROM chat_groups WHERE chat_groups.id = p_group_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'chat group not found';
  END IF;
  IF v_group.tenant_id IS DISTINCT FROM COALESCE(my_tenant_id(), request_tenant_id()) THEN
    RAISE EXCEPTION 'not authorized for this tenant';
  END IF;
  IF p_kind NOT IN ('text', 'image', 'voice') THEN
    RAISE EXCEPTION 'unknown message kind';
  END IF;
  IF p_kind = 'text' AND (char_length(v_body) < 1 OR char_length(v_body) > 2000) THEN
    RAISE EXCEPTION 'message must be 1-2000 characters';
  END IF;
  IF p_kind <> 'text' AND char_length(v_body) > 2000 THEN
    RAISE EXCEPTION 'caption too long';
  END IF;
  IF p_kind IN ('image', 'voice') AND p_attachment_path IS NULL THEN
    RAISE EXCEPTION 'attachment required';
  END IF;
  IF p_attachment_path IS NOT NULL AND p_attachment_path NOT LIKE (p_group_id::text || '/%') THEN
    RAISE EXCEPTION 'attachment path must belong to this group';
  END IF;
  IF p_reply_to_message_id IS NOT NULL THEN
    SELECT * INTO v_reply FROM chat_messages WHERE chat_messages.id = p_reply_to_message_id AND group_id = p_group_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'original message not found in this chat'; END IF;
  END IF;

  IF v_group.kind = 'general' THEN
    IF v_portal_user_id IS NULL THEN
      RAISE EXCEPTION 'portal login required to post in the general chat';
    END IF;
    IF EXISTS (SELECT 1 FROM chat_group_mutes WHERE group_id = p_group_id AND muted_portal_user_id = v_portal_user_id) THEN
      RAISE EXCEPTION 'you have been muted in this chat';
    END IF;
    INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds)
    VALUES (p_group_id, v_group.tenant_id, v_portal_user_id, v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds)
    RETURNING id INTO v_id;
  ELSIF v_group.kind = 'committee' THEN
    v_committee_admin_id := current_committee_admin_id();
    IF v_committee_admin_id IS NULL THEN
      RAISE EXCEPTION 'committee access required to post in the committee chat';
    END IF;
    IF EXISTS (SELECT 1 FROM chat_group_mutes WHERE group_id = p_group_id AND muted_admin_user_id = v_committee_admin_id) THEN
      RAISE EXCEPTION 'you have been muted in this chat';
    END IF;
    INSERT INTO chat_messages (group_id, tenant_id, sender_admin_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds)
    VALUES (p_group_id, v_group.tenant_id, v_committee_admin_id, v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds)
    RETURNING id INTO v_id;
  ELSIF v_group.kind IN ('dm', 'custom') THEN
    IF NOT chat_dm_member(p_group_id) THEN
      RAISE EXCEPTION 'not a member of this chat';
    END IF;
    v_committee_admin_id := current_committee_admin_id();
    INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, sender_admin_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds)
    VALUES (
      p_group_id, v_group.tenant_id,
      CASE WHEN v_portal_user_id IS NOT NULL THEN v_portal_user_id END,
      CASE WHEN v_portal_user_id IS NULL THEN v_committee_admin_id END,
      v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds
    )
    RETURNING id INTO v_id;
  ELSE
    RAISE EXCEPTION 'unknown group kind';
  END IF;

  v_sender_name := resolve_chat_sender_name(v_portal_user_id, v_committee_admin_id);

  IF p_mentioned_portal_ids IS NOT NULL THEN
    FOREACH v_mention_portal_id IN ARRAY p_mentioned_portal_ids LOOP
      IF v_mention_portal_id IS NULL THEN CONTINUE; END IF;
      INSERT INTO chat_mentions (message_id, mentioned_portal_user_id) VALUES (v_id, v_mention_portal_id);
      INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
      SELECT v_mention_portal_id, 'chat_mention', COALESCE(v_sender_name, 'Someone') || ' mentioned you', left(v_body, 200), '/portal/community-chat'
      WHERE EXISTS (SELECT 1 FROM portal_users WHERE id = v_mention_portal_id AND tenant_id = v_group.tenant_id);
    END LOOP;
  END IF;

  IF p_mentioned_admin_ids IS NOT NULL THEN
    FOREACH v_mention_admin_id IN ARRAY p_mentioned_admin_ids LOOP
      IF v_mention_admin_id IS NULL THEN CONTINUE; END IF;
      INSERT INTO chat_mentions (message_id, mentioned_admin_user_id) VALUES (v_id, v_mention_admin_id);
      SELECT * INTO v_mention_admin FROM admin_users WHERE id = v_mention_admin_id AND tenant_id = v_group.tenant_id;
      IF FOUND THEN
        IF v_mention_admin.linked_portal_user_id IS NOT NULL THEN
          INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
          VALUES (v_mention_admin.linked_portal_user_id, 'chat_mention', COALESCE(v_sender_name, 'Someone') || ' mentioned you', left(v_body, 200), '/portal/committee-chat');
        ELSIF v_mention_admin.auth_user_id IS NOT NULL THEN
          INSERT INTO notifications (recipient_id, event_type, title, body, link)
          VALUES (v_mention_admin.id, 'chat_mention', COALESCE(v_sender_name, 'Someone') || ' mentioned you', left(v_body, 200), '/admin/committee-chat');
        END IF;
      END IF;
    END LOOP;
  END IF;

  -- GupShup push: every other member of this chat, every message (not
  -- just mentions) -- confirmed with the user, same as a real WhatsApp
  -- group. Preview text matches ChatThread.tsx's own non-text labels.
  v_link := CASE v_group.kind
    WHEN 'general' THEN '/chats/village'
    WHEN 'committee' THEN '/chats/committee'
    WHEN 'dm' THEN '/chats/dm/' || p_group_id::text
    WHEN 'custom' THEN '/chats/groups/' || p_group_id::text
  END;
  v_preview := CASE p_kind
    WHEN 'image' THEN '📷 Photo'
    WHEN 'voice' THEN '🎤 Voice message'
    ELSE left(v_body, 150)
  END;

  IF v_group.kind = 'general' THEN
    FOR v_recipient IN
      SELECT id AS portal_user_id, NULL::uuid AS admin_user_id FROM portal_users
      WHERE tenant_id = v_group.tenant_id AND is_active = true AND id IS DISTINCT FROM v_portal_user_id
    LOOP
      PERFORM notify_gupshup_push(v_group.tenant_id, v_recipient.portal_user_id, v_recipient.admin_user_id, COALESCE(v_sender_name, 'Someone'), v_preview, v_link);
    END LOOP;
  ELSIF v_group.kind = 'committee' THEN
    FOR v_recipient IN
      SELECT NULL::uuid AS portal_user_id, id AS admin_user_id FROM admin_users
      WHERE tenant_id = v_group.tenant_id AND is_active = true AND id IS DISTINCT FROM v_committee_admin_id
    LOOP
      PERFORM notify_gupshup_push(v_group.tenant_id, v_recipient.portal_user_id, v_recipient.admin_user_id, COALESCE(v_sender_name, 'Someone'), v_preview, v_link);
    END LOOP;
  ELSIF v_group.kind IN ('dm', 'custom') THEN
    FOR v_recipient IN
      SELECT portal_user_id, admin_user_id FROM chat_group_members WHERE group_id = p_group_id
        AND NOT ((portal_user_id IS NOT NULL AND portal_user_id = v_portal_user_id) OR (admin_user_id IS NOT NULL AND admin_user_id = v_committee_admin_id))
    LOOP
      PERFORM notify_gupshup_push(v_group.tenant_id, v_recipient.portal_user_id, v_recipient.admin_user_id, COALESCE(v_sender_name, 'Someone'), v_preview, v_link);
    END LOOP;
  END IF;

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- create_chat_group gains a push notification for each initial member --
-- being added to a group is itself discoverable, not only its first
-- message. Signature unchanged from 1058.
CREATE OR REPLACE FUNCTION create_chat_group(p_name varchar, p_member_portal_ids uuid[] DEFAULT NULL, p_member_admin_ids uuid[] DEFAULT NULL) RETURNS uuid AS $$
DECLARE
  v_tenant_id uuid := my_tenant_id();
  v_my_portal_id uuid := current_portal_user_id();
  v_my_committee_id uuid := current_committee_admin_id();
  v_group_id uuid;
  v_pid uuid;
  v_aid uuid;
  v_creator_name varchar;
  v_link text;
BEGIN
  IF v_tenant_id IS NULL OR (v_my_portal_id IS NULL AND v_my_committee_id IS NULL) THEN
    RAISE EXCEPTION 'login required to create a group';
  END IF;
  IF char_length(trim(COALESCE(p_name, ''))) < 1 OR char_length(trim(p_name)) > 100 THEN
    RAISE EXCEPTION 'group name must be 1-100 characters';
  END IF;

  INSERT INTO chat_groups (tenant_id, kind, name) VALUES (v_tenant_id, 'custom', trim(p_name))
  RETURNING id INTO v_group_id;

  INSERT INTO chat_group_members (group_id, portal_user_id, admin_user_id, is_admin)
  VALUES (v_group_id, v_my_portal_id, v_my_committee_id, true);

  v_creator_name := resolve_chat_sender_name(v_my_portal_id, v_my_committee_id);
  v_link := '/chats/groups/' || v_group_id::text;

  IF p_member_portal_ids IS NOT NULL THEN
    FOREACH v_pid IN ARRAY p_member_portal_ids LOOP
      IF v_pid IS DISTINCT FROM v_my_portal_id
        AND EXISTS (SELECT 1 FROM portal_users WHERE id = v_pid AND tenant_id = v_tenant_id AND is_active = true) THEN
        INSERT INTO chat_group_members (group_id, portal_user_id, is_admin) VALUES (v_group_id, v_pid, false)
        ON CONFLICT DO NOTHING;
        PERFORM notify_gupshup_push(v_tenant_id, v_pid, NULL, COALESCE(v_creator_name, 'Someone') || ' added you', 'to "' || trim(p_name) || '"', v_link, 'group_added');
      END IF;
    END LOOP;
  END IF;

  IF p_member_admin_ids IS NOT NULL THEN
    FOREACH v_aid IN ARRAY p_member_admin_ids LOOP
      IF v_aid IS DISTINCT FROM v_my_committee_id
        AND EXISTS (SELECT 1 FROM admin_users WHERE id = v_aid AND tenant_id = v_tenant_id AND is_active = true) THEN
        INSERT INTO chat_group_members (group_id, admin_user_id, is_admin) VALUES (v_group_id, v_aid, false)
        ON CONFLICT DO NOTHING;
        PERFORM notify_gupshup_push(v_tenant_id, NULL, v_aid, COALESCE(v_creator_name, 'Someone') || ' added you', 'to "' || trim(p_name) || '"', v_link, 'group_added');
      END IF;
    END LOOP;
  END IF;

  RETURN v_group_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- add_chat_group_member gains the same "added you" push. Signature
-- unchanged from 1058; now selects the full group row (was just
-- tenant_id) since the notification body needs the group's name.
CREATE OR REPLACE FUNCTION add_chat_group_member(p_group_id uuid, p_target_portal_user_id uuid, p_target_admin_user_id uuid) RETURNS void AS $$
DECLARE
  v_group chat_groups;
  v_adder_name varchar;
BEGIN
  IF NOT chat_group_admin(p_group_id) THEN RAISE EXCEPTION 'only a group admin can add members'; END IF;
  SELECT * INTO v_group FROM chat_groups WHERE id = p_group_id AND kind = 'custom';
  IF NOT FOUND THEN RAISE EXCEPTION 'group not found'; END IF;
  v_adder_name := resolve_chat_sender_name(current_portal_user_id(), current_committee_admin_id());

  IF p_target_portal_user_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM portal_users WHERE id = p_target_portal_user_id AND tenant_id = v_group.tenant_id AND is_active = true) THEN
      RAISE EXCEPTION 'person not found';
    END IF;
    INSERT INTO chat_group_members (group_id, portal_user_id, is_admin) VALUES (p_group_id, p_target_portal_user_id, false)
    ON CONFLICT DO NOTHING;
    PERFORM notify_gupshup_push(v_group.tenant_id, p_target_portal_user_id, NULL, COALESCE(v_adder_name, 'Someone') || ' added you', 'to "' || v_group.name || '"', '/chats/groups/' || p_group_id::text, 'group_added');
  ELSIF p_target_admin_user_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM admin_users WHERE id = p_target_admin_user_id AND tenant_id = v_group.tenant_id AND is_active = true) THEN
      RAISE EXCEPTION 'person not found';
    END IF;
    INSERT INTO chat_group_members (group_id, admin_user_id, is_admin) VALUES (p_group_id, p_target_admin_user_id, false)
    ON CONFLICT DO NOTHING;
    PERFORM notify_gupshup_push(v_group.tenant_id, NULL, p_target_admin_user_id, COALESCE(v_adder_name, 'Someone') || ' added you', 'to "' || v_group.name || '"', '/chats/groups/' || p_group_id::text, 'group_added');
  ELSE
    RAISE EXCEPTION 'no target specified';
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
