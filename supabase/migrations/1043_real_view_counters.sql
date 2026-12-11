-- Real ask, 2026-12-11: "the total views are not real but dummy... make
-- real view counting, same for the images and poem, poetry, and blogs."
-- video_content.views and news_posts.views (covers poetry/blog/every
-- other category in that one table) already existed as columns but
-- were never incremented anywhere -- confirmed by each detail page's
-- own comment ("a display-only column, not incremented by this
-- render"). gallery_albums had no views column at all.
--
-- One shared RPC rather than one per table -- all three are the exact
-- same atomic increment, just a different target table.
ALTER TABLE gallery_albums ADD COLUMN IF NOT EXISTS views integer NOT NULL DEFAULT 0;

CREATE OR REPLACE FUNCTION increment_view_count(p_content_type varchar, p_content_id uuid) RETURNS void AS $$
BEGIN
  IF p_content_type = 'video' THEN
    UPDATE video_content SET views = views + 1 WHERE id = p_content_id AND is_published = true;
  ELSIF p_content_type = 'news_post' THEN
    UPDATE news_posts SET views = views + 1 WHERE id = p_content_id AND is_published = true;
  ELSIF p_content_type = 'gallery_album' THEN
    UPDATE gallery_albums SET views = views + 1 WHERE id = p_content_id AND is_published = true;
  ELSE
    RAISE EXCEPTION 'Unknown content type: %', p_content_type;
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION increment_view_count(varchar, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION increment_view_count(varchar, uuid) TO anon, authenticated;
