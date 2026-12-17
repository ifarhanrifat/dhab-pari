-- GupShup end-to-end encryption for direct messages and private groups
-- (kind IN ('dm', 'custom')). The village-wide 'general' chat and the
-- 'committee' chat stay plaintext on purpose -- they're open broadcast
-- channels to every active tenant member (often hundreds of people),
-- where "end-to-end encrypted" has no real meaning and wrapping a
-- content key for every recipient on every message would be a genuine
-- client-side performance problem. DMs and custom groups have small,
-- explicit membership lists, so that cost is trivial.
--
-- Scheme: each user has a long-term ECDH (P-256) identity keypair
-- generated and held entirely on their device (private key
-- non-extractable, never leaves the browser's WebCrypto storage); only
-- the public key is published here. Every message gets a fresh random
-- AES-256-GCM content key, used to encrypt the body (and, for
-- attachment messages, the file bytes and file name). That content key
-- is then wrapped (encrypted) once per CURRENT member of the chat --
-- including the sender, so they can still read their own sent messages
-- later -- using a key derived via ECDH(my private key, their public
-- key) + AES-GCM, entirely client-side. The server only ever stores
-- ciphertext and wrapped keys; it never has the content key or
-- plaintext in any form, for any message, at any point.
--
-- Known, deliberate limitation vs. a full Signal-style double ratchet:
-- this uses each party's long-term identity key directly (static-static
-- ECDH), not rotating per-message ephemeral keys, so there's no forward
-- secrecy -- a compromised private key can decrypt that person's entire
-- message history. A full ratchet is a much bigger, much easier to get
-- subtly wrong protocol; this is the right tradeoff for a single build
-- pass with no live back-and-forth testing available. It still means
-- Supabase (database + storage) never holds readable message content,
-- which is the actual ask.

-- Each user's published ECDH public key. Readable tenant-wide (you need
-- to look up anyone you might start a DM/group with), writable only by
-- its own owner.
CREATE TABLE IF NOT EXISTS chat_e2e_public_keys (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  public_key_jwk jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (
    (portal_user_id IS NOT NULL AND admin_user_id IS NULL) OR
    (admin_user_id IS NOT NULL AND portal_user_id IS NULL)
  )
);
CREATE UNIQUE INDEX IF NOT EXISTS chat_e2e_public_keys_unique_portal ON chat_e2e_public_keys(portal_user_id) WHERE portal_user_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS chat_e2e_public_keys_unique_admin ON chat_e2e_public_keys(admin_user_id) WHERE admin_user_id IS NOT NULL;

ALTER TABLE chat_e2e_public_keys ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS chat_e2e_public_keys_read ON chat_e2e_public_keys;
CREATE POLICY chat_e2e_public_keys_read ON chat_e2e_public_keys FOR SELECT TO authenticated
  USING (tenant_id = my_tenant_id());

DROP POLICY IF EXISTS chat_e2e_public_keys_own ON chat_e2e_public_keys;
CREATE POLICY chat_e2e_public_keys_own ON chat_e2e_public_keys FOR ALL TO authenticated
  USING (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id())
  WITH CHECK (portal_user_id = current_portal_user_id() OR admin_user_id = current_committee_admin_id());

