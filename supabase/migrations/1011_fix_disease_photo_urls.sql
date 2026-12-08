-- Migration 1011: fix broken disease/livestock photo URLs, 2026-12-08.
--
-- User report: "not a single image is displaying." Root cause: migration
-- 1010 guessed Commons' Special:FilePath redirect URLs
-- (commons.wikimedia.org/wiki/Special:FilePath/<name>) without ever
-- being able to confirm them, because commons.wikimedia.org itself
-- was unreachable from every fetch attempt all session (connection
-- reset every single time) -- so those filenames were never actually
-- verified against the real file, just inferred from an AI-summarized
-- read of a Wikipedia article page, which can paraphrase a filename
-- rather than transcribe it exactly.
--
-- Real fix: Wikipedia's own REST API (en.wikipedia.org/api/rest_v1/
-- page/media-list/<title>, which WAS reachable) returns the exact,
-- currently-live thumbnail URL for every image embedded in a page, as
-- machine-readable JSON -- no guessing, no hash-path invention. Every
-- URL below was pulled verbatim from that API's real response for the
-- same seven images migration 1010 intended to use.
UPDATE ag_disease_guides SET photo_url = 'https://thumb.wikimedia.org/wikipedia/commons/thumb/d/dd/Stripe_rust_on_wheat.jpg/500px-Stripe_rust_on_wheat.jpg'
WHERE crop = 'Wheat' AND disease_name = 'Yellow Rust (Stripe Rust)';

UPDATE ag_disease_guides SET photo_url = 'https://thumb.wikimedia.org/wikipedia/commons/thumb/a/aa/Late_blight_on_potato_leaf_2.jpg/500px-Late_blight_on_potato_leaf_2.jpg'
WHERE crop = 'Potato' AND disease_name = 'Late Blight';

UPDATE ag_disease_guides SET photo_url = 'https://thumb.wikimedia.org/wikipedia/commons/thumb/a/ac/Spodoptera_frugiperda_caterpillar01.jpg/500px-Spodoptera_frugiperda_caterpillar01.jpg'
WHERE crop = 'Maize' AND disease_name = 'Fall Armyworm';

UPDATE ag_livestock_guides SET photo_url = 'https://upload.wikimedia.org/wikipedia/commons/5/5c/Shorthorn_heifer_foot-and-mouth_disease1.png'
WHERE animal = 'Cattle & Buffalo' AND topic_name = 'Foot and Mouth Disease (FMD)';

UPDATE ag_livestock_guides SET photo_url = 'https://thumb.wikimedia.org/wikipedia/commons/thumb/a/a9/Lumpy_Skin_Disease_01.jpg/500px-Lumpy_Skin_Disease_01.jpg'
WHERE animal = 'Cattle & Buffalo' AND topic_name = 'Lumpy Skin Disease (LSD)';

UPDATE ag_livestock_guides SET photo_url = 'https://thumb.wikimedia.org/wikipedia/commons/thumb/7/75/CSIRO_ScienceImage_325_The_Poultry_Killing_Newcastle_Disease.jpg/500px-CSIRO_ScienceImage_325_The_Poultry_Killing_Newcastle_Disease.jpg'
WHERE animal = 'Poultry' AND topic_name = 'Newcastle Disease';

UPDATE ag_livestock_guides SET photo_url = 'https://thumb.wikimedia.org/wikipedia/commons/thumb/a/a6/Oviete_pesse_efouwaedje_divins_lepes.jpg/250px-Oviete_pesse_efouwaedje_divins_lepes.jpg'
WHERE animal = 'Goat & Sheep' AND topic_name = 'PPR (Peste des Petits Ruminants)';
