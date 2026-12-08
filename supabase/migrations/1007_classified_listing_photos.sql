-- Migration 1007: multi-photo classifieds listings, 2026-12-08.
--
-- Real ask: a seller can only attach one photo_url per listing today
-- (migration 532) -- no way to post "front, back, side" photos of a
-- cow/phone/vehicle the way a real OLX-style listing needs. photo_url
-- stays as the listing's own cover photo (every existing reader --
-- Home2's marketplace card, the classifieds list card -- keeps working
-- unchanged); this adds the full gallery behind it.
CREATE TABLE classified_listing_photos (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  listing_id uuid NOT NULL REFERENCES classified_listings(id) ON DELETE CASCADE,
  url text NOT NULL,
  display_order int NOT NULL DEFAULT 0,
  created_at timestamptz DEFAULT now()
);

CREATE INDEX classified_listing_photos_listing_idx ON classified_listing_photos(listing_id, display_order);

ALTER TABLE classified_listing_photos ENABLE ROW LEVEL SECURITY;

-- Same visibility as the listing itself -- a photo is never a separate
-- thing to browse, only ever seen through its own listing.
CREATE POLICY "classified_listing_photos_public_read" ON classified_listing_photos FOR SELECT
  USING (EXISTS (SELECT 1 FROM classified_listings l WHERE l.id = listing_id AND l.is_active = true));

CREATE POLICY "classified_listing_photos_owner_all" ON classified_listing_photos FOR ALL TO authenticated
  USING (EXISTS (SELECT 1 FROM classified_listings l WHERE l.id = listing_id AND l.portal_user_id = current_portal_user_id()))
  WITH CHECK (EXISTS (SELECT 1 FROM classified_listings l WHERE l.id = listing_id AND l.portal_user_id = current_portal_user_id()));

CREATE POLICY "classified_listing_photos_staff_read" ON classified_listing_photos FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM admin_users WHERE auth_user_id = auth.uid() AND is_active = true));

-- Backfill: every existing listing's single photo becomes photo #1 in its
-- new gallery, so nothing already posted loses its photo.
INSERT INTO classified_listing_photos (listing_id, url, display_order)
SELECT id, photo_url, 0 FROM classified_listings WHERE photo_url IS NOT NULL;
