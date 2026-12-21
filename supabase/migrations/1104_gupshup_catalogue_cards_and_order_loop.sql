-- Closes the loop asked for: a shop's catalogue reaches the buyer
-- automatically in chat (a tappable "shop_catalogue" card, right after
-- the away-reply), tapping it opens the shop's REAL marketplace page
-- (cart, kits, deals, delivery fee, payment proof -- all of it already
-- live and tested there), and once an order is placed, it posts back
-- into that same DM as a "shop_order" status card -- the existing,
-- proven card type AttachOrderModal already uses, just posted
-- automatically instead of requiring a manual re-attach.
--
-- Deliberately NOT rebuilding cart/checkout UI inside GupShup: the
-- portal page already handles stock, commission mode, delivery fee by
-- village, and payment-proof upload. Duplicating that inside a chat
-- sheet would be a second, divergent implementation of money-handling
-- logic for no real benefit.

ALTER TABLE chat_messages DROP CONSTRAINT chat_messages_card_type_check;
ALTER TABLE chat_messages ADD CONSTRAINT chat_messages_card_type_check
  CHECK (card_type IS NULL OR card_type::text = ANY (ARRAY['shop_order', 'ride_booking', 'manual_ride_booking', 'route_luggage_booking', 'shop_catalogue']::text[]));

CREATE OR REPLACE FUNCTION get_shop_marketplace_link(p_shop_id uuid)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT 'https://' || t.slug || '.dhabpari.com/portal/marketplace/shop/' || s.id::text
  FROM shops s JOIN tenants t ON t.id = s.tenant_id
  WHERE s.id = p_shop_id;
$function$;

