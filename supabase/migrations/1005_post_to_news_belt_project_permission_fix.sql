-- Migration 1005: fix post_to_news_belt's project permission check, 2026-12-08.
--
-- Real bug caught during QA for migration 1003: the 'project' branch only
-- checked current_admin_permission('manage_parties'), but the real
-- projects_write RLS policy (migration 118) requires BOTH that AND
-- can_access_system('donors_projects'). Confirmed live: a disposable QA
-- account with can_manage_parties=true but access_donors_projects=false
-- (a marketplace-only account) was wrongly allowed to post a project
-- belt line it has no real project-ledger access to.
CREATE OR REPLACE FUNCTION post_to_news_belt(
  p_content_type varchar, p_content_id uuid, p_text_ur varchar
) RETURNS uuid AS $$
DECLARE
  v_text varchar := trim(p_text_ur);
  v_can boolean;
  v_source_status varchar;
  v_tenant_id uuid;
  v_ticker_id uuid;
BEGIN
  IF v_text = '' THEN RAISE EXCEPTION 'Belt text is required'; END IF;
  IF length(v_text) > 90 THEN RAISE EXCEPTION 'Belt text must be 90 characters or fewer'; END IF;

  IF p_content_type = 'news' THEN
    SELECT current_admin_can_publish_category(category), moderation_status, tenant_id
      INTO v_can, v_source_status, v_tenant_id FROM news_posts WHERE id = p_content_id;
  ELSIF p_content_type = 'video' THEN
    SELECT current_admin_can_publish('videos'), moderation_status, tenant_id
      INTO v_can, v_source_status, v_tenant_id FROM video_content WHERE id = p_content_id;
  ELSIF p_content_type = 'gallery' THEN
    SELECT current_admin_can_publish('gallery'), moderation_status, tenant_id
      INTO v_can, v_source_status, v_tenant_id FROM gallery_albums WHERE id = p_content_id;
  ELSIF p_content_type = 'event' THEN
    SELECT EXISTS (SELECT 1 FROM admin_users WHERE auth_user_id = auth.uid() AND is_active = true), moderation_status, tenant_id
      INTO v_can, v_source_status, v_tenant_id FROM village_events WHERE id = p_content_id;
  ELSIF p_content_type = 'committee_note' THEN
    SELECT current_admin_role() IN ('super_admin', 'admin'), 'approved', tenant_id
      INTO v_can, v_source_status, v_tenant_id FROM committee_notes WHERE id = p_content_id;
  ELSIF p_content_type = 'project' THEN
    SELECT current_admin_permission('manage_parties') AND can_access_system('donors_projects'), 'approved', tenant_id
      INTO v_can, v_source_status, v_tenant_id FROM projects WHERE id = p_content_id;
  ELSE
    RAISE EXCEPTION 'Unknown content type: %', p_content_type;
  END IF;

  IF v_tenant_id IS NULL THEN RAISE EXCEPTION 'Content not found'; END IF;
  IF v_can IS DISTINCT FROM true THEN RAISE EXCEPTION 'You do not have permission to post this to the belt'; END IF;

  INSERT INTO news_ticker (tenant_id, message, message_ur, link_type, link_id, display_order, is_active, moderation_status)
  VALUES (
    v_tenant_id, v_text, v_text, p_content_type, p_content_id, 0,
    v_source_status = 'approved', v_source_status
  )
  RETURNING id INTO v_ticker_id;

  RETURN v_ticker_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
