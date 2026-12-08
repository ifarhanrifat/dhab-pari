-- Migration 1010: real photos for the crop disease / livestock disease
-- guides, 2026-12-08.
--
-- Real constraint hit while building this: this environment has no
-- outbound internet access from a shell (curl to any external host
-- fails to even connect) and the page-fetch tool returns rendered text,
-- not image bytes -- so there is no way to download a file here and
-- re-upload it into Supabase Storage. What IS reachable is Wikipedia's
-- own live article text, which let me confirm, per topic, the REAL
-- Commons filename actually embedded in that disease's current English
-- Wikipedia article with a caption that genuinely matches the symptom
-- (not just a same-topic photo that might be a lab culture plate or an
-- unrelated life-cycle diagram). English Wikipedia only embeds Commons
-- files that already carry a free license (public domain or a CC
-- license) -- that's a structural site policy, not a guess -- so these
-- are real, reusable, non-copyright-risk photos.
--
-- Where no Wikipedia article had a confirmed, on-topic photo (wheat
-- loose smut -- its article only shows BARLEY smut; groundnut leaf
-- spot -- no embedded photo at all; olive peacock spot and chickpea
-- fusarium wilt -- the only embedded images were unconfirmed/likely
-- lab-culture shots, not field symptoms; cattle HS/BQ -- no dedicated
-- article photo found), no photo_url was set rather than attach a
-- possibly-wrong or misleading image -- 7 of the 12 guides get a real
-- photo, 5 honestly don't.
--
-- photo_url stores Commons' own stable Special:FilePath redirect (the
-- documented, intended way to link a Commons file by name without
-- needing its upload hash) -- the image loads straight from
-- Wikimedia's CDN in the farmer's browser, no re-hosting needed.
ALTER TABLE ag_disease_guides ADD COLUMN IF NOT EXISTS photo_url varchar;
ALTER TABLE ag_disease_guides ADD COLUMN IF NOT EXISTS photo_credit varchar;
ALTER TABLE ag_livestock_guides ADD COLUMN IF NOT EXISTS photo_url varchar;
ALTER TABLE ag_livestock_guides ADD COLUMN IF NOT EXISTS photo_credit varchar;

UPDATE ag_disease_guides SET
  photo_url = 'https://commons.wikimedia.org/wiki/Special:FilePath/Stripe_rust_on_wheat.jpg',
  photo_credit = 'Wikimedia Commons'
WHERE crop = 'Wheat' AND disease_name = 'Yellow Rust (Stripe Rust)';

UPDATE ag_disease_guides SET
  photo_url = 'https://commons.wikimedia.org/wiki/Special:FilePath/Late_blight_on_potato_leaf_2.jpg',
  photo_credit = 'Wikimedia Commons'
WHERE crop = 'Potato' AND disease_name = 'Late Blight';

UPDATE ag_disease_guides SET
  photo_url = 'https://commons.wikimedia.org/wiki/Special:FilePath/Spodoptera_frugiperda_caterpillar01.jpg',
  photo_credit = 'Wikimedia Commons'
WHERE crop = 'Maize' AND disease_name = 'Fall Armyworm';

UPDATE ag_livestock_guides SET
  photo_url = 'https://commons.wikimedia.org/wiki/Special:FilePath/Shorthorn_heifer_foot-and-mouth_disease1.png',
  photo_credit = 'Wikimedia Commons'
WHERE animal = 'Cattle & Buffalo' AND topic_name = 'Foot and Mouth Disease (FMD)';

UPDATE ag_livestock_guides SET
  photo_url = 'https://commons.wikimedia.org/wiki/Special:FilePath/Lumpy_Skin_Disease_01.jpg',
  photo_credit = 'Wikimedia Commons'
WHERE animal = 'Cattle & Buffalo' AND topic_name = 'Lumpy Skin Disease (LSD)';

UPDATE ag_livestock_guides SET
  photo_url = 'https://commons.wikimedia.org/wiki/Special:FilePath/CSIRO_ScienceImage_325_The_Poultry_Killing_Newcastle_Disease.jpg',
  photo_credit = 'CSIRO / Wikimedia Commons (CC BY 3.0)'
WHERE animal = 'Poultry' AND topic_name = 'Newcastle Disease';

UPDATE ag_livestock_guides SET
  photo_url = 'https://commons.wikimedia.org/wiki/Special:FilePath/Oviete_pesse_efouwaedje_divins_lepes.jpg',
  photo_credit = 'Wikimedia Commons'
WHERE animal = 'Goat & Sheep' AND topic_name = 'PPR (Peste des Petits Ruminants)';
