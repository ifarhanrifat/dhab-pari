-- GupShup 1:1 voice/video calling (Phase 1 -- foreground/alive-app only;
-- ringing while backgrounded/killed needs native work, deferred).
-- Signaling (SDP offer/answer, ICE candidates) happens entirely client-side
-- over a Realtime Broadcast channel keyed by call id, same pattern as the
-- existing typing indicator -- this table only carries the durable ring/
-- accept/decline/end state so a callee not yet looking at this DM still
-- gets notified, and so there's a real call history.

CREATE TABLE IF NOT EXISTS calls (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id uuid NOT NULL REFERENCES chat_groups(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  caller_portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  caller_admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  callee_portal_user_id uuid REFERENCES portal_users(id) ON DELETE CASCADE,
  callee_admin_user_id uuid REFERENCES admin_users(id) ON DELETE CASCADE,
  kind varchar NOT NULL CHECK (kind IN ('voice', 'video')),
  status varchar NOT NULL DEFAULT 'ringing' CHECK (status IN ('ringing', 'accepted', 'declined', 'missed', 'ended', 'failed')),
  created_at timestamptz NOT NULL DEFAULT now(),
  ended_at timestamptz,
  CHECK ((caller_portal_user_id IS NOT NULL) <> (caller_admin_user_id IS NOT NULL)),
  CHECK ((callee_portal_user_id IS NOT NULL) <> (callee_admin_user_id IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS calls_group_id_idx ON calls (group_id);

ALTER TABLE calls ENABLE ROW LEVEL SECURITY;

-- SECURITY DEFINER to dodge the self-referencing-RLS recursion guard
-- (42P17), same reason chat_dm_member() is SECURITY DEFINER.
CREATE OR REPLACE FUNCTION call_participant(p_call_id uuid) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM calls c WHERE c.id = p_call_id AND (
      (c.caller_portal_user_id IS NOT NULL AND c.caller_portal_user_id = current_portal_user_id()) OR
      (c.caller_admin_user_id IS NOT NULL AND c.caller_admin_user_id = current_committee_admin_id()) OR
      (c.callee_portal_user_id IS NOT NULL AND c.callee_portal_user_id = current_portal_user_id()) OR
      (c.callee_admin_user_id IS NOT NULL AND c.callee_admin_user_id = current_committee_admin_id())
    )
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

CREATE POLICY calls_select_participant ON calls FOR SELECT TO authenticated
  USING (call_participant(id));
-- No direct write policy -- only through the RPCs below, matching
-- chat_group_members' "no direct write policy" convention.

REVOKE ALL ON calls FROM PUBLIC, anon;
GRANT SELECT ON calls TO authenticated;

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
  PERFORM notify_gupshup_push(
    v_group.tenant_id, v_callee.portal_user_id, v_callee.admin_user_id,
    COALESCE(v_caller_name, 'Someone') || ' is calling you',
    CASE WHEN p_kind = 'video' THEN '📹 Video call' ELSE '📞 Voice call' END,
    '/chats/dm/' || p_group_id::text, 'call'
  );

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION accept_call(p_call_id uuid) RETURNS void AS $$
DECLARE
  v_call calls;
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
BEGIN
  SELECT * INTO v_call FROM calls WHERE id = p_call_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'call not found'; END IF;
  IF NOT ((v_call.callee_portal_user_id IS NOT NULL AND v_call.callee_portal_user_id = v_portal_id) OR (v_call.callee_admin_user_id IS NOT NULL AND v_call.callee_admin_user_id = v_admin_id)) THEN
    RAISE EXCEPTION 'only the callee can accept this call';
  END IF;
  IF v_call.status <> 'ringing' THEN RAISE EXCEPTION 'this call is no longer ringing'; END IF;
  UPDATE calls SET status = 'accepted' WHERE id = p_call_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION decline_call(p_call_id uuid) RETURNS void AS $$
DECLARE
  v_call calls;
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
BEGIN
  SELECT * INTO v_call FROM calls WHERE id = p_call_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'call not found'; END IF;
  IF NOT ((v_call.callee_portal_user_id IS NOT NULL AND v_call.callee_portal_user_id = v_portal_id) OR (v_call.callee_admin_user_id IS NOT NULL AND v_call.callee_admin_user_id = v_admin_id)) THEN
    RAISE EXCEPTION 'only the callee can decline this call';
  END IF;
  IF v_call.status <> 'ringing' THEN RAISE EXCEPTION 'this call is no longer ringing'; END IF;
  UPDATE calls SET status = 'declined', ended_at = now() WHERE id = p_call_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION end_call(p_call_id uuid) RETURNS void AS $$
DECLARE
  v_call calls;
BEGIN
  SELECT * INTO v_call FROM calls WHERE id = p_call_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'call not found'; END IF;
  IF NOT call_participant(p_call_id) THEN RAISE EXCEPTION 'not authorized'; END IF;
  IF v_call.status IN ('ended', 'declined', 'missed', 'failed') THEN RETURN; END IF;
  UPDATE calls SET status = (CASE WHEN v_call.status = 'ringing' THEN 'missed' ELSE 'ended' END), ended_at = now() WHERE id = p_call_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION call_participant(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION start_call(uuid, varchar) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accept_call(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION decline_call(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION end_call(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION call_participant(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION start_call(uuid, varchar) TO authenticated;
GRANT EXECUTE ON FUNCTION accept_call(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION decline_call(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION end_call(uuid) TO authenticated;
