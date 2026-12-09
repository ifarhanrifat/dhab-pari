-- Migration 1018: lower Dhab Pari's home-city City Purchase delivery
-- fees, 2026-12-09.
--
-- Real ask: "the fee is too high for the local city purchase, right now
-- charges will be 300, the after 1 hour 250, after 3 hour 200 and after
-- 4 hours 150" -- maps directly onto the existing 4 urgency tiers
-- (urgent/"right now", 2hr, 3hr, standard/"4hr"), each one exactly
-- Rs 100 below its current value. Scoped to Dhab Pari's own tenant_id
-- only -- these are per-village settings by design (city_purchase_
-- setting() falls back to a global default otherwise), and the ask was
-- about this village's own rates, not every tenant's. The out-of-city
-- (outstation) fee is untouched -- not mentioned, and it's a
-- genuinely different trip, not a tier of this same schedule.
UPDATE site_settings SET value = '300' WHERE key = 'city_purchase_city_fee_now_pkr' AND tenant_id = 'bf9e4815-4104-472a-ab32-114171b7e34d';
UPDATE site_settings SET value = '250' WHERE key = 'city_purchase_city_fee_2h_pkr' AND tenant_id = 'bf9e4815-4104-472a-ab32-114171b7e34d';
UPDATE site_settings SET value = '200' WHERE key = 'city_purchase_city_fee_3h_pkr' AND tenant_id = 'bf9e4815-4104-472a-ab32-114171b7e34d';
UPDATE site_settings SET value = '150' WHERE key = 'city_purchase_city_fee_4h_pkr' AND tenant_id = 'bf9e4815-4104-472a-ab32-114171b7e34d';
