-- chat_read_marks_group_visible (1051) was written before DMs/custom
-- groups existed (1056/1058) and only covers kind IN ('general',
-- 'committee') -- the exact same gap already found and fixed for
-- chat_media_access_allowed and toggle_chat_reaction in 1064, just missed
-- for this policy. Since Realtime's postgres_changes delivery is itself
-- gated by SELECT RLS, this silently blocked the live "other side read it"
-- update for every DM: get_chat_messages() still computed seen=true
-- correctly (it's SECURITY DEFINER, bypasses RLS), but the client's
-- chat_read_marks subscription never received the row, so ticks only
-- flipped once the 5s poll fallback caught up instead of instantly.
DROP POLICY IF EXISTS "chat_read_marks_group_visible" ON chat_read_marks;
CREATE POLICY chat_read_marks_group_visible ON chat_read_marks FOR SELECT TO authenticated
  USING (
    thread_type = 'chat_group' AND EXISTS (
      SELECT 1 FROM chat_groups g WHERE g.id = chat_read_marks.thread_ref_id AND g.tenant_id = my_tenant_id() AND (
        (g.kind = 'general' AND current_portal_user_id() IS NOT NULL) OR
        (g.kind = 'committee' AND current_committee_admin_id() IS NOT NULL) OR
        (g.kind IN ('dm', 'custom') AND chat_dm_member(g.id))
      )
    )
  );
