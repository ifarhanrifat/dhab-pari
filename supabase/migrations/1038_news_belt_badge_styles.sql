-- Real ask, 2026-12-10: the four belt categories (weather alert,
-- emergency, committee notice, sponsored/paid ilan) should each show
-- a distinctive, eye-catching label chip, picked from a set of CSS
-- styles in Admin Settings -- with a "no style" option too. Values
-- are one of: none, pulse, blink, glow, shimmer, gradient, flash,
-- glitch, bounce, fire, underline (the belt-fx-* classes in
-- globals.css). Same seeding convention as 994 -- relies on
-- site_settings.tenant_id's own default (COALESCE(my_tenant_id(), ...))
-- to land under dhab-pari when run with no session; the settings page
-- already falls back sensibly ('none') for any tenant with no row yet.
INSERT INTO site_settings (key, value, description) VALUES
  ('belt_style_weather', 'glow', 'Label style for weather alerts on the news belt'),
  ('belt_style_emergency', 'flash', 'Label style for emergency appeals on the news belt'),
  ('belt_style_ilan', 'pulse', 'Label style for committee notices on the news belt'),
  ('belt_style_paid_ilan', 'shimmer', 'Label style for sponsored/paid ads on the news belt')
ON CONFLICT (tenant_id, key) DO NOTHING;
