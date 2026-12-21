-- Batch 5: GupShup's catalogue card links to the portal (e.g. "browse
-- this shop's catalogue", "view this order") via a plain cross-domain
-- <a target="_blank">. Traced why that breaks sign-in: GupShup's own
-- login (src/app/login/page.tsx there) calls dhab-pari's
-- /api/portal/login directly with credentials:include, so the
-- resulting session cookie lives in GupShup's OWN Capacitor WebView
-- cookie jar. capacitor.config.ts scopes allowNavigation to GupShup's
-- own domain only (on purpose -- its own comment explains why), so
-- any cross-domain link hands off to the device's SYSTEM browser,
-- which has a completely separate, empty cookie jar. A signed-in
-- buyer tapping a catalogue card lands on a portal login page.
--
-- portal_sso_handoffs backs a short-lived, single-use handoff: GupShup
-- mints a token (bound to its own already-valid session) right before
-- sending the user to a portal link, then the system browser redeems
-- it once, server-side, to bootstrap the SAME session there via
-- Supabase's own generateLink/verifyOtp (no passwords, no copying raw
-- auth tokens across origins). 90-second TTL and used_at enforce
-- single-use independent of whatever Supabase's project-wide magic-
-- link expiry happens to be set to.

CREATE TABLE portal_sso_handoffs (
  id text PRIMARY KEY,
  hashed_token text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  used_at timestamptz
);
ALTER TABLE portal_sso_handoffs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON portal_sso_handoffs FROM PUBLIC, anon, authenticated;
