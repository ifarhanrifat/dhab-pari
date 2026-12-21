-- GupShup committee tools: verified-member voting, ad-hoc tasks, and
-- meeting-finalization notices into the committee chat.
--
-- Checked first, deliberately, before building anything new:
-- agenda_meetings + finalize_meeting (migration 153) is the REAL
-- meetings/minutes system (photo-based agenda, Gemini-extracted action
-- items landing in project_tasks) -- "meeting notes" here means
-- cross-posting a finalized meeting into GupShup's committee chat, the
-- same pattern already used for janaza/blood appeals (1095), NOT a new
-- notes table. committee_notes (bilingual homepage announcements) and
-- project_tasks (project_id NOT NULL, i.e. always tied to a funded
-- project) are both real but the wrong shape for this: committee_tasks
-- below is deliberately a separate, lighter table for ad-hoc to-dos
-- that aren't attached to any project (budget_pkr is a planning figure
-- here, not a ledger entry -- real money still goes through the
-- existing accounts/ledger_entries system if a task becomes a funded
-- project).
--
-- "Verified-member voting" reuses the existing polls system (1093)
-- rather than a parallel one: a committee vote is a poll with
-- is_committee_vote=true, which cast_poll_vote now checks against
-- portal_users.cnic_verified (dhab-pari's real "verified resident"
-- flag) for anyone who isn't a committee admin. closes_at is a second,
-- separate expiry from closed_at (manual close) -- checked at vote
-- time, no cron needed.

ALTER TABLE chat_polls ADD COLUMN is_committee_vote boolean NOT NULL DEFAULT false;
ALTER TABLE chat_polls ADD COLUMN closes_at timestamptz;

CREATE OR REPLACE FUNCTION cast_poll_vote(p_option_id uuid) RETURNS void AS $$
DECLARE
  v_poll chat_polls;
  v_portal_id uuid := current_portal_user_id();
  v_admin_id uuid := current_committee_admin_id();
  v_verified boolean;
BEGIN
  IF v_portal_id IS NULL AND v_admin_id IS NULL THEN RAISE EXCEPTION 'not authorized'; END IF;
  SELECT p.* INTO v_poll FROM chat_polls p JOIN chat_poll_options o ON o.message_id = p.message_id WHERE o.id = p_option_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'poll option not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM chat_messages m WHERE m.id = v_poll.message_id AND chat_group_visible_to_me(m.group_id)) THEN
    RAISE EXCEPTION 'not authorized for this poll';
  END IF;
  IF v_poll.closed_at IS NOT NULL OR (v_poll.closes_at IS NOT NULL AND v_poll.closes_at <= now()) THEN
    RAISE EXCEPTION 'this poll is closed';
  END IF;

  IF v_poll.is_committee_vote AND v_admin_id IS NULL THEN
    SELECT cnic_verified INTO v_verified FROM portal_users WHERE id = v_portal_id;
    IF NOT COALESCE(v_verified, false) THEN
      RAISE EXCEPTION 'only verified residents can vote in a committee vote';
    END IF;
  END IF;

  IF NOT v_poll.allow_multiple THEN
    DELETE FROM chat_poll_votes WHERE option_id IN (SELECT id FROM chat_poll_options WHERE message_id = v_poll.message_id)
      AND ((v_portal_id IS NOT NULL AND portal_user_id = v_portal_id) OR (v_admin_id IS NOT NULL AND admin_user_id = v_admin_id));
  END IF;
  INSERT INTO chat_poll_votes (option_id, portal_user_id, admin_user_id) VALUES (p_option_id, v_portal_id, v_admin_id)
  ON CONFLICT DO NOTHING;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Thin wrapper around create_poll (1093), same way create_poll itself
-- wraps post_community_chat_message -- only a committee admin may call
-- it, and only into the tenant's own committee chat.
CREATE FUNCTION create_committee_vote(p_question varchar, p_options varchar[], p_allow_multiple boolean DEFAULT false, p_closes_at timestamptz DEFAULT NULL) RETURNS uuid AS $$
DECLARE
  v_admin_id uuid := current_committee_admin_id();
  v_group_id uuid;
  v_id uuid;
BEGIN
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'committee access required'; END IF;
  SELECT id INTO v_group_id FROM chat_groups WHERE tenant_id = my_tenant_id() AND kind = 'committee' LIMIT 1;
  IF v_group_id IS NULL THEN RAISE EXCEPTION 'no committee chat for this tenant'; END IF;

  v_id := create_poll(v_group_id, p_question, p_options, p_allow_multiple);
  UPDATE chat_polls SET is_committee_vote = true, closes_at = p_closes_at WHERE message_id = v_id;
  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION create_committee_vote(varchar, varchar[], boolean, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION create_committee_vote(varchar, varchar[], boolean, timestamptz) TO authenticated;

-- Ad-hoc committee tasks: deliberately separate from project_tasks
-- (project_id NOT NULL there -- every one of those belongs to a funded
-- project). budget_pkr here is a planning number, not a ledger entry.
CREATE TABLE committee_tasks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  title varchar NOT NULL CHECK (char_length(trim(title)) BETWEEN 1 AND 200),
  description text,
  budget_pkr numeric,
  status varchar NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'in_progress', 'done', 'cancelled')),
  assigned_to_admin_user_id uuid REFERENCES admin_users(id) ON DELETE SET NULL,
  due_date date,
  created_by_admin_user_id uuid NOT NULL REFERENCES admin_users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE committee_tasks ENABLE ROW LEVEL SECURITY;

