-- Migration 1003: publisher content moderation + a linked news belt, 2026-12-08.
--
-- Real gap found this session: the admin-side `publisher` role has
-- always been direct-publish (gated only by per-area flags like
-- can_publish_news, migration 202/303) -- no admin review step exists
-- anywhere. The user assumed publisher content already required admin
-- approval; it didn't. This migration adds a real pending-review queue
-- for publisher-authored news/blog/poetry posts, videos, gallery albums
-- and village events -- admin/super_admin-authored rows are completely
-- untouched (same instant-publish behavior as today).
--
-- Separately: the one "calm" news belt (news_ticker, rendered by
-- AnnouncementBar.tsx) is plain text with no structured link at all --
-- confirmed by that file's own comment ("left unlinked rather than
-- guessed at"). This migration gives it link_type/link_id so a belt
-- entry can point at the real content it came from, plus a
-- moderation_status of its own so a pending publisher post's belt line
-- stays off the public belt until the post itself is approved -- one
-- admin action approves both.

-- ═════════════════════════════════════════════════════════════════════════
-- 1. Moderation columns on the 4 gated content tables
-- ═════════════════════════════════════════════════════════════════════════
-- Default 'approved' everywhere so every existing row, and any row an
-- admin/super_admin inserts from here on, is completely unaffected.
ALTER TABLE news_posts
  ADD COLUMN IF NOT EXISTS moderation_status varchar NOT NULL DEFAULT 'approved'
    CHECK (moderation_status IN ('pending', 'approved', 'rejected')),
  ADD COLUMN IF NOT EXISTS created_by_admin_user_id uuid REFERENCES admin_users(id);

ALTER TABLE video_content
  ADD COLUMN IF NOT EXISTS moderation_status varchar NOT NULL DEFAULT 'approved'
    CHECK (moderation_status IN ('pending', 'approved', 'rejected')),
  ADD COLUMN IF NOT EXISTS created_by_admin_user_id uuid REFERENCES admin_users(id);

-- gallery_albums has NO gating column at all today -- public read is a
-- bare tenant-only check (migration 624). is_published joins the same
-- moderation_status convention the other 3 tables now share.
ALTER TABLE gallery_albums
  ADD COLUMN IF NOT EXISTS is_published boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS moderation_status varchar NOT NULL DEFAULT 'approved'
    CHECK (moderation_status IN ('pending', 'approved', 'rejected')),
  ADD COLUMN IF NOT EXISTS created_by_admin_user_id uuid REFERENCES admin_users(id);

ALTER TABLE village_events
  ADD COLUMN IF NOT EXISTS moderation_status varchar NOT NULL DEFAULT 'approved'
    CHECK (moderation_status IN ('pending', 'approved', 'rejected')),
  ADD COLUMN IF NOT EXISTS created_by_admin_user_id uuid REFERENCES admin_users(id);

-- ═════════════════════════════════════════════════════════════════════════
-- 2. The gating trigger -- one function, applied to all 4 tables
-- ═════════════════════════════════════════════════════════════════════════
-- Same role check current_admin_can_publish() already uses (202/303):
-- role/secondary_role IN ('super_admin','admin') is trusted, direct-
-- publish, exactly as today. Anyone else (a publisher) gets forced
-- pending + the row's own visibility flag false, regardless of what the
-- insert itself asked for.
CREATE OR REPLACE FUNCTION gate_publisher_content() RETURNS trigger AS $$
DECLARE v_admin_id uuid; v_trusted boolean;
BEGIN
  SELECT id, (role IN ('super_admin', 'admin') OR secondary_role IN ('super_admin', 'admin'))
    INTO v_admin_id, v_trusted
    FROM admin_users WHERE auth_user_id = auth.uid() AND is_active = true LIMIT 1;

  NEW.created_by_admin_user_id := v_admin_id;

  IF v_trusted IS DISTINCT FROM true THEN
    NEW.moderation_status := 'pending';
    IF TG_TABLE_NAME = 'village_events' THEN
      NEW.is_active := false;
    ELSE
      NEW.is_published := false;
    END IF;
  END IF;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS gate_publisher_content_news_posts ON news_posts;
CREATE TRIGGER gate_publisher_content_news_posts BEFORE INSERT ON news_posts
  FOR EACH ROW EXECUTE FUNCTION gate_publisher_content();

DROP TRIGGER IF EXISTS gate_publisher_content_video_content ON video_content;
CREATE TRIGGER gate_publisher_content_video_content BEFORE INSERT ON video_content
  FOR EACH ROW EXECUTE FUNCTION gate_publisher_content();

DROP TRIGGER IF EXISTS gate_publisher_content_gallery_albums ON gallery_albums;
CREATE TRIGGER gate_publisher_content_gallery_albums BEFORE INSERT ON gallery_albums
  FOR EACH ROW EXECUTE FUNCTION gate_publisher_content();

DROP TRIGGER IF EXISTS gate_publisher_content_village_events ON village_events;
CREATE TRIGGER gate_publisher_content_village_events BEFORE INSERT ON village_events
  FOR EACH ROW EXECUTE FUNCTION gate_publisher_content();

-- ═════════════════════════════════════════════════════════════════════════
-- 3. gallery_albums/gallery_items public read now respects is_published
-- ═════════════════════════════════════════════════════════════════════════
-- The other 3 tables already gate their own public-read policy on
-- is_published/is_active (confirmed live) -- only gallery needs this.
DROP POLICY IF EXISTS "public_read_albums" ON gallery_albums;
CREATE POLICY "public_read_albums" ON gallery_albums FOR SELECT
  USING (tenant_id = COALESCE(request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid) AND is_published = true);

