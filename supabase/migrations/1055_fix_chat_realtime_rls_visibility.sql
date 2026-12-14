-- Same bug class as 1053 (chat_media storage), one layer up: every chat
-- SELECT policy that needs "is this group's kind/tenant right for me"
-- ran that check as a bare inline EXISTS against chat_groups, evaluated
-- under the CALLER's own privileges rather than through a SECURITY
-- DEFINER helper like every other identity check in this codebase.
-- Reading via the SECURITY DEFINER get_chat_messages()/post_community_
-- chat_message() RPCs always worked regardless, which is exactly why new
-- messages/reactions/read-marks only ever appeared after a full page
-- refresh (which re-runs those RPCs) and never arrived live over
-- Realtime -- Realtime's postgres_changes delivery is gated by each
-- table's own RLS policy directly, with no RPC layer in between.

CREATE OR REPLACE FUNCTION chat_group_visible_to_me(p_group_id uuid) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_groups g WHERE g.id = p_group_id AND (
      (g.kind = 'general' AND current_portal_user_id() IS NOT NULL) OR
      (g.kind = 'committee' AND current_committee_admin_id() IS NOT NULL)
    )
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION chat_message_group_visible_to_me(p_message_id uuid) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_messages cm JOIN chat_groups g ON g.id = cm.group_id
    WHERE cm.id = p_message_id AND cm.tenant_id = my_tenant_id() AND (
      (g.kind = 'general' AND current_portal_user_id() IS NOT NULL) OR
      (g.kind = 'committee' AND current_committee_admin_id() IS NOT NULL)
    )
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION chat_group_in_my_tenant(p_group_id uuid) RETURNS boolean AS $$
  SELECT EXISTS (SELECT 1 FROM chat_groups g WHERE g.id = p_group_id AND g.tenant_id = my_tenant_id());
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

DROP POLICY IF EXISTS chat_messages_read ON chat_messages;
CREATE POLICY chat_messages_read ON chat_messages FOR SELECT TO authenticated
  USING (tenant_id = my_tenant_id() AND chat_group_visible_to_me(group_id));

DROP POLICY IF EXISTS chat_reactions_read ON chat_reactions;
CREATE POLICY chat_reactions_read ON chat_reactions FOR SELECT TO authenticated
  USING (chat_message_group_visible_to_me(message_id));

DROP POLICY IF EXISTS chat_group_mutes_read ON chat_group_mutes;
CREATE POLICY chat_group_mutes_read ON chat_group_mutes FOR SELECT TO authenticated
  USING (
    chat_group_in_my_tenant(group_id)
    AND (
      current_admin_role() IS NOT NULL
      OR muted_portal_user_id = current_portal_user_id()
      OR muted_admin_user_id = current_committee_admin_id()
    )
  );

DROP POLICY IF EXISTS chat_read_marks_group_visible ON chat_read_marks;
CREATE POLICY chat_read_marks_group_visible ON chat_read_marks FOR SELECT TO authenticated
  USING (
    thread_type = 'chat_group'
    AND chat_group_in_my_tenant(thread_ref_id)
    AND chat_group_visible_to_me(thread_ref_id)
  );

DROP POLICY IF EXISTS chat_mentions_read ON chat_mentions;
CREATE POLICY chat_mentions_read ON chat_mentions FOR SELECT TO authenticated
  USING (chat_message_group_visible_to_me(message_id));