CREATE POLICY committee_tasks_committee_only ON committee_tasks FOR ALL TO authenticated
  USING (tenant_id = my_tenant_id() AND current_committee_admin_id() IS NOT NULL)
  WITH CHECK (tenant_id = my_tenant_id() AND current_committee_admin_id() IS NOT NULL);

REVOKE ALL ON committee_tasks FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON committee_tasks TO authenticated;

CREATE FUNCTION list_committee_tasks() RETURNS TABLE (
  id uuid, title varchar, description text, budget_pkr numeric, status varchar,
  assigned_to_name varchar, due_date date, created_at timestamptz
) AS $$
  SELECT t.id, t.title, t.description, t.budget_pkr, t.status, a.full_name, t.due_date, t.created_at
  FROM committee_tasks t
  LEFT JOIN admin_users a ON a.id = t.assigned_to_admin_user_id
  WHERE t.tenant_id = my_tenant_id() AND current_committee_admin_id() IS NOT NULL
  ORDER BY (t.status = 'done'), t.due_date NULLS LAST, t.created_at DESC;
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

CREATE FUNCTION create_committee_task(p_title varchar, p_description text DEFAULT NULL, p_budget_pkr numeric DEFAULT NULL, p_due_date date DEFAULT NULL, p_assigned_to_admin_user_id uuid DEFAULT NULL) RETURNS uuid AS $$
DECLARE
  v_admin_id uuid := current_committee_admin_id();
  v_id uuid;
BEGIN
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'committee access required'; END IF;
  INSERT INTO committee_tasks (tenant_id, title, description, budget_pkr, due_date, assigned_to_admin_user_id, created_by_admin_user_id)
  VALUES (my_tenant_id(), trim(p_title), nullif(trim(coalesce(p_description, '')), ''), p_budget_pkr, p_due_date, p_assigned_to_admin_user_id, v_admin_id)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE FUNCTION update_committee_task_status(p_task_id uuid, p_status varchar) RETURNS void AS $$
BEGIN
  IF current_committee_admin_id() IS NULL THEN RAISE EXCEPTION 'committee access required'; END IF;
  UPDATE committee_tasks SET status = p_status, updated_at = now() WHERE id = p_task_id AND tenant_id = my_tenant_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'task not found'; END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE FUNCTION delete_committee_task(p_task_id uuid) RETURNS void AS $$
BEGIN
  IF current_committee_admin_id() IS NULL THEN RAISE EXCEPTION 'committee access required'; END IF;
  DELETE FROM committee_tasks WHERE id = p_task_id AND tenant_id = my_tenant_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'task not found'; END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION list_committee_tasks() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION create_committee_task(varchar, text, numeric, date, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION update_committee_task_status(uuid, varchar) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION delete_committee_task(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION list_committee_tasks() TO authenticated;
GRANT EXECUTE ON FUNCTION create_committee_task(varchar, text, numeric, date, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION update_committee_task_status(uuid, varchar) TO authenticated;
GRANT EXECUTE ON FUNCTION delete_committee_task(uuid) TO authenticated;

-- finalize_meeting: same single-param signature as migration 153,
-- unchanged except the new cross-post at the end (mirrors
-- post_appeal_to_gupshup_general from 1095, targeting the committee
-- chat instead of general).
CREATE OR REPLACE FUNCTION finalize_meeting(p_meeting_id uuid) RETURNS void AS $$
DECLARE
  v_meeting agenda_meetings%ROWTYPE;
  v_admin uuid;
  v_group_id uuid;
  v_body text;
  v_sender_name varchar;
  v_recipient record;
BEGIN
  IF COALESCE(current_admin_role(), '') NOT IN ('super_admin', 'admin') THEN
    RAISE EXCEPTION 'Only an admin can finalize a meeting.';
  END IF;
  v_admin := current_admin_user_id();
  UPDATE agenda_meetings SET status = 'finalized', finalized_at = now(), finalized_by = v_admin
  WHERE id = p_meeting_id AND status = 'open' AND tenant_id = my_tenant_id()
  RETURNING * INTO v_meeting;
  IF NOT FOUND THEN RAISE EXCEPTION 'Meeting not found or already finalized.'; END IF;

  SELECT id INTO v_group_id FROM chat_groups WHERE tenant_id = v_meeting.tenant_id AND kind = 'committee' LIMIT 1;
  IF v_group_id IS NULL THEN RETURN; END IF;

  v_body := left('🗓️ ' || v_meeting.title || E'\n' ||
    to_char(v_meeting.meeting_date, 'DD Mon YYYY') ||
    COALESCE(' — ' || v_meeting.location, ''), 2000);

  INSERT INTO chat_messages (group_id, tenant_id, sender_admin_user_id, body, kind)
  VALUES (v_group_id, v_meeting.tenant_id, v_admin, v_body, 'text');

  v_sender_name := resolve_chat_sender_name(NULL, v_admin);

  FOR v_recipient IN
    SELECT NULL::uuid AS portal_user_id, id AS admin_user_id FROM admin_users
    WHERE tenant_id = v_meeting.tenant_id AND is_active = true AND id IS DISTINCT FROM v_admin
  LOOP
    IF NOT chat_thread_muted_by(v_group_id, v_recipient.portal_user_id, v_recipient.admin_user_id) THEN
      PERFORM notify_gupshup_push(v_meeting.tenant_id, v_recipient.portal_user_id, v_recipient.admin_user_id, COALESCE(v_sender_name, 'Meeting notice'), left(v_body, 150), '/chats/committee');
    END IF;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
