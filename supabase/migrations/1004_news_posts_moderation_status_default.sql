-- Migration 1004: fix news_posts.moderation_status default, 2026-12-08.
--
-- Real bug caught during QA for migration 1003: news_posts already had a
-- moderation_status column (migration 312, donor blog submissions) --
-- 1003's `ADD COLUMN IF NOT EXISTS ... DEFAULT 'approved'` silently did
-- nothing on an already-existing column, so a trusted admin's own direct
-- INSERT (which never specifies moderation_status) landed NULL instead
-- of 'approved' -- confirmed live via a rolled-back test insert. The
-- other 3 tables (video_content, gallery_albums, village_events) got the
-- real default correctly since the column was genuinely new there.
--
-- 7 existing rows are NULL right now -- all legacy admin-authored posts
-- that predate the donor-submission feature entirely, so 'approved' is
-- the correct backfill (same as every other admin-authored row).
UPDATE news_posts SET moderation_status = 'approved' WHERE moderation_status IS NULL;

ALTER TABLE news_posts ALTER COLUMN moderation_status SET DEFAULT 'approved';
ALTER TABLE news_posts ALTER COLUMN moderation_status SET NOT NULL;
