-- Generic order/booking "card" messages. One new message kind ('card')
-- plus two nullable pointer columns on chat_messages (card_type,
-- card_record_id) rather than a new message-send path -- post_card_message
-- is a thin wrapper around post_community_chat_message (same pattern as
-- create_poll in migration 1093): it builds a plaintext preview, sends
-- it as a normal message, then stamps the two pointer columns on afterward.
--
-- Scope check, honestly: only shop_order has a confirmed, real detail
-- page in the portal (/portal/marketplace/order/[orderId]) to deep-link
-- to. ride_bookings/manual_ride_bookings/route_luggage_bookings have no
-- single-record detail route today (mobility is managed through list
-- views like .../trips, not a per-booking page) -- rather than invent a
-- URL that doesn't exist, get_message_card returns a NULL portal_link
-- for those three; the card still shows live status/amount, just
-- without a "View in portal" button. The frontend wires an "attach"
-- picker for shop_order only this pass; the other three are read-ready
-- in the backend for whenever a UI entry point is worth building.
--
-- Visibility note: manual_ride_bookings/route_luggage_bookings have no
-- passenger account at all (walk-up bookings recorded by staff from
-- name+mobile) -- only the staff member who recorded it
-- (recorded_by_portal_user_id) can attach or view that card, same as
-- they're the only one who could see it in the portal today.

ALTER TABLE chat_messages ADD COLUMN card_type varchar;
ALTER TABLE chat_messages ADD COLUMN card_record_id uuid;
ALTER TABLE chat_messages ADD CONSTRAINT chat_messages_card_type_check
  CHECK (card_type IS NULL OR card_type IN ('shop_order', 'ride_booking', 'manual_ride_booking', 'route_luggage_booking'));
ALTER TABLE chat_messages ADD CONSTRAINT chat_messages_card_fields_consistent
  CHECK ((card_type IS NULL) = (card_record_id IS NULL));

ALTER TABLE chat_messages DROP CONSTRAINT chat_messages_kind_check;
ALTER TABLE chat_messages ADD CONSTRAINT chat_messages_kind_check
  CHECK (kind::text = ANY (ARRAY['text', 'image', 'voice', 'call', 'file', 'location', 'poll', 'card']::text[]));

ALTER TABLE chat_messages DROP CONSTRAINT chat_messages_body_check;
ALTER TABLE chat_messages ADD CONSTRAINT chat_messages_body_check
  CHECK (
    (encrypted AND char_length(body) >= 1 AND char_length(body) <= 20000)
    OR (NOT encrypted AND kind::text = ANY (ARRAY['text', 'call', 'location', 'poll', 'card']::text[]) AND char_length(trim(body)) >= 1 AND char_length(trim(body)) <= 2000)
    OR (NOT encrypted AND kind::text = ANY (ARRAY['image', 'voice', 'file']::text[]) AND char_length(trim(body)) >= 0 AND char_length(trim(body)) <= 2000)
  );

