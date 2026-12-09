-- Real finding, not a bug: a brand-new 'upcoming' project gets
-- upcoming_since = now() (project_proposal_defaults_trigger, 139), and
-- public_read_projects (359, later altered to add donor-tier early
-- access) keeps it hidden from anyone below the top donor badge tiers
-- for project_early_access_hours (default 24) after that. That's why
-- the 3 demo proposals seeded in 1026 showed on the homepage for no
-- one yet -- working exactly as designed, just not what's wanted for
-- a demo meant to be visible right away. Backdating only these 3 rows'
-- upcoming_since past the 24h window so they clear the gate now --
-- the setting/trigger/policy itself is untouched, so a genuinely new
-- future proposal still gets the real early-access window.
UPDATE projects SET upcoming_since = now() - interval '48 hours'
WHERE title IN (
  'پروجیکٹ نمبر 13، گاؤں کے مرکزی چوک میں سولر لائٹس – فیز 2',
  'پروجیکٹ نمبر 14، بچوں کے لیے کھیل کا میدان',
  'پروجیکٹ نمبر 15، مین روڈ پر شجر کاری مہم'
) AND status = 'upcoming' AND tenant_id = 'bf9e4815-4104-472a-ab32-114171b7e34d';
