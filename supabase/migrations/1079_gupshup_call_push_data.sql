-- GupShup calling, phase 2: ring while the app is backgrounded/killed.
-- A normal gupshup_notifications row (hybrid FCM notification+data
-- message) only reaches app code once the user taps it, because Android
-- hands a mixed message straight to the system tray while the app isn't
-- foregrounded. Incoming calls need a *data-only* FCM message instead, so
-- Android always hands it to the app's own FirebaseMessagingService
-- (android/app/.../GupshupFirebaseMessagingService.java), which draws its
-- own full-screen incoming-call UI. The dispatch route (api/push/dispatch)
-- branches on event_type = 'call' and needs call_id/call_kind as real
-- columns rather than parsed back out of title/body text.

ALTER TABLE gupshup_notifications ADD COLUMN IF NOT EXISTS call_id uuid REFERENCES calls(id) ON DELETE CASCADE;
ALTER TABLE gupshup_notifications ADD COLUMN IF NOT EXISTS call_kind varchar;

CREATE OR REPLACE FUNCTION start_call(p_group_id uuid, p_kind varchar)
RETURNS uuid AS $$
DECLARE
  v_group chat_groups;
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
  v_callee record;
  v_caller_name varchar;
  v_id uuid;
BEGIN
  IF p_kind NOT IN ('voice', 'video') THEN
    RAISE EXCEPTION 'unknown call kind';
  END IF;
  SELECT * INTO v_group FROM chat_groups WHERE chat_groups.id = p_group_id;
  IF NOT FOUND OR v_group.kind <> 'dm' THEN
    RAISE EXCEPTION 'calls are only supported in a direct message chat';
  END IF;
  IF NOT chat_dm_member(p_group_id) THEN
    RAISE EXCEPTION 'not a member of this chat';
  END IF;

  SELECT portal_user_id, admin_user_id INTO v_callee
  FROM chat_group_members
  WHERE group_id = p_group_id
    AND NOT ((portal_user_id IS NOT NULL AND portal_user_id = v_portal_id) OR (admin_user_id IS NOT NULL AND admin_user_id = v_admin_id))
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'the other person in this chat could not be found';
  END IF;

  INSERT INTO calls (group_id, tenant_id, caller_portal_user_id, caller_admin_user_id, callee_portal_user_id, callee_admin_user_id, kind)
  VALUES (p_group_id, v_group.tenant_id, v_portal_id, v_admin_id, v_callee.portal_user_id, v_callee.admin_user_id, p_kind)
  RETURNING id INTO v_id;

  v_caller_name := resolve_chat_sender_name(v_portal_id, v_admin_id);

  -- Direct insert (not notify_gupshup_push()) -- calls need the extra
  -- call_id/call_kind columns that function's signature doesn't carry,
  -- and this is the only caller that needs them.
  INSERT INTO gupshup_notifications (tenant_id, portal_user_id, admin_user_id, title, body, link, event_type, call_id, call_kind)
  VALUES (
    v_group.tenant_id, v_callee.portal_user_id, v_callee.admin_user_id,
    COALESCE(v_caller_name, 'Someone') || ' is calling you',
    CASE WHEN p_kind = 'video' THEN '📹 Video call' ELSE '📞 Voice call' END,
    '/calls/' || v_id::text, 'call', v_id, p_kind
  );

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
