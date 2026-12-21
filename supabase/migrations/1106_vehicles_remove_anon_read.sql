-- Security review finding (Batch 1 item 2, partial — see session notes
-- for the remainder): vehicles had a single SELECT policy with no
-- `TO` clause at all — USING (true) applies to every role including
-- anon, so anyone with just the public anon key could read every
-- column of every vehicle in every tenant: owner_mobile,
-- owner_whatsapp, bank_account_number, easypaisa_number,
-- current_lat/current_lng, everything.
--
-- This migration closes the anon/signed-out exposure completely —
-- the single biggest part of the hole — without changing behavior
-- for any of this app's ~50 existing authenticated call sites that
-- read other users' vehicle rows for legitimate reasons (route/booking
-- detail panels, the admin console, fleet listings, etc.): the policy
-- now requires `authenticated`, nothing else changes.
--
-- What this migration deliberately does NOT yet do: column-level
-- masking of bank_account_number/easypaisa_number/current_lat/
-- current_lng/owner_whatsapp so that only the vehicle's own owner or
-- an admin (not just any other signed-in portal user) can read them.
-- Postgres RLS is row-level, not column-level, and admin_users and
-- portal_users share the same `authenticated` Postgres role — doing
-- this properly needs either a masking view (and switching every one
-- of those ~50 read call sites over to it) or splitting these columns
-- into a separate, tightly-RLS'd table (and migrating every writer,
-- including the live-location-update path other features depend on).
-- Both are real, higher-risk refactors flagged separately rather than
-- rushed into this pass.

DROP POLICY IF EXISTS "public_read_vehicles" ON vehicles;
CREATE POLICY "vehicles_read_authenticated" ON vehicles FOR SELECT TO authenticated USING (true);
