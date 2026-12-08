-- Migration 1009: real content for the empty crop_prices board, plus a
-- genuine "auto update" system for the whole Agriculture Hub, 2026-12-08.
--
-- Price board: real, live Chakwal-specific mandi spot prices (groundnut,
-- chana, local wheat) turned out to NOT exist anywhere searchable --
-- there is no Pakistani equivalent of India's Agmarknet/eNAM, and every
-- aggregator that came up was either Indian Punjab (different market,
-- different currency) or many months stale. Rather than invent a spot
-- price a farmer could act on, this only seeds figures that are real,
-- dated, and government/manufacturer-published: Punjab's own wheat
-- support price, and the two fertilizers' manufacturer-published retail
-- prices -- each with a source_note (new column) saying exactly where
-- the number came from and how fresh it is, instead of presenting a
-- bare number as if it were live. Groundnut/chana are deliberately left
-- for the committee to enter from a real Arthi/commission-agent check,
-- same reasoning the hub already applies to scheme figures and phone
-- numbers: a verified human source beats an unverifiable scrape.
ALTER TABLE crop_prices ADD COLUMN IF NOT EXISTS source_note varchar;

INSERT INTO crop_prices (commodity, commodity_ur, price, unit, category, source_note, display_order) VALUES
('Wheat (government support price)', 'گندم (حکومتی امدادی قیمت)', 4500, 'per_40kg', 'crop',
 'Punjab Govt-announced support price for the 2026-27 season (reported Oct 2026) -- this is the official floor price, not today''s open-market/mandi spot rate, which moves daily. Confirm with your local Food Department office or Arthi before relying on it for a sale.', 1),
('Urea (granular, 50kg bag)', 'یوریا (گرینیولر، 50 کلو بیگ)', 4750, 'per_bag', 'input',
 'FFC manufacturer retail price, announced Jun 2026 -- fertilizer prices move with government subsidy changes; confirm current price with your local dealer before buying.', 2),
('DAP (50kg bag)', 'ڈی اے پی (50 کلو بیگ)', 14650, 'per_bag', 'input',
 'NFDC average retail price, Apr 2026 -- confirm current price with your local dealer before buying.', 3);

-- ═════════════════════════════════════════════════════════════════════════
-- Auto-update system
-- ═════════════════════════════════════════════════════════════════════════
-- The hub is deliberately admin-curated, not scraped (ag_schemes' own
-- migration comment: a scraper mainly saves typing a title, not
-- judgment -- a human still has to verify a government figure before a
-- farmer acts on it). So "auto update" here means two things that ARE
-- safe to automate without trusting an uncontrolled external source:
--
-- 1. Auto-closing a scheme once its own stated deadline has passed --
--    pure internal housekeeping on data we already hold, not a fetch.
-- 2. A real, unprompted notification to admins when content is going
--    stale (schemes/centers not re-verified in 60+ days, prices not
--    touched in 14+ days) -- so staleness gets found without an admin
--    having to remember to go check the agriculture page on their own.
CREATE OR REPLACE FUNCTION agriculture_hub_auto_maintenance() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  t record;
  v_stale_schemes int;
  v_stale_centers int;
  v_stale_prices int;
  v_already_notified boolean;
BEGIN
  -- 1. Auto-close schemes whose own deadline has passed.
  UPDATE ag_schemes SET status = 'closed'
  WHERE status <> 'closed' AND deadline IS NOT NULL AND deadline < current_date;

  -- 2. Per-tenant staleness notification, debounced so admins get at
  -- most one of these every ~7 days per tenant rather than a fresh one
  -- every time this runs (daily).
  FOR t IN SELECT id FROM tenants WHERE is_active = true LOOP
    SELECT count(*) INTO v_stale_schemes FROM ag_schemes
      WHERE tenant_id = t.id AND is_active = true AND last_verified_at < current_date - interval '60 days';
    SELECT count(*) INTO v_stale_centers FROM ag_help_centers
      WHERE tenant_id = t.id AND is_active = true AND last_verified_at < current_date - interval '60 days';
    SELECT count(*) INTO v_stale_prices FROM crop_prices
      WHERE tenant_id = t.id AND updated_at < now() - interval '14 days';

    CONTINUE WHEN v_stale_schemes = 0 AND v_stale_centers = 0 AND v_stale_prices = 0;

    SELECT EXISTS (
      SELECT 1 FROM notifications
      WHERE tenant_id = t.id AND event_type = 'agriculture_hub_stale' AND created_at > now() - interval '6 days'
    ) INTO v_already_notified;
    CONTINUE WHEN v_already_notified;

    INSERT INTO notifications (recipient_id, event_type, title, body, link, tenant_id)
    SELECT a.id, 'agriculture_hub_stale', 'Agriculture Hub needs a review',
      concat_ws(', ',
        CASE WHEN v_stale_schemes > 0 THEN v_stale_schemes || ' scheme(s)' END,
        CASE WHEN v_stale_centers > 0 THEN v_stale_centers || ' help center(s)' END,
        CASE WHEN v_stale_prices > 0 THEN v_stale_prices || ' price(s)' END
      ) || ' haven''t been re-verified recently.',
      '/admin/agriculture', t.id
    FROM admin_users a WHERE a.tenant_id = t.id AND a.is_active = true AND a.role IN ('super_admin', 'admin');
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION agriculture_hub_auto_maintenance() FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  PERFORM cron.schedule('agriculture-hub-auto-maintenance', '0 6 * * *', $sql$SELECT agriculture_hub_auto_maintenance()$sql$);
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE 'pg_cron not available — agriculture-hub-auto-maintenance not scheduled: %', SQLERRM;
END $$;
