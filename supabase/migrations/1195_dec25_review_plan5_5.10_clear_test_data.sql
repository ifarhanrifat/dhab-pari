-- Plan 5, item 5.10: "Clear test data" (R20, AD5).
-- Review: "Test alerts from 13 days ago and leftover vehicles such
-- as QA-VERIFY-928 still show to users."
--
-- Confirmed live, both real and currently user-facing:
--
-- 1. 19 portal_notifications rows, title "Weather Alert", body
--    literally "TEST (not real weather) — demoing the new belt
--    badge styles for 24h", dated 2026-12-10 (14 days before this
--    migration) and still unread. A demo broadcast that was never
--    cleaned up after its own stated 24h window. Deleted outright --
--    notifications are leaf records, nothing references them, and
--    this one's own text says it was never meant to last.
--
-- 2. 20 vehicles rows -- QA-VERIFY-928, QA-922-TEST, and TEST-001
--    through TEST-017 (plus TEST-001-B) -- all is_active = true,
--    all confirmed unused by the test:roles suite, all with zero
--    real bookings. Two (QA-922-TEST: Multan-Lahore, TEST-002:
--    Dhab Pari-Rawalpindi) have a live, active, zero-booking route
--    a real rider could stumble onto in search right now. Deactivated
--    (is_active = false) rather than deleted -- same reversible
--    pattern as every other test-fixture cleanup this plan, and the
--    rows stay available if whoever created them still needs them
--    for something.

delete from portal_notifications
where title = 'Weather Alert' and body ilike '%TEST (not real weather)%';

update vehicles set is_active = false
where vehicle_number in (
  'QA-VERIFY-928', 'QA-922-TEST',
  'TEST-001', 'TEST-001-B', 'TEST-002', 'TEST-003', 'TEST-004', 'TEST-005',
  'TEST-006', 'TEST-007', 'TEST-008', 'TEST-009', 'TEST-010', 'TEST-011',
  'TEST-012', 'TEST-013', 'TEST-014', 'TEST-015', 'TEST-016', 'TEST-017'
) and is_active = true;