REVOKE ALL ON FUNCTION get_shop_marketplace_link(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION get_shop_marketplace_link(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION get_message_card(p_message_id uuid)
 RETURNS TABLE(card_type character varying, status character varying, title character varying, subtitle character varying, amount_pkr numeric, portal_link text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_msg chat_messages%ROWTYPE;
  v_order shop_orders%ROWTYPE;
  v_shop shops%ROWTYPE;
  v_ride ride_bookings%ROWTYPE;
  v_manual manual_ride_bookings%ROWTYPE;
  v_luggage route_luggage_bookings%ROWTYPE;
  v_slug varchar;
  v_bp business_profiles%ROWTYPE;
BEGIN
  SELECT * INTO v_msg FROM chat_messages WHERE id = p_message_id;
  IF NOT FOUND OR NOT chat_group_visible_to_me(v_msg.group_id) THEN RAISE EXCEPTION 'not authorized'; END IF;
  IF v_msg.card_type IS NULL THEN RETURN; END IF;

  IF v_msg.card_type = 'shop_order' THEN
    SELECT * INTO v_order FROM shop_orders WHERE id = v_msg.card_record_id;
    IF NOT FOUND THEN RETURN; END IF;
    SELECT * INTO v_shop FROM shops WHERE id = v_order.shop_id;
    SELECT slug INTO v_slug FROM tenants WHERE id = v_order.tenant_id;
    RETURN QUERY SELECT 'shop_order'::varchar, v_order.status, COALESCE(v_shop.name, 'Order')::varchar,
      ('Rs ' || COALESCE(v_order.total_amount_pkr, 0)::text)::varchar, v_order.total_amount_pkr,
      CASE WHEN v_slug IS NOT NULL THEN 'https://' || v_slug || '.dhabpari.com/portal/marketplace/order/' || v_order.id::text ELSE NULL END;
  ELSIF v_msg.card_type = 'shop_catalogue' THEN
    SELECT * INTO v_shop FROM shops WHERE id = v_msg.card_record_id;
    IF NOT FOUND THEN RETURN; END IF;
    SELECT * INTO v_bp FROM business_profiles WHERE shop_id = v_shop.id;
    RETURN QUERY SELECT 'shop_catalogue'::varchar, NULL::varchar, COALESCE(v_bp.display_name, v_shop.name)::varchar,
      NULL::varchar, NULL::numeric, get_shop_marketplace_link(v_shop.id);
  ELSIF v_msg.card_type = 'ride_booking' THEN
    SELECT * INTO v_ride FROM ride_bookings WHERE id = v_msg.card_record_id;
    IF NOT FOUND THEN RETURN; END IF;
    RETURN QUERY SELECT 'ride_booking'::varchar, v_ride.status, 'Ride booking'::varchar,
      (v_ride.travel_date::text || ' — ' || v_ride.seats || ' seat(s)')::varchar, v_ride.total_amount_pkr, NULL::text;
  ELSIF v_msg.card_type = 'manual_ride_booking' THEN
    SELECT * INTO v_manual FROM manual_ride_bookings WHERE id = v_msg.card_record_id;
    IF NOT FOUND THEN RETURN; END IF;
    RETURN QUERY SELECT 'manual_ride_booking'::varchar, v_manual.status, COALESCE(v_manual.passenger_name, 'Passenger')::varchar,
      (v_manual.travel_date::text || ' — ' || v_manual.seats || ' seat(s)')::varchar, v_manual.total_amount_pkr, NULL::text;
  ELSIF v_msg.card_type = 'route_luggage_booking' THEN
    SELECT * INTO v_luggage FROM route_luggage_bookings WHERE id = v_msg.card_record_id;
    IF NOT FOUND THEN RETURN; END IF;
    RETURN QUERY SELECT 'route_luggage_booking'::varchar, v_luggage.status, COALESCE(v_luggage.receiver_name, 'Luggage')::varchar,
      COALESCE(v_luggage.description, '')::varchar, v_luggage.fare_pkr, NULL::text;
  END IF;
END;
$function$;

-- post_community_chat_message and post_encrypted_chat_message: after the
-- away-message text, also drop a "shop_catalogue" card into the same
-- thread so the sender has something tappable, not just a wall of text.

CREATE OR REPLACE FUNCTION post_community_chat_message(p_group_id uuid, p_body text, p_reply_to_message_id uuid DEFAULT NULL::uuid, p_kind character varying DEFAULT 'text'::character varying, p_attachment_path text DEFAULT NULL::text, p_attachment_duration_seconds integer DEFAULT NULL::integer, p_mentioned_portal_ids uuid[] DEFAULT NULL::uuid[], p_mentioned_admin_ids uuid[] DEFAULT NULL::uuid[], p_forwarded boolean DEFAULT false, p_attachment_file_name text DEFAULT NULL::text, p_attachment_file_size_bytes bigint DEFAULT NULL::bigint, p_is_broadcast boolean DEFAULT false)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  v_other record;
BEGIN
  SELECT * INTO v_group FROM chat_groups WHERE chat_groups.id = p_group_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'chat group not found';
  END IF;
  IF v_group.tenant_id IS DISTINCT FROM COALESCE(my_tenant_id(), request_tenant_id()) THEN
    RAISE EXCEPTION 'not authorized for this tenant';
  END IF;
  IF p_kind NOT IN ('text', 'image', 'voice', 'file', 'location', 'poll', 'card') THEN
    RAISE EXCEPTION 'unknown message kind';
  END IF;
  IF p_kind IN ('text', 'location', 'poll', 'card') AND (char_length(v_body) < 1 OR char_length(v_body) > 2000) THEN
    RAISE EXCEPTION 'message must be 1-2000 characters';
  END IF;
  IF p_kind NOT IN ('text', 'location', 'poll', 'card') AND char_length(v_body) > 2000 THEN
    RAISE EXCEPTION 'caption too long';
  END IF;
  IF p_kind IN ('image', 'voice', 'file') AND p_attachment_path IS NULL THEN
    RAISE EXCEPTION 'attachment required';
  END IF;
  IF p_attachment_path IS NOT NULL AND p_attachment_path NOT LIKE (p_group_id::text || '/%') THEN
    RAISE EXCEPTION 'attachment path must belong to this group';
  END IF;
  IF p_reply_to_message_id IS NOT NULL THEN
    SELECT * INTO v_reply FROM chat_messages WHERE chat_messages.id = p_reply_to_message_id AND group_id = p_group_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'original message not found in this chat'; END IF;
  END IF;
  IF p_is_broadcast AND NOT is_any_group_admin() THEN RAISE EXCEPTION 'only a group admin can send a broadcast'; END IF;

  IF v_group.kind = 'general' THEN
    IF v_portal_user_id IS NULL THEN
      RAISE EXCEPTION 'portal login required to post in the general chat';
    END IF;
    IF EXISTS (SELECT 1 FROM chat_group_mutes WHERE group_id = p_group_id AND muted_portal_user_id = v_portal_user_id) THEN
      RAISE EXCEPTION 'you have been muted in this chat';
    END IF;
    INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds, forwarded, attachment_file_name, attachment_file_size_bytes, is_broadcast)
    VALUES (p_group_id, v_group.tenant_id, v_portal_user_id, v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds, p_forwarded, p_attachment_file_name, p_attachment_file_size_bytes, p_is_broadcast)
    RETURNING id INTO v_id;
  ELSIF v_group.kind = 'committee' THEN
    v_committee_admin_id := current_committee_admin_id();
    IF v_committee_admin_id IS NULL THEN
      RAISE EXCEPTION 'committee access required to post in the committee chat';
    END IF;
    IF EXISTS (SELECT 1 FROM chat_group_mutes WHERE group_id = p_group_id AND muted_admin_user_id = v_committee_admin_id) THEN
      RAISE EXCEPTION 'you have been muted in this chat';
    END IF;
    INSERT INTO chat_messages (group_id, tenant_id, sender_admin_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds, forwarded, attachment_file_name, attachment_file_size_bytes, is_broadcast)
    VALUES (p_group_id, v_group.tenant_id, v_committee_admin_id, v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds, p_forwarded, p_attachment_file_name, p_attachment_file_size_bytes, p_is_broadcast)
    RETURNING id INTO v_id;
  ELSIF v_group.kind IN ('dm', 'custom') THEN
    IF NOT chat_dm_member(p_group_id) THEN
      RAISE EXCEPTION 'not a member of this chat';
    END IF;
    IF v_group.kind = 'custom' AND v_group.admin_only_posting AND NOT chat_group_admin(p_group_id) THEN
      RAISE EXCEPTION 'only group admins can send messages in this group';
    END IF;
    v_committee_admin_id := current_committee_admin_id();
    IF v_group.kind = 'dm' THEN
      SELECT portal_user_id, admin_user_id INTO v_other FROM chat_group_members
      WHERE group_id = p_group_id
        AND NOT ((portal_user_id IS NOT NULL AND portal_user_id = v_portal_user_id) OR (admin_user_id IS NOT NULL AND admin_user_id = v_committee_admin_id));
      IF FOUND AND chat_person_has_blocked(v_other.portal_user_id, v_other.admin_user_id, v_portal_user_id, v_committee_admin_id) THEN
        RAISE EXCEPTION 'you can no longer message this person';
      END IF;
    END IF;
    INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, sender_admin_user_id, body, reply_to_message_id, kind, attachment_path, attachment_duration_seconds, forwarded, attachment_file_name, attachment_file_size_bytes, is_broadcast)
    VALUES (
      p_group_id, v_group.tenant_id,
      CASE WHEN v_portal_user_id IS NOT NULL THEN v_portal_user_id END,
      CASE WHEN v_portal_user_id IS NULL THEN v_committee_admin_id END,
      v_body, p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_duration_seconds, p_forwarded, p_attachment_file_name, p_attachment_file_size_bytes, p_is_broadcast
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

  v_link := CASE v_group.kind
    WHEN 'general' THEN '/chats/village'
    WHEN 'committee' THEN '/chats/committee'
    WHEN 'dm' THEN '/chats/dm/' || p_group_id::text
    WHEN 'custom' THEN '/chats/groups/' || p_group_id::text
  END;
  v_preview := CASE p_kind
    WHEN 'image' THEN '📷 Photo'
    WHEN 'voice' THEN '🎤 Voice message'
    WHEN 'file' THEN '📄 ' || COALESCE(p_attachment_file_name, 'Document')
    WHEN 'location' THEN '📍 Location'
    WHEN 'poll' THEN '📊 ' || left(v_body, 100)
    ELSE left(v_body, 150)
  END;

  IF v_group.kind = 'general' THEN
    FOR v_recipient IN
      SELECT id AS portal_user_id, NULL::uuid AS admin_user_id FROM portal_users
      WHERE tenant_id = v_group.tenant_id AND is_active = true AND id IS DISTINCT FROM v_portal_user_id
    LOOP
      IF NOT chat_thread_muted_by(p_group_id, v_recipient.portal_user_id, v_recipient.admin_user_id) THEN
        PERFORM notify_gupshup_push(v_group.tenant_id, v_recipient.portal_user_id, v_recipient.admin_user_id, COALESCE(v_sender_name, 'Someone'), v_preview, v_link);
      END IF;
    END LOOP;
  ELSIF v_group.kind = 'committee' THEN
    FOR v_recipient IN
      SELECT NULL::uuid AS portal_user_id, id AS admin_user_id FROM admin_users
      WHERE tenant_id = v_group.tenant_id AND is_active = true AND id IS DISTINCT FROM v_committee_admin_id
    LOOP
      IF NOT chat_thread_muted_by(p_group_id, v_recipient.portal_user_id, v_recipient.admin_user_id) THEN
        PERFORM notify_gupshup_push(v_group.tenant_id, v_recipient.portal_user_id, v_recipient.admin_user_id, COALESCE(v_sender_name, 'Someone'), v_preview, v_link);
      END IF;
    END LOOP;
  ELSIF v_group.kind IN ('dm', 'custom') THEN
    FOR v_recipient IN
      SELECT portal_user_id, admin_user_id FROM chat_group_members WHERE group_id = p_group_id
        AND NOT ((portal_user_id IS NOT NULL AND portal_user_id = v_portal_user_id) OR (admin_user_id IS NOT NULL AND admin_user_id = v_committee_admin_id))
    LOOP
      IF NOT chat_thread_muted_by(p_group_id, v_recipient.portal_user_id, v_recipient.admin_user_id) THEN
        PERFORM notify_gupshup_push(v_group.tenant_id, v_recipient.portal_user_id, v_recipient.admin_user_id, COALESCE(v_sender_name, 'Someone'), v_preview, v_link);
      END IF;
    END LOOP;
  END IF;

  -- Business away-message auto-reply: once per 24h per DM thread, only
  -- while the recipient's own Business subscription is still active.
  -- Followed by a tappable catalogue card in the SAME auto-reply beat,
  -- rather than a text dump of however many products the shop has.
  IF v_group.kind = 'dm' AND v_other.portal_user_id IS NOT NULL THEN
    DECLARE
      v_away_message text;
      v_away_shop_id uuid;
      v_away_shop_name text;
      v_last_sent timestamptz;
      v_away_id uuid;
    BEGIN
      SELECT bp.away_message, bp.shop_id, COALESCE(bp.display_name, s.name) INTO v_away_message, v_away_shop_id, v_away_shop_name
      FROM business_profiles bp
      JOIN shops s ON s.id = bp.shop_id
      WHERE s.portal_user_id = v_other.portal_user_id
        AND bp.away_message IS NOT NULL
        AND EXISTS (
          SELECT 1 FROM gupshup_business_subscriptions
          WHERE portal_user_id = v_other.portal_user_id AND status IN ('trialing', 'active', 'past_due')
        )
      LIMIT 1;

      IF v_away_message IS NOT NULL THEN
        SELECT last_sent_at INTO v_last_sent FROM business_away_reply_log WHERE group_id = p_group_id;
        IF v_last_sent IS NULL OR v_last_sent <= now() - interval '24 hours' THEN
          INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, body, kind)
          VALUES (p_group_id, v_group.tenant_id, v_other.portal_user_id, v_away_message, 'text')
          RETURNING id INTO v_away_id;

          INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, body, kind, card_type, card_record_id)
          VALUES (p_group_id, v_group.tenant_id, v_other.portal_user_id, '📦 ' || v_away_shop_name, 'card', 'shop_catalogue', v_away_shop_id);

          INSERT INTO business_away_reply_log (group_id, last_sent_at) VALUES (p_group_id, now())
          ON CONFLICT (group_id) DO UPDATE SET last_sent_at = now();

          IF NOT chat_thread_muted_by(p_group_id, v_portal_user_id, v_committee_admin_id) THEN
            PERFORM notify_gupshup_push(v_group.tenant_id, v_portal_user_id, v_committee_admin_id,
              COALESCE(v_away_shop_name, 'Business'), left(v_away_message, 150), v_link);
          END IF;
        END IF;
      END IF;
    END;
  END IF;

  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION post_encrypted_chat_message(p_group_id uuid, p_body_ciphertext text, p_body_iv text, p_recipient_keys jsonb, p_reply_to_message_id uuid DEFAULT NULL::uuid, p_kind character varying DEFAULT 'text'::character varying, p_attachment_path text DEFAULT NULL::text, p_attachment_iv text DEFAULT NULL::text, p_attachment_duration_seconds integer DEFAULT NULL::integer, p_attachment_file_name_ciphertext text DEFAULT NULL::text, p_attachment_file_name_iv text DEFAULT NULL::text, p_attachment_file_size_bytes bigint DEFAULT NULL::bigint, p_mentioned_portal_ids uuid[] DEFAULT NULL::uuid[], p_mentioned_admin_ids uuid[] DEFAULT NULL::uuid[], p_forwarded boolean DEFAULT false, p_is_broadcast boolean DEFAULT false)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  IF p_is_broadcast AND NOT is_any_group_admin() THEN RAISE EXCEPTION 'only a group admin can send a broadcast'; END IF;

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
    attachment_file_name, attachment_file_name_iv, attachment_file_size_bytes, forwarded, is_broadcast
  ) VALUES (
    p_group_id, v_group.tenant_id,
    CASE WHEN v_portal_user_id IS NOT NULL THEN v_portal_user_id END,
    CASE WHEN v_portal_user_id IS NULL THEN v_committee_admin_id END,
    p_body_ciphertext, p_body_iv, true,
    p_reply_to_message_id, p_kind, p_attachment_path, p_attachment_iv, p_attachment_duration_seconds,
    p_attachment_file_name_ciphertext, p_attachment_file_name_iv, p_attachment_file_size_bytes, p_forwarded, p_is_broadcast
  )
  RETURNING id INTO v_id;

  FOR v_key IN SELECT * FROM jsonb_array_elements(p_recipient_keys) LOOP
    INSERT INTO chat_message_keys (message_id, recipient_portal_user_id, recipient_admin_user_id, recipient_device_id, wrapped_key, wrap_iv, sender_public_key_jwk)
    VALUES (
      v_id,
      NULLIF(v_key->>'recipient_portal_user_id', '')::uuid,
      NULLIF(v_key->>'recipient_admin_user_id', '')::uuid,
      NULLIF(v_key->>'recipient_device_id', '')::uuid,
      v_key->>'wrapped_key', v_key->>'wrap_iv', v_key->'sender_public_key_jwk'
    );
  END LOOP;

  v_sender_name := resolve_chat_sender_name(v_portal_user_id, v_committee_admin_id);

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

  IF v_group.kind = 'dm' AND v_other.portal_user_id IS NOT NULL THEN
    DECLARE
      v_away_message text;
      v_away_shop_id uuid;
      v_away_shop_name text;
      v_last_sent timestamptz;
      v_away_id uuid;
    BEGIN
      SELECT bp.away_message, bp.shop_id, COALESCE(bp.display_name, s.name) INTO v_away_message, v_away_shop_id, v_away_shop_name
      FROM business_profiles bp
      JOIN shops s ON s.id = bp.shop_id
      WHERE s.portal_user_id = v_other.portal_user_id
        AND bp.away_message IS NOT NULL
        AND EXISTS (
          SELECT 1 FROM gupshup_business_subscriptions
          WHERE portal_user_id = v_other.portal_user_id AND status IN ('trialing', 'active', 'past_due')
        )
      LIMIT 1;

      IF v_away_message IS NOT NULL THEN
        SELECT last_sent_at INTO v_last_sent FROM business_away_reply_log WHERE group_id = p_group_id;
        IF v_last_sent IS NULL OR v_last_sent <= now() - interval '24 hours' THEN
          INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, body, kind)
          VALUES (p_group_id, v_group.tenant_id, v_other.portal_user_id, v_away_message, 'text')
          RETURNING id INTO v_away_id;

          INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, body, kind, card_type, card_record_id)
          VALUES (p_group_id, v_group.tenant_id, v_other.portal_user_id, '📦 ' || v_away_shop_name, 'card', 'shop_catalogue', v_away_shop_id);

          INSERT INTO business_away_reply_log (group_id, last_sent_at) VALUES (p_group_id, now())
          ON CONFLICT (group_id) DO UPDATE SET last_sent_at = now();

          IF NOT chat_thread_muted_by(p_group_id, v_portal_user_id, v_committee_admin_id) THEN
            PERFORM notify_gupshup_push(v_group.tenant_id, v_portal_user_id, v_committee_admin_id,
              COALESCE(v_away_shop_name, 'Business'), left(v_away_message, 150), v_link);
          END IF;
        END IF;
      END IF;
    END;
  END IF;

  RETURN v_id;