CREATE OR REPLACE FUNCTION upsert_my_e2e_public_key(p_public_key_jwk jsonb) RETURNS void AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_committee_id uuid := current_committee_admin_id();
BEGIN
  IF v_portal_id IS NULL AND v_committee_id IS NULL THEN RAISE EXCEPTION 'not authorized'; END IF;
  IF v_portal_id IS NOT NULL THEN
    INSERT INTO chat_e2e_public_keys (tenant_id, portal_user_id, public_key_jwk)
    VALUES (my_tenant_id(), v_portal_id, p_public_key_jwk)
    ON CONFLICT (portal_user_id) WHERE portal_user_id IS NOT NULL
    DO UPDATE SET public_key_jwk = EXCLUDED.public_key_jwk, updated_at = now();
  ELSE
    INSERT INTO chat_e2e_public_keys (tenant_id, admin_user_id, public_key_jwk)
    VALUES (my_tenant_id(), v_committee_id, p_public_key_jwk)
    ON CONFLICT (admin_user_id) WHERE admin_user_id IS NOT NULL
    DO UPDATE SET public_key_jwk = EXCLUDED.public_key_jwk, updated_at = now();
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION upsert_my_e2e_public_key(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION upsert_my_e2e_public_key(jsonb) TO authenticated;

-- chat_messages: body/attachment/file-name become ciphertext for
-- encrypted messages. `encrypted` distinguishes them from the entire
-- pre-encryption history, which stays as plain readable text forever
-- (there's no key to retroactively encrypt it with, and no need to).
ALTER TABLE chat_messages ADD COLUMN IF NOT EXISTS encrypted boolean NOT NULL DEFAULT false;
ALTER TABLE chat_messages ADD COLUMN IF NOT EXISTS body_iv text;
ALTER TABLE chat_messages ADD COLUMN IF NOT EXISTS attachment_iv text;
ALTER TABLE chat_messages ADD COLUMN IF NOT EXISTS attachment_file_name_iv text;

-- The existing body-length CHECK assumed plaintext character counts;
-- base64 ciphertext for the same content runs noticeably longer
-- (ciphertext bytes + 16-byte GCM tag, then base64's 4/3 expansion), and
-- the server can no longer see or enforce the real plaintext length at
-- all once it's encrypted -- that enforcement now happens client-side
-- before encrypting, same as every other E2EE app.
ALTER TABLE chat_messages DROP CONSTRAINT IF EXISTS chat_messages_body_check;
ALTER TABLE chat_messages ADD CONSTRAINT chat_messages_body_check CHECK (
  (encrypted AND char_length(body) BETWEEN 1 AND 20000) OR
  (NOT encrypted AND kind IN ('text', 'call', 'location') AND char_length(trim(body)) BETWEEN 1 AND 2000) OR
  (NOT encrypted AND kind IN ('image', 'voice', 'file') AND char_length(trim(body)) BETWEEN 0 AND 2000)
);

-- One wrapped copy of a message's content key per current chat member
-- (the sender included, so they can read their own history back). Only
-- ever readable by its own recipient; written only via
-- post_encrypted_chat_message() below, never directly.
CREATE TABLE IF NOT EXISTS chat_message_keys (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  message_id uuid NOT NULL REFERENCES chat_messages(id) ON DELETE CASCADE,
  recipient_portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  recipient_admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  wrapped_key text NOT NULL,
  wrap_iv text NOT NULL,
  -- Snapshotted at send time, not looked up live from
  -- chat_e2e_public_keys, so a recipient can still correctly re-derive
  -- the same ECDH shared secret even if the sender later rotates their
  -- keypair (new device, reinstalled app).
  sender_public_key_jwk jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (
    (recipient_portal_user_id IS NOT NULL AND recipient_admin_user_id IS NULL) OR
    (recipient_admin_user_id IS NOT NULL AND recipient_portal_user_id IS NULL)
  )
);
CREATE UNIQUE INDEX IF NOT EXISTS chat_message_keys_unique_portal ON chat_message_keys(message_id, recipient_portal_user_id) WHERE recipient_portal_user_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS chat_message_keys_unique_admin ON chat_message_keys(message_id, recipient_admin_user_id) WHERE recipient_admin_user_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS chat_message_keys_portal_idx ON chat_message_keys(recipient_portal_user_id) WHERE recipient_portal_user_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS chat_message_keys_admin_idx ON chat_message_keys(recipient_admin_user_id) WHERE recipient_admin_user_id IS NOT NULL;

ALTER TABLE chat_message_keys ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS chat_message_keys_own ON chat_message_keys;
CREATE POLICY chat_message_keys_own ON chat_message_keys FOR SELECT TO authenticated
  USING (recipient_portal_user_id = current_portal_user_id() OR recipient_admin_user_id = current_committee_admin_id());
-- No write policy -- only through post_encrypted_chat_message().

CREATE OR REPLACE FUNCTION post_encrypted_chat_message(
  p_group_id uuid, p_body_ciphertext text, p_body_iv text, p_recipient_keys jsonb,
  p_reply_to_message_id uuid DEFAULT NULL, p_kind varchar DEFAULT 'text',
  p_attachment_path text DEFAULT NULL, p_attachment_iv text DEFAULT NULL, p_attachment_duration_seconds int DEFAULT NULL,
  p_attachment_file_name_ciphertext text DEFAULT NULL, p_attachment_file_name_iv text DEFAULT NULL,
  p_attachment_file_size_bytes bigint DEFAULT NULL,
  p_mentioned_portal_ids uuid[] DEFAULT NULL, p_mentioned_admin_ids uuid[] DEFAULT NULL,
  p_forwarded boolean DEFAULT false
) RETURNS uuid AS $$
DECLARE
  v_group chat_groups;
  v_portal_user_id uuid := current_portal_user_id();
  v_committee_admin_id uuid := current_committee_admin_id();
  v_reply chat_messages;
  v_id uuid;
  v_sender_name varchar;
  v_mention_portal_id uuid;
  v_mention_admin_id uuid;
  v_mention_admin admin_users;
  v_link text;
  v_preview text;
  v_recipient record;
  v_key jsonb;
  v_other record;
BEGIN
  SELECT * INTO v_group FROM chat_groups WHERE chat_groups.id = p_group_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'chat group not found'; END IF;
  IF v_group.tenant_id IS DISTINCT FROM my_tenant_id() THEN RAISE EXCEPTION 'not authorized for this tenant'; END IF;
  IF v_group.kind NOT IN ('dm', 'custom') THEN RAISE EXCEPTION 'encrypted messages are only supported in direct and group chats'; END IF;
  IF p_kind NOT IN ('text', 'image', 'voice', 'file', 'location') THEN RAISE EXCEPTION 'unknown message kind'; END IF;
  IF char_length(COALESCE(p_body_ciphertext, '')) < 1 THEN RAISE EXCEPTION 'message body required'; END IF;
  IF char_length(COALESCE(p_body_iv, '')) < 1 THEN RAISE EXCEPTION 'missing encryption nonce'; END IF;
  IF jsonb_typeof(p_recipient_keys) IS DISTINCT FROM 'array' OR jsonb_array_length(p_recipient_keys) < 1 THEN
    RAISE EXCEPTION 'at least one wrapped recipient key is required';
  END IF;
  IF p_kind IN ('image', 'voice', 'file') AND (p_attachment_path IS NULL OR p_attachment_iv IS NULL) THEN
    RAISE EXCEPTION 'attachment required';
  END IF;
  IF p_attachment_path IS NOT NULL AND p_attachment_path NOT LIKE (p_group_id::text || '/%') THEN
    RAISE EXCEPTION 'attachment path must belong to this group';
  END IF;

  IF NOT chat_dm_member(p_group_id) THEN RAISE EXCEPTION 'not a member of this chat'; END IF;
  IF v_group.kind = 'custom' AND v_group.admin_only_posting AND NOT chat_group_admin(p_group_id) THEN
    RAISE EXCEPTION 'only group admins can send messages in this group';
  END IF;
  IF v_group.kind = 'dm' THEN
    SELECT portal_user_id, admin_user_id INTO v_other FROM chat_group_members
    WHERE group_id = p_group_id
      AND NOT ((portal_user_id IS NOT NULL AND portal_user_id = v_portal_user_id) OR (admin_user_id IS NOT NULL AND admin_user_id = v_committee_admin_id));
    IF FOUND AND chat_person_has_blocked(v_other.portal_user_id, v_other.admin_user_id, v_portal_user_id, v_committee_admin_id) THEN
      RAISE EXCEPTION 'you can no longer message this person';
    END IF;
  END IF;
  IF p_reply_to_message_id IS NOT NULL THEN
    SELECT * INTO v_reply FROM chat_messages WHERE chat_messages.id = p_reply_to_message_id AND group_id = p_group_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'original message not found in this chat'; END IF;
  END IF;

  INSERT INTO chat_messages (
    group_id, tenant_id, sender_portal_user_id, sender_admin_user_id, body, body_iv, encrypted,
    reply_to_message_id, kind, attachment_path, attachment_iv, attachment_duration_seconds,
    attachment_file_name, attachment_file_name_iv, attachment_file_size_bytes, forwarded
  ) VALUES (
    p_group_id, v_group.tenant_id,
    CASE WHEN v_portal_user_id IS NOT NULL THEN v_portal_user_id END,
    CASE WHEN v_portal_user_id IS NULL THEN v_committee_admin_id END,
    p_body_ciphertext, p_body_iv, true,
    p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_iv, p_attachment_duration_seconds,
    p_attachment_file_name_ciphertext, p_attachment_file_name_iv, p_attachment_file_size_bytes, p_forwarded
  )
  RETURNING id INTO v_id;

  FOR v_key IN SELECT * FROM jsonb_array_elements(p_recipient_keys) LOOP
    INSERT INTO chat_message_keys (message_id, recipient_portal_user_id, recipient_admin_user_id, wrapped_key, wrap_iv, sender_public_key_jwk)
    VALUES (
      v_id,
      NULLIF(v_key->>'recipient_portal_user_id', '')::uuid,
      NULLIF(v_key->>'recipient_admin_user_id', '')::uuid,
      v_key->>'wrapped_key', v_key->>'wrap_iv', v_key->'sender_public_key_jwk'
    );
  END LOOP;

  v_sender_name := resolve_chat_sender_name(v_portal_user_id, v_committee_admin_id);

  -- Mention notifications can no longer show a real content snippet --
  -- the server never has the plaintext to show one.
  IF p_mentioned_portal_ids IS NOT NULL THEN
    FOREACH v_mention_portal_id IN ARRAY p_mentioned_portal_ids LOOP
      IF v_mention_portal_id IS NULL THEN CONTINUE; END IF;
      INSERT INTO chat_mentions (message_id, mentioned_portal_user_id) VALUES (v_id, v_mention_portal_id);
      INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
      SELECT v_mention_portal_id, 'chat_mention', COALESCE(v_sender_name, 'Someone') || ' mentioned you', 'Tap to view the message',
        CASE v_group.kind WHEN 'dm' THEN '/chats/dm/' || p_group_id::text ELSE '/chats/groups/' || p_group_id::text END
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
          VALUES (v_mention_admin.linked_portal_user_id, 'chat_mention', COALESCE(v_sender_name, 'Someone') || ' mentioned you', 'Tap to view the message',
            CASE v_group.kind WHEN 'dm' THEN '/chats/dm/' || p_group_id::text ELSE '/chats/groups/' || p_group_id::text END);
        ELSIF v_mention_admin.auth_user_id IS NOT NULL THEN
          INSERT INTO notifications (recipient_id, event_type, title, body, link)
          VALUES (v_mention_admin.id, 'chat_mention', COALESCE(v_sender_name, 'Someone') || ' mentioned you', 'Tap to view the message',
            CASE v_group.kind WHEN 'dm' THEN '/admin/chats/dm/' || p_group_id::text ELSE '/admin/chats/groups/' || p_group_id::text END);
        END IF;
      END IF;
    END LOOP;
  END IF;

  v_link := CASE v_group.kind WHEN 'dm' THEN '/chats/dm/' || p_group_id::text ELSE '/chats/groups/' || p_group_id::text END;
  -- Same reasoning as the mention notifications above: the push preview
  -- can only ever be kind-based, never content-based, for an encrypted
  -- message -- that's the whole point of it being encrypted.
  v_preview := CASE p_kind
    WHEN 'image' THEN '📷 Photo'
    WHEN 'voice' THEN '🎤 Voice message'
    WHEN 'file' THEN '📄 Document'
    WHEN 'location' THEN '📍 Location'
    ELSE 'New message'
  END;

  FOR v_recipient IN
    SELECT portal_user_id, admin_user_id FROM chat_group_members WHERE group_id = p_group_id
      AND NOT ((portal_user_id IS NOT NULL AND portal_user_id = v_portal_user_id) OR (admin_user_id IS NOT NULL AND admin_user_id = v_committee_admin_id))
  LOOP
    IF NOT chat_thread_muted_by(p_group_id, v_recipient.portal_user_id, v_recipient.admin_user_id) THEN
      PERFORM notify_gupshup_push(v_group.tenant_id, v_recipient.portal_user_id, v_recipient.admin_user_id, COALESCE(v_sender_name, 'Someone'), v_preview, v_link);
    END IF;
  END LOOP;

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION post_encrypted_chat_message(uuid, text, text, jsonb, uuid, varchar, text, text, int, text, text, bigint, uuid[], uuid[], boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION post_encrypted_chat_message(uuid, text, text, jsonb, uuid, varchar, text, text, int, text, text, bigint, uuid[], uuid[], boolean) TO authenticated;

CREATE OR REPLACE FUNCTION edit_encrypted_chat_message(p_message_id uuid, p_new_body_ciphertext text, p_new_body_iv text) RETURNS void AS $$
DECLARE
  v_msg chat_messages;
  v_portal_id uuid := current_portal_user_id();
  v_committee_id uuid := current_committee_admin_id();
  v_is_owner boolean;
BEGIN
  SELECT * INTO v_msg FROM chat_messages WHERE chat_messages.id = p_message_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'message not found'; END IF;
  IF v_msg.tenant_id IS DISTINCT FROM my_tenant_id() THEN RAISE EXCEPTION 'not authorized'; END IF;
  IF v_msg.deleted_at IS NOT NULL THEN RAISE EXCEPTION 'cannot edit a deleted message'; END IF;
  IF v_msg.kind <> 'text' THEN RAISE EXCEPTION 'only text messages can be edited'; END IF;
  IF NOT v_msg.encrypted THEN RAISE EXCEPTION 'this message is not encrypted'; END IF;

  v_is_owner := (v_msg.sender_portal_user_id IS NOT NULL AND v_msg.sender_portal_user_id = v_portal_id)
    OR (v_msg.sender_admin_user_id IS NOT NULL AND v_msg.sender_admin_user_id = v_committee_id);
  IF NOT v_is_owner THEN RAISE EXCEPTION 'not authorized to edit this message'; END IF;
  IF v_msg.created_at < now() - interval '15 minutes' THEN RAISE EXCEPTION 'this message is too old to edit'; END IF;
  IF char_length(COALESCE(p_new_body_ciphertext, '')) < 1 OR char_length(p_new_body_ciphertext) > 20000 THEN RAISE EXCEPTION 'invalid message body'; END IF;
  IF char_length(COALESCE(p_new_body_iv, '')) < 1 THEN RAISE EXCEPTION 'missing encryption nonce'; END IF;

  UPDATE chat_messages SET body = p_new_body_ciphertext, body_iv = p_new_body_iv, edited_at = now() WHERE chat_messages.id = p_message_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION edit_encrypted_chat_message(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION edit_encrypted_chat_message(uuid, text, text) TO authenticated;

-- get_chat_messages gains everything the client needs to decrypt a
-- message (and the text snippet of whatever it's replying to) without a
-- second round trip: whether it's encrypted at all, its nonce(s), and
-- MY wrapped copy of its content key plus the sender's public key as it
-- was at send time.
DROP FUNCTION IF EXISTS get_chat_messages(uuid, int);
CREATE OR REPLACE FUNCTION get_chat_messages(p_group_id uuid, p_limit int DEFAULT 200)
RETURNS TABLE (
  id uuid, body text, created_at timestamptz, sender_portal_user_id uuid, sender_admin_user_id uuid, sender_name varchar,
  is_deleted boolean, reactions jsonb, kind varchar, attachment_path text, attachment_duration_seconds int,
  reply_to_message_id uuid, reply_to_body text, reply_to_sender_name varchar, seen boolean, mentions jsonb,
  sender_avatar_url text, reply_to_sender_avatar_url text, forwarded boolean, edited boolean,
  attachment_file_name text, attachment_file_size_bytes bigint,
  reply_to_kind varchar, reply_to_attachment_path text,
  encrypted boolean, body_iv text, attachment_iv text, attachment_file_name_iv text,
  my_wrapped_key text, my_wrap_iv text, sender_public_key_jwk jsonb,
  reply_to_encrypted boolean, reply_to_body_iv text, reply_to_attachment_iv text,
  reply_to_my_wrapped_key text, reply_to_my_wrap_iv text, reply_to_sender_public_key_jwk jsonb
) AS $$
DECLARE
  v_group chat_groups;
  v_my_portal_id uuid := current_portal_user_id();
  v_my_committee_id uuid := current_committee_admin_id();
  v_cleared_at timestamptz;
BEGIN
  SELECT * INTO v_group FROM chat_groups WHERE chat_groups.id = p_group_id;
  IF NOT FOUND OR v_group.tenant_id IS DISTINCT FROM my_tenant_id() THEN
    RAISE EXCEPTION 'chat group not found';
  END IF;
  IF v_group.kind = 'general' AND v_my_portal_id IS NULL THEN
    RAISE EXCEPTION 'portal login required';
  ELSIF v_group.kind = 'committee' AND v_my_committee_id IS NULL THEN
    RAISE EXCEPTION 'committee access required';
  ELSIF v_group.kind IN ('dm', 'custom') AND NOT chat_dm_member(p_group_id) THEN
    RAISE EXCEPTION 'not a member of this chat';
  END IF;

  SELECT cleared_at INTO v_cleared_at FROM chat_thread_clears
  WHERE group_id = p_group_id AND (portal_user_id = v_my_portal_id OR admin_user_id = v_my_committee_id);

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
      ),
      COALESCE((
        SELECT jsonb_agg(jsonb_build_object(
          'id', COALESCE(mn.mentioned_portal_user_id, mn.mentioned_admin_user_id),
          'name', resolve_chat_sender_name(mn.mentioned_portal_user_id, mn.mentioned_admin_user_id),
          'avatar_url', resolve_chat_sender_avatar(mn.mentioned_portal_user_id, mn.mentioned_admin_user_id)
        ))
        FROM chat_mentions mn WHERE mn.message_id = cm.id
      ), '[]'::jsonb),
      resolve_chat_sender_avatar(cm.sender_portal_user_id, cm.sender_admin_user_id),
      resolve_chat_sender_avatar(rt.sender_portal_user_id, rt.sender_admin_user_id),
      cm.forwarded,
      cm.edited_at IS NOT NULL,
      cm.attachment_file_name, cm.attachment_file_size_bytes,
      rt.kind, rt.attachment_path,
      cm.encrypted, cm.body_iv, cm.attachment_iv, cm.attachment_file_name_iv,
      mk.wrapped_key, mk.wrap_iv, mk.sender_public_key_jwk,
      rt.encrypted, rt.body_iv, rt.attachment_iv,
      rmk.wrapped_key, rmk.wrap_iv, rmk.sender_public_key_jwk
    FROM chat_messages cm
    LEFT JOIN chat_messages rt ON rt.id = cm.reply_to_message_id
    LEFT JOIN chat_message_keys mk ON mk.message_id = cm.id
      AND ((v_my_portal_id IS NOT NULL AND mk.recipient_portal_user_id = v_my_portal_id) OR (v_my_committee_id IS NOT NULL AND mk.recipient_admin_user_id = v_my_committee_id))
    LEFT JOIN chat_message_keys rmk ON rmk.message_id = rt.id
      AND ((v_my_portal_id IS NOT NULL AND rmk.recipient_portal_user_id = v_my_portal_id) OR (v_my_committee_id IS NOT NULL AND rmk.recipient_admin_user_id = v_my_committee_id))
    WHERE cm.group_id = p_group_id AND (v_cleared_at IS NULL OR cm.created_at > v_cleared_at)
    ORDER BY cm.created_at ASC LIMIT p_limit;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION get_chat_messages(uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION get_chat_messages(uuid, int) TO authenticated;
