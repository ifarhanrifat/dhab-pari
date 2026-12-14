-- Migration 1051: Phase 2b of the Community App plan -- reply-to-quote,
-- read receipts (widening the existing chat_read_marks to admin readers
-- too, not just portal), a private Storage bucket for photo/voice
-- attachments, and message type/attachment columns. Mentions and typing
-- indicators are a later slice.

ALTER TABLE chat_messages
  ADD COLUMN IF NOT EXISTS reply_to_message_id uuid REFERENCES chat_messages(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS kind varchar NOT NULL DEFAULT 'text' CHECK (kind IN ('text', 'image', 'voice')),
  ADD COLUMN IF NOT EXISTS attachment_path text,
  ADD COLUMN IF NOT EXISTS attachment_duration_seconds int;

-- chat_read_marks was portal-only (migration 801, booking/trip chats).
-- Widen to admin readers too, same dual-identity pattern as everywhere
-- else in this feature, without touching its existing rows (all of which
-- already have portal_user_id set, so nothing breaks).
-- The old primary key (thread_type, thread_ref_id, portal_user_id) has to
-- go first -- a PK column can't be made nullable while still part of it.
ALTER TABLE chat_read_marks DROP CONSTRAINT IF EXISTS chat_read_marks_pkey;
ALTER TABLE chat_read_marks
  ALTER COLUMN portal_user_id DROP NOT NULL,
  ADD COLUMN IF NOT EXISTS admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE;
ALTER TABLE chat_read_marks DROP CONSTRAINT IF EXISTS chat_read_marks_one_reader_check;
ALTER TABLE chat_read_marks ADD CONSTRAINT chat_read_marks_one_reader_check CHECK (
  (portal_user_id IS NOT NULL AND admin_user_id IS NULL) OR
  (admin_user_id IS NOT NULL AND portal_user_id IS NULL)
);
ALTER TABLE chat_read_marks ADD COLUMN IF NOT EXISTS id uuid DEFAULT gen_random_uuid();
UPDATE chat_read_marks SET id = gen_random_uuid() WHERE id IS NULL;
ALTER TABLE chat_read_marks ALTER COLUMN id SET NOT NULL;
ALTER TABLE chat_read_marks ADD CONSTRAINT chat_read_marks_id_pkey PRIMARY KEY (id);
CREATE UNIQUE INDEX IF NOT EXISTS chat_read_marks_unique_portal ON chat_read_marks(thread_type, thread_ref_id, portal_user_id) WHERE portal_user_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS chat_read_marks_unique_admin ON chat_read_marks(thread_type, thread_ref_id, admin_user_id) WHERE admin_user_id IS NOT NULL;

DROP POLICY IF EXISTS "chat_read_marks_own" ON chat_read_marks;
CREATE POLICY chat_read_marks_own ON chat_read_marks FOR ALL TO authenticated
  USING (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id())
  WITH CHECK (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id());
-- Chat groups additionally need "has anyone ELSE read this far" visible to
-- everyone in the group (for seen-ticks on my own messages), not just the
-- reader's own row.
CREATE POLICY chat_read_marks_group_visible ON chat_read_marks FOR SELECT TO authenticated
  USING (
    thread_type = 'chat_group' AND EXISTS (
      SELECT 1 FROM chat_groups g WHERE g.id = chat_read_marks.thread_ref_id AND g.tenant_id = my_tenant_id() AND (
        (g.kind = 'general' AND current_portal_user_id() IS NOT NULL) OR
        (g.kind = 'committee' AND current_committee_admin_id() IS NOT NULL)
      )
    )
  );

-- mark_chat_read()/chat_has_unread() (migration 801) were portal-only;
-- widen them to resolve whichever identity is actually logged in, for the
-- 'chat_group' thread type specifically -- their existing booking/trip
-- behaviour (portal-only) is unchanged.
CREATE OR REPLACE FUNCTION mark_chat_read(p_thread_type varchar, p_thread_ref_id uuid) RETURNS void AS $$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_committee_id uuid;
BEGIN
  IF p_thread_type = 'chat_group' THEN
    v_committee_id := current_committee_admin_id();
    IF v_portal_user_id IS NOT NULL THEN
      INSERT INTO chat_read_marks (thread_type, thread_ref_id, portal_user_id, last_read_at)
      VALUES (p_thread_type, p_thread_ref_id, v_portal_user_id, now())
      ON CONFLICT (thread_type, thread_ref_id, portal_user_id) WHERE portal_user_id IS NOT NULL
      DO UPDATE SET last_read_at = now();
    ELSIF v_committee_id IS NOT NULL THEN
      INSERT INTO chat_read_marks (thread_type, thread_ref_id, admin_user_id, last_read_at)
      VALUES (p_thread_type, p_thread_ref_id, v_committee_id, now())
      ON CONFLICT (thread_type, thread_ref_id, admin_user_id) WHERE admin_user_id IS NOT NULL
      DO UPDATE SET last_read_at = now();
    END IF;
    RETURN;
  END IF;

  IF v_portal_user_id IS NULL THEN RETURN; END IF;
  INSERT INTO chat_read_marks (thread_type, thread_ref_id, portal_user_id, last_read_at)
  VALUES (p_thread_type, p_thread_ref_id, v_portal_user_id, now())
  ON CONFLICT (thread_type, thread_ref_id, portal_user_id) WHERE portal_user_id IS NOT NULL
  DO UPDATE SET last_read_at = now();
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Private media bucket -- served via short-lived signed URLs client-side,
-- never a bare public path, matching the lesson already learned the hard
-- way in this codebase about trusting Storage's own access inference.
INSERT INTO storage.buckets (id, name, public) VALUES ('chat_media', 'chat_media', false)
ON CONFLICT (id) DO NOTHING;

CREATE POLICY "Chat members can upload chat media" ON storage.objects FOR INSERT
  WITH CHECK (
    bucket_id = 'chat_media' AND auth.role() = 'authenticated' AND
    EXISTS (
      SELECT 1 FROM chat_groups g WHERE g.id::text = (storage.foldername(name))[1] AND g.tenant_id = my_tenant_id() AND (
        (g.kind = 'general' AND current_portal_user_id() IS NOT NULL) OR
        (g.kind = 'committee' AND current_committee_admin_id() IS NOT NULL)
      )
    )
  );
CREATE POLICY "Chat members can read chat media" ON storage.objects FOR SELECT
  USING (
    bucket_id = 'chat_media' AND
    EXISTS (
      SELECT 1 FROM chat_groups g WHERE g.id::text = (storage.foldername(name))[1] AND g.tenant_id = my_tenant_id() AND (
        (g.kind = 'general' AND current_portal_user_id() IS NOT NULL) OR
        (g.kind = 'committee' AND current_committee_admin_id() IS NOT NULL)
      )
    )
  );

-- post_community_chat_message gains optional reply-to and attachment
-- support. Text messages keep the 1-2000 char rule; an image/voice
-- message can have an empty caption.
DROP FUNCTION IF EXISTS post_community_chat_message(uuid, text);
CREATE FUNCTION post_community_chat_message(
  p_group_id uuid, p_body text, p_reply_to_message_id uuid DEFAULT NULL,
  p_kind varchar DEFAULT 'text', p_attachment_path text DEFAULT NULL, p_attachment_duration_seconds int DEFAULT NULL
) RETURNS uuid AS $$
DECLARE
  v_group chat_groups;
  v_portal_user_id uuid := current_portal_user_id();
  v_committee_admin_id uuid;
  v_reply chat_messages;
  v_id uuid;
  v_body text := trim(COALESCE(p_body, ''));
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
  ELSE
    RAISE EXCEPTION 'unknown group kind';
  END IF;

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION post_community_chat_message(uuid, text, uuid, varchar, text, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION post_community_chat_message(uuid, text, uuid, varchar, text, int) TO authenticated;

-- get_chat_messages gains the reply-quote preview, attachment fields, and
-- a seen flag (true if any OTHER reader's last_read_at is at or after this
-- message's created_at) for the caller's own messages.
DROP FUNCTION IF EXISTS get_chat_messages(uuid, int);
CREATE FUNCTION get_chat_messages(p_group_id uuid, p_limit int DEFAULT 200)
RETURNS TABLE (
  id uuid, body text, created_at timestamptz, sender_portal_user_id uuid, sender_admin_user_id uuid, sender_name varchar,
  is_deleted boolean, reactions jsonb, kind varchar, attachment_path text, attachment_duration_seconds int,
  reply_to_message_id uuid, reply_to_body text, reply_to_sender_name varchar, seen boolean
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
      )
    FROM chat_messages cm
    LEFT JOIN chat_messages rt ON rt.id = cm.reply_to_message_id
    WHERE cm.group_id = p_group_id ORDER BY cm.created_at ASC LIMIT p_limit;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION get_chat_messages(uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION get_chat_messages(uuid, int) TO authenticated;