-- post_community_chat_message: same signature as migration 1093's
-- version, 'card' added alongside 'poll' in the same three spots.
CREATE OR REPLACE FUNCTION post_community_chat_message(
  p_group_id uuid, p_body text, p_reply_to_message_id uuid DEFAULT NULL,
  p_kind varchar DEFAULT 'text', p_attachment_path text DEFAULT NULL, p_attachment_duration_seconds int DEFAULT NULL,
  p_mentioned_portal_ids uuid[] DEFAULT NULL, p_mentioned_admin_ids uuid[] DEFAULT NULL,
  p_forwarded boolean DEFAULT false,
  p_attachment_file_name text DEFAULT NULL, p_attachment_file_size_bytes bigint DEFAULT NULL,
  p_is_broadcast boolean DEFAULT false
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

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE FUNCTION post_card_message(p_group_id uuid, p_card_type varchar, p_record_id uuid) RETURNS uuid AS $$
DECLARE
  v_portal_id uuid := current_portal_user_id();
  v_tenant_id uuid := my_tenant_id();
  v_preview text;
  v_id uuid;
  v_order shop_orders%ROWTYPE;
  v_shop shops%ROWTYPE;
  v_ride ride_bookings%ROWTYPE;
  v_manual manual_ride_bookings%ROWTYPE;
  v_luggage route_luggage_bookings%ROWTYPE;
  v_route_tenant uuid;
BEGIN
  IF p_card_type = 'shop_order' THEN
    SELECT * INTO v_order FROM shop_orders WHERE id = p_record_id;
    IF NOT FOUND OR v_order.tenant_id IS DISTINCT FROM v_tenant_id THEN RAISE EXCEPTION 'order not found'; END IF;
    SELECT * INTO v_shop FROM shops WHERE id = v_order.shop_id;
    IF NOT (v_order.portal_user_id = v_portal_id OR v_shop.portal_user_id = v_portal_id) THEN
      RAISE EXCEPTION 'not authorized for this order';
    END IF;
    v_preview := '🛒 ' || COALESCE(v_shop.name, 'Order') || ' — Rs ' || COALESCE(v_order.total_amount_pkr, 0)::text || ' — ' || v_order.status;
  ELSIF p_card_type = 'ride_booking' THEN
    SELECT * INTO v_ride FROM ride_bookings WHERE id = p_record_id;
    IF NOT FOUND OR v_ride.tenant_id IS DISTINCT FROM v_tenant_id THEN RAISE EXCEPTION 'booking not found'; END IF;
    IF v_ride.portal_user_id IS DISTINCT FROM v_portal_id THEN RAISE EXCEPTION 'not authorized for this booking'; END IF;
    v_preview := '🚌 Ride booking — ' || v_ride.travel_date::text || ' — ' || v_ride.status;
  ELSIF p_card_type = 'manual_ride_booking' THEN
    SELECT * INTO v_manual FROM manual_ride_bookings WHERE id = p_record_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'booking not found'; END IF;
    SELECT tenant_id INTO v_route_tenant FROM vehicle_routes WHERE id = v_manual.route_id;
    IF v_route_tenant IS DISTINCT FROM v_tenant_id THEN RAISE EXCEPTION 'booking not found'; END IF;
    IF v_manual.recorded_by_portal_user_id IS DISTINCT FROM v_portal_id THEN RAISE EXCEPTION 'not authorized for this booking'; END IF;
    v_preview := '🚌 ' || COALESCE(v_manual.passenger_name, 'Passenger') || ' — ' || v_manual.travel_date::text || ' — ' || v_manual.status;
  ELSIF p_card_type = 'route_luggage_booking' THEN
    SELECT * INTO v_luggage FROM route_luggage_bookings WHERE id = p_record_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'booking not found'; END IF;
    SELECT tenant_id INTO v_route_tenant FROM vehicle_routes WHERE id = v_luggage.route_id;
    IF v_route_tenant IS DISTINCT FROM v_tenant_id THEN RAISE EXCEPTION 'booking not found'; END IF;
    IF v_luggage.recorded_by_portal_user_id IS DISTINCT FROM v_portal_id THEN RAISE EXCEPTION 'not authorized for this booking'; END IF;
    v_preview := '📦 Luggage — ' || COALESCE(v_luggage.receiver_name, 'Parcel') || ' — ' || v_luggage.status;
  ELSE
    RAISE EXCEPTION 'unknown card type';
  END IF;

  v_id := post_community_chat_message(p_group_id := p_group_id, p_body := left(v_preview, 2000), p_kind := 'card');
  UPDATE chat_messages SET card_type = p_card_type, card_record_id = p_record_id WHERE id = v_id;
  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE FUNCTION get_message_card(p_message_id uuid) RETURNS TABLE (
  card_type varchar, status varchar, title varchar, subtitle varchar, amount_pkr numeric, portal_link text
) AS $$
DECLARE
  v_msg chat_messages%ROWTYPE;
  v_order shop_orders%ROWTYPE;
  v_shop shops%ROWTYPE;
  v_ride ride_bookings%ROWTYPE;
  v_manual manual_ride_bookings%ROWTYPE;
  v_luggage route_luggage_bookings%ROWTYPE;
  v_slug varchar;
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
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

-- Backs the one UI entry point built this pass: a composer "attach my
-- order" picker, listing recent orders where the caller is buyer or
-- seller.
CREATE FUNCTION list_my_shop_orders_for_card() RETURNS TABLE (
  id uuid, shop_name varchar, status varchar, total_amount_pkr numeric, created_at timestamptz
) AS $$
  SELECT o.id, COALESCE(s.name, 'Order')::varchar, o.status, o.total_amount_pkr, o.created_at
  FROM shop_orders o
  LEFT JOIN shops s ON s.id = o.shop_id
  WHERE o.tenant_id = my_tenant_id() AND (o.portal_user_id = current_portal_user_id() OR s.portal_user_id = current_portal_user_id())
  ORDER BY o.created_at DESC
  LIMIT 20;
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION post_card_message(uuid, varchar, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION get_message_card(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION list_my_shop_orders_for_card() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION post_card_message(uuid, varchar, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION get_message_card(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION list_my_shop_orders_for_card() TO authenticated;