END;
$function$;

-- place_shop_order: once an order is placed, if the buyer and the shop
-- owner already have a DM thread open, drop the order in as a
-- "shop_order" card automatically -- same card AttachOrderModal lets
-- you attach by hand, just closing the loop without that manual step.
CREATE OR REPLACE FUNCTION place_shop_order(p_shop_id uuid, p_items jsonb, p_method character varying, p_proof_url text, p_fulfillment_mode character varying, p_delivery_address text DEFAULT NULL::text, p_village_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_buyer_mobile varchar;
  v_shop shops%ROWTYPE;
  v_order_id uuid;
  v_total decimal := 0;
  v_delivery_fee decimal := 0;
  v_grand_total decimal;
  r jsonb;
  v_product shop_products%ROWTYPE;
  v_qty decimal;
  v_line_total decimal;
  v_admin RECORD;
  v_staff_notify_enabled boolean;
  v_commission_pct decimal;
  v_expected_commission decimal;
  v_dm_group_id uuid;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  IF p_fulfillment_mode NOT IN ('pickup', 'delivery') THEN
    RAISE EXCEPTION 'Choose pickup or delivery.' USING ERRCODE = 'P0001';
  END IF;
  IF p_fulfillment_mode = 'delivery' THEN
    IF p_delivery_address IS NULL OR trim(p_delivery_address) = '' THEN
      RAISE EXCEPTION 'Enter a delivery address.' USING ERRCODE = 'P0001';
    END IF;
    SELECT delivery_fee_pkr INTO v_delivery_fee FROM villages WHERE id = p_village_id AND is_active AND tenant_id = my_tenant_id();
    IF NOT FOUND THEN RAISE EXCEPTION 'Choose where this should be delivered.' USING ERRCODE = 'P0001'; END IF;
  END IF;

  SELECT * INTO v_shop FROM shops WHERE id = p_shop_id AND tenant_id = my_tenant_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'Shop not found' USING ERRCODE = 'P0001'; END IF;
  IF v_shop.status <> 'active' THEN RAISE EXCEPTION 'This shop is not currently active.' USING ERRCODE = 'P0001'; END IF;
  IF NOT v_shop.delivery_enabled THEN
    RAISE EXCEPTION 'This shop does not offer online ordering — visit the store to buy.' USING ERRCODE = 'P0001';
  END IF;
  IF p_items IS NULL OR jsonb_array_length(p_items) = 0 THEN RAISE EXCEPTION 'Your cart is empty.' USING ERRCODE = 'P0001'; END IF;

  IF v_shop.commission_mode = 'monthly_lumpsum' THEN
    IF p_proof_url IS NULL OR trim(p_proof_url) = '' THEN RAISE EXCEPTION 'Upload your payment slip.' USING ERRCODE = 'P0001'; END IF;
  ELSIF NOT shop_bookable(p_shop_id) THEN
    RAISE EXCEPTION 'This shop is closed or temporarily unable to take new orders — try again later or visit in person.' USING ERRCODE = 'P0001';
  END IF;

  SELECT mobile INTO v_buyer_mobile FROM portal_users WHERE id = v_portal_user_id;

  INSERT INTO shop_orders (shop_id, portal_user_id, status, announced_method, announced_proof_url, announced_at,
    delivery_address, buyer_mobile, fulfillment_mode, village_id)
  VALUES (p_shop_id, v_portal_user_id, 'announced', p_method, p_proof_url, now(),
    NULLIF(trim(COALESCE(p_delivery_address, '')), ''), v_buyer_mobile, p_fulfillment_mode,
    CASE WHEN p_fulfillment_mode = 'delivery' THEN p_village_id ELSE NULL END)
  RETURNING id INTO v_order_id;

  FOR r IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    v_qty := (r->>'quantity')::decimal;
    IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'Invalid quantity in cart.' USING ERRCODE = 'P0001'; END IF;

    SELECT * INTO v_product FROM shop_products WHERE id = (r->>'product_id')::uuid AND shop_id = p_shop_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'One of the items in your cart is no longer available.' USING ERRCODE = 'P0001'; END IF;
    IF NOT v_product.is_active THEN RAISE EXCEPTION '% is no longer available.', v_product.name USING ERRCODE = 'P0001'; END IF;
    IF v_qty > v_product.quantity_on_hand THEN
      RAISE EXCEPTION 'Only % of % left in stock.', v_product.quantity_on_hand, v_product.name USING ERRCODE = 'P0001';
    END IF;

    v_line_total := v_qty * v_product.unit_price_pkr;
    v_total := v_total + v_line_total;

    INSERT INTO shop_order_items (order_id, product_id, quantity, unit_price_pkr)
    VALUES (v_order_id, v_product.id, v_qty, v_product.unit_price_pkr);

    UPDATE shop_products SET quantity_on_hand = quantity_on_hand - v_qty WHERE id = v_product.id;
  END LOOP;

  IF v_shop.commission_mode = 'per_order' THEN
    v_commission_pct := COALESCE((SELECT value::decimal FROM site_settings WHERE key = 'marketplace_shop_commission_pct' AND tenant_id = v_shop.tenant_id), 0);
    v_expected_commission := round(v_total * v_commission_pct / 100, 2);
    IF seller_account_balance(ensure_shop_account(p_shop_id)) < v_expected_commission THEN
      RAISE EXCEPTION 'This shop''s wallet balance is too low to cover this order''s commission — the shop needs to top up first.' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  v_grand_total := v_total + v_delivery_fee;
  UPDATE shop_orders SET total_amount_pkr = v_grand_total, announced_amount_pkr = v_grand_total, delivery_fee_pkr = v_delivery_fee
    WHERE id = v_order_id;

  IF v_shop.portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
    VALUES (v_shop.portal_user_id, 'shop_order_received', 'New order received',
      'A new order worth Rs ' || round(v_grand_total) || ' just came in.', '/portal/my-shop/reports', v_shop.tenant_id);

    SELECT g.id INTO v_dm_group_id
    FROM chat_groups g
    JOIN chat_group_members m1 ON m1.group_id = g.id AND m1.portal_user_id = v_portal_user_id
    JOIN chat_group_members m2 ON m2.group_id = g.id AND m2.portal_user_id = v_shop.portal_user_id
    WHERE g.kind = 'dm' AND g.tenant_id = v_shop.tenant_id
    LIMIT 1;

    IF v_dm_group_id IS NOT NULL THEN
      INSERT INTO chat_messages (group_id, tenant_id, sender_portal_user_id, body, kind, card_type, card_record_id)
      VALUES (v_dm_group_id, v_shop.tenant_id, v_portal_user_id,
        '🛒 ' || COALESCE(v_shop.name, 'Order') || ' — Rs ' || round(v_grand_total)::text, 'card', 'shop_order', v_order_id);
      PERFORM notify_gupshup_push(v_shop.tenant_id, v_shop.portal_user_id, NULL,
        COALESCE((SELECT full_name FROM portal_users WHERE id = v_portal_user_id), 'A buyer'),
        '🛒 New order — Rs ' || round(v_grand_total)::text, '/chats/dm/' || v_dm_group_id::text);
    END IF;
  ELSE
    SELECT popup_enabled INTO v_staff_notify_enabled FROM notification_preferences WHERE event_type = 'shop_order_received' AND tenant_id = v_shop.tenant_id;
    IF v_staff_notify_enabled IS DISTINCT FROM false THEN
      FOR v_admin IN SELECT id FROM admin_users WHERE is_active = true AND (role = 'super_admin' OR can_manage_parties) AND access_donors_projects AND tenant_id = v_shop.tenant_id LOOP
        INSERT INTO notifications (recipient_id, event_type, title, body, link, tenant_id)
        VALUES (v_admin.id, 'shop_order_received', 'New marketplace order',
          'New order for ' || v_shop.name || ' worth Rs ' || round(v_grand_total) || '.', '/admin/shops?shop=' || p_shop_id, v_shop.tenant_id);
      END LOOP;
    END IF;
  END IF;

  RETURN jsonb_build_object('order_id', v_order_id, 'total', v_grand_total, 'goods_total', v_total, 'delivery_fee', v_delivery_fee);
END;
$function$;
