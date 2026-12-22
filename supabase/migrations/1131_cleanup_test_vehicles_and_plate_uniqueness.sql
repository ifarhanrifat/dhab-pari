-- Real gap found live, 2026-12-22: duplicate vehicle plate numbers
-- with no unique constraint at all -- traced to a batch of seeded QA
-- vehicles (ZZZ-9001..9005, each duplicated, plus one duplicate of
-- TEST-001) left live after a past QA pass.
--
-- First attempt at this was a hard DELETE of all 11 rows -- aborted
-- live (nothing applied, confirmed after) once Postgres's own FK
-- constraints caught real linked history on most of them: rental_
-- bookings, negotiation_threads, shadi_vehicle_requests, accounts,
-- city_purchase_invitations, equipment_bookings. That's real test
-- transaction data from the same QA pass, not orphaned rows, and
-- untangling it (accounts rows in particular may carry posted
-- vouchers) is a bigger, separate job than a plate-uniqueness fix.
-- Flagging instead of deleting: is_test = true marks them for a
-- deliberate future cleanup pass, and renaming only the duplicate
-- plate (not touching the row otherwise) resolves the uniqueness
-- conflict without touching any linked data at all.
--
-- TEST-001's second row (owner رضوان اقبال) is a real vehicle that
-- happens to carry that plate -- left completely untouched; only the
-- other TEST-001 row (owner "TEST - Asif Mehmood") is flagged/renamed.
ALTER TABLE vehicles ADD COLUMN IF NOT EXISTS is_test boolean NOT NULL DEFAULT false;

UPDATE vehicles SET is_test = true WHERE id IN (
  'fd8b4e84-b82a-4377-8f2d-1f4d9f019791', '4e20062a-ac27-410e-9683-6d82e35e774d',
  'cc6c7136-c60a-4d32-a9f0-4c08bfb1aa66', 'cee2fa9f-3955-473e-8b22-52859019f2b7',
  '1454eeee-700e-4af6-b390-0371054e6892',
  'f38078e3-ae7d-463d-a42e-28606b416497', '570bc82d-3fef-47aa-a871-4d4f37c8aaa0',
  'c8395b0d-e88b-4744-a8e5-f4d6ce31fe1a', 'efc5b98c-a80a-4592-8c17-a3e5b2d1dd4c',
  'bf4da1c4-55b8-451d-8ce0-3cbdd66e0773', 'a56e4f94-5fe7-493d-bcda-d960330d73b4'
);

UPDATE vehicles SET vehicle_number = vehicle_number || '-B' WHERE id IN (
  'a56e4f94-5fe7-493d-bcda-d960330d73b4',  -- ZZZ-9001 (2nd)
  'efc5b98c-a80a-4592-8c17-a3e5b2d1dd4c',  -- ZZZ-9002 (2nd)
  '570bc82d-3fef-47aa-a871-4d4f37c8aaa0',  -- ZZZ-9003 (2nd)
  '4e20062a-ac27-410e-9683-6d82e35e774d',  -- ZZZ-9004 (2nd)
  'cee2fa9f-3955-473e-8b22-52859019f2b7',  -- ZZZ-9005 (2nd)
  '1454eeee-700e-4af6-b390-0371054e6892'   -- TEST-001's fake row, not رضوان اقبال's real one
);

ALTER TABLE vehicles ADD CONSTRAINT vehicles_vehicle_number_key UNIQUE (vehicle_number);

-- Not yet wired into any rider-facing search filter -- vehicles' own
-- RLS read policy is shared by owner-management, admin-management and
-- rider-search call sites, and this session's earlier multi-tenancy
-- work (Phase 2/3) found real cross-tenant leaks from exactly this
-- kind of policy change made without dedicated testing. Filtering
-- is_test out of search belongs in its own pass with the same real-
-- second-account verification that work used, not bundled here.
