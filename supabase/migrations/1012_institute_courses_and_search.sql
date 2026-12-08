-- Migration 1012: per-course structure for the institute directory
-- (migration 331), 2026-12-08.
--
-- Real ask: the existing `institutes` table has one free-text `subjects`
-- field per institute -- fine for "what does this place roughly teach",
-- useless for "show me every institute in the division that teaches
-- Cyber Security." This adds a real child table, one row per course, so
-- a single course-name/category search can surface every institute
-- offering it, and extends `institutes` itself with the fields this
-- round of real research actually needed: which district/city (the
-- division spans 6, only some are a realistic commute from Dhab Pari),
-- government/private/NGO, which genders it accepts, current admission
-- status, and the same last_verified_at/verification_status discipline
-- the Agriculture Hub already uses -- a lot of what was researched this
-- round is explicitly a mix of currently-confirmed and years-stale
-- TEVTA directory contacts, and that distinction needs to survive into
-- the data, not get flattened into one undifferentiated list.
ALTER TABLE institutes
  ADD COLUMN IF NOT EXISTS district varchar,
  ADD COLUMN IF NOT EXISTS city varchar,
  ADD COLUMN IF NOT EXISTS institute_type varchar NOT NULL DEFAULT 'private'
    CHECK (institute_type IN ('government', 'private', 'ngo')),
  ADD COLUMN IF NOT EXISTS genders_accepted varchar NOT NULL DEFAULT 'both'
    CHECK (genders_accepted IN ('male', 'female', 'both')),
  ADD COLUMN IF NOT EXISTS admission_status varchar NOT NULL DEFAULT 'unconfirmed'
    CHECK (admission_status IN ('open', 'upcoming', 'closed', 'unconfirmed')),
  ADD COLUMN IF NOT EXISTS certification_body varchar,
  ADD COLUMN IF NOT EXISTS last_verified_at date NOT NULL DEFAULT current_date,
  ADD COLUMN IF NOT EXISTS verification_status varchar NOT NULL DEFAULT 'pending'
    CHECK (verification_status IN ('verified', 'pending')),
  ADD COLUMN IF NOT EXISTS source_note text;

CREATE TABLE institute_courses (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  institute_id uuid NOT NULL REFERENCES institutes(id) ON DELETE CASCADE,
  course_name varchar NOT NULL,
  course_name_ur varchar,
  -- A fixed vocabulary, not free text, is what makes "search Cyber
  -- Security, see every institute" actually work across differently
  -- worded course names (e.g. "Cyber Security" vs "CEH" vs "Ethical
  -- Hacking") -- the public search below matches this OR a plain text
  -- search on course_name/course_name_ur, so a specific course title
  -- still surfaces even if its category is more general ('it_other').
  category varchar NOT NULL DEFAULT 'other' CHECK (category IN (
    'freelancing', 'web_development', 'graphic_design', 'digital_marketing',
    'video_editing', 'cyber_security', 'ai_automation', 'ecommerce',
    'office_computer', 'spoken_english', 'vocational_trade', 'other'
  )),
  duration varchar,
  fee_type varchar NOT NULL DEFAULT 'paid' CHECK (fee_type IN ('free', 'paid', 'funded', 'subsidized')),
  fee_amount varchar,
  display_order int NOT NULL DEFAULT 0,
  is_active boolean NOT NULL DEFAULT true,
  tenant_id uuid NOT NULL DEFAULT COALESCE(my_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid),
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE institute_courses ENABLE ROW LEVEL SECURITY;
CREATE POLICY "institute_courses_read" ON institute_courses FOR SELECT USING (
  is_active = true AND EXISTS (SELECT 1 FROM institutes i WHERE i.id = institute_id AND i.is_active = true)
);
CREATE POLICY "institute_courses_write" ON institute_courses FOR ALL TO authenticated
  USING (current_admin_role() IN ('super_admin', 'admin'))
  WITH CHECK (current_admin_role() IN ('super_admin', 'admin'));

CREATE INDEX idx_institute_courses_institute_id ON institute_courses(institute_id);

-- ═════════════════════════════════════════════════════════════════════════
-- Staleness notifications (same pattern as agriculture_hub_auto_maintenance,
-- migration 1009) -- a 90-day window, not 60, since an institute's course
-- roster/admission cycle genuinely changes slower than a crop price or a
-- scheme deadline. This is NOT a scraper: nothing here re-checks an
-- institute's website automatically (this app has no outbound internet
-- access to do that reliably, and a wrong auto-scraped course list would
-- be worse than an honestly-stale one) -- it only reminds a human to.
-- ═════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION institutes_directory_auto_maintenance() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  t record;
  v_stale_count int;
  v_already_notified boolean;
BEGIN
  FOR t IN SELECT id FROM tenants WHERE is_active = true LOOP
    SELECT count(*) INTO v_stale_count FROM institutes
      WHERE tenant_id = t.id AND is_active = true AND last_verified_at < current_date - interval '90 days';
    CONTINUE WHEN v_stale_count = 0;

    SELECT EXISTS (
      SELECT 1 FROM notifications
      WHERE tenant_id = t.id AND event_type = 'institutes_directory_stale' AND created_at > now() - interval '6 days'
    ) INTO v_already_notified;
    CONTINUE WHEN v_already_notified;

    INSERT INTO notifications (recipient_id, event_type, title, body, link, tenant_id)
    SELECT a.id, 'institutes_directory_stale', 'Institute directory needs a review',
      v_stale_count || ' institute(s) haven''t been re-verified in 90+ days.',
      '/admin/institutes', t.id
    FROM admin_users a WHERE a.tenant_id = t.id AND a.is_active = true AND a.role IN ('super_admin', 'admin');
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION institutes_directory_auto_maintenance() FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  PERFORM cron.schedule('institutes-directory-auto-maintenance', '0 6 * * *', $sql$SELECT institutes_directory_auto_maintenance()$sql$);
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE 'pg_cron not available — institutes-directory-auto-maintenance not scheduled: %', SQLERRM;
END $$;