DROP POLICY IF EXISTS "public_read_gallery_items" ON gallery_items;
CREATE POLICY "public_read_gallery_items" ON gallery_items FOR SELECT
  USING (
    tenant_id = COALESCE(request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
    AND EXISTS (SELECT 1 FROM gallery_albums a WHERE a.id = gallery_items.album_id AND a.is_published = true)
  );

-- Mirrors authenticated_read_albums/authenticated_read_gallery_items
-- (645) the same way -- logged-in portal/admin sessions get the same
-- is_published gate, not the old unconditional read.
DROP POLICY IF EXISTS "authenticated_read_albums" ON gallery_albums;
CREATE POLICY "authenticated_read_albums" ON gallery_albums FOR SELECT TO authenticated
  USING (tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid) AND is_published = true);

DROP POLICY IF EXISTS "authenticated_read_gallery_items" ON gallery_items;
CREATE POLICY "authenticated_read_gallery_items" ON gallery_items FOR SELECT TO authenticated
  USING (
    tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
    AND EXISTS (SELECT 1 FROM gallery_albums a WHERE a.id = gallery_items.album_id AND a.is_published = true)
  );

-- ═════════════════════════════════════════════════════════════════════════
-- 4. news_ticker gains a real link + its own moderation status
-- ═════════════════════════════════════════════════════════════════════════
-- Nullable, so every existing/automatic row (Chanda launch, weather,
-- donation thank-you, appeal mirror) is untouched by this default.
ALTER TABLE news_ticker
  ADD COLUMN IF NOT EXISTS link_type varchar
    CHECK (link_type IN ('news', 'video', 'gallery', 'event', 'project', 'committee_note')),
  ADD COLUMN IF NOT EXISTS link_id uuid,
  ADD COLUMN IF NOT EXISTS moderation_status varchar NOT NULL DEFAULT 'approved'
    CHECK (moderation_status IN ('pending', 'approved', 'rejected'));

-- The public/authenticated ticker reads (549, 624) already filter on
-- is_active=true -- a pending row's own is_active is set false below, so
-- no policy changes needed there; moderation_status is read by the admin
-- screens only.

-- ═════════════════════════════════════════════════════════════════════════
-- 5. post_to_news_belt() -- the one entry point every creation form calls
-- ═════════════════════════════════════════════════════════════════════════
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
    SELECT current_admin_permission('manage_parties'), 'approved', tenant_id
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

REVOKE ALL ON FUNCTION post_to_news_belt(varchar, uuid, varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION post_to_news_belt(varchar, uuid, varchar) TO authenticated;

-- ═════════════════════════════════════════════════════════════════════════
-- 6. One approve_<type>() per gated table -- content + its linked belt
--    row flip together, in one transaction, matching talent_showcases'
--    own review(id, approve) pattern (src/app/admin/.../talent-showcase).
-- ═════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION approve_news_post(p_id uuid, p_approve boolean) RETURNS void AS $$
BEGIN
  IF current_admin_role() NOT IN ('super_admin', 'admin') THEN
    RAISE EXCEPTION 'Only an admin may approve content';
  END IF;
  UPDATE news_posts SET
    moderation_status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    is_published = p_approve,
    published_at = CASE WHEN p_approve THEN now() ELSE published_at END
  WHERE id = p_id;
  UPDATE news_ticker SET
    moderation_status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    is_active = p_approve
  WHERE link_type = 'news' AND link_id = p_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION approve_video_content(p_id uuid, p_approve boolean) RETURNS void AS $$
BEGIN
  IF current_admin_role() NOT IN ('super_admin', 'admin') THEN
    RAISE EXCEPTION 'Only an admin may approve content';
  END IF;
  UPDATE video_content SET
    moderation_status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    is_published = p_approve
  WHERE id = p_id;
  UPDATE news_ticker SET
    moderation_status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    is_active = p_approve
  WHERE link_type = 'video' AND link_id = p_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION approve_gallery_album(p_id uuid, p_approve boolean) RETURNS void AS $$
BEGIN
  IF current_admin_role() NOT IN ('super_admin', 'admin') THEN
    RAISE EXCEPTION 'Only an admin may approve content';
  END IF;
  UPDATE gallery_albums SET
    moderation_status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    is_published = p_approve
  WHERE id = p_id;
  UPDATE news_ticker SET
    moderation_status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    is_active = p_approve
  WHERE link_type = 'gallery' AND link_id = p_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION approve_village_event(p_id uuid, p_approve boolean) RETURNS void AS $$
BEGIN
  IF current_admin_role() NOT IN ('super_admin', 'admin') THEN
    RAISE EXCEPTION 'Only an admin may approve content';
  END IF;
  UPDATE village_events SET
    moderation_status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    is_active = p_approve
  WHERE id = p_id;
  UPDATE news_ticker SET
    moderation_status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    is_active = p_approve
  WHERE link_type = 'event' AND link_id = p_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION approve_news_post(uuid, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION approve_video_content(uuid, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION approve_gallery_album(uuid, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION approve_village_event(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION approve_news_post(uuid, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION approve_video_content(uuid, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION approve_gallery_album(uuid, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION approve_village_event(uuid, boolean) TO authenticated;
