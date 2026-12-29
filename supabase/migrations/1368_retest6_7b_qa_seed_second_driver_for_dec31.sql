-- Follow-up to 1367, found by real-call testing right after applying
-- it: QA-BUS-01's own route_duration_min is 1440 (a deliberate 24h+
-- "monster route" in the QA fixture, route_busy_window actually
-- reports a ~48h window for it) -- assigning the SAME co-driver on
-- Dec 30 AND Dec 31 makes those two occurrences of their OWN duty
-- overlap each other with no 10h rest between them. Confirmed live:
-- route_day_has_rest_violation(..., '2026-12-30', <1367's driver>)
-- came back true for exactly this reason (Dec 31's assignment of the
-- same person was the conflicting "other duty" found).
--
-- Fix: a second, equally free QA-only driver for Dec 31 specifically,
-- so each date gets its own dedicated co-driver instead of one person
-- double-booked against themselves. 1367's driver (b067eb10-...)
-- keeps the Dec 30 assignment only.
--
-- Check query, once applied:
--   select route_day_has_rest_violation('e3a42546-0b37-4944-b200-ea798cf0267c'::uuid, '2026-12-30'::date, 'b067eb10-9c7f-46e5-bd85-c6b7a1bf7317'::uuid) as violates_30,
--          route_day_has_rest_violation('e3a42546-0b37-4944-b200-ea798cf0267c'::uuid, '2026-12-31'::date, '64284411-d1f2-4118-a52b-0c6293341673'::uuid) as violates_31;
--   -- expect both false.

INSERT INTO portal_users (id, full_name, mobile, is_active)
VALUES ('ac239942-cf19-46a8-94ae-18295fdd1d0e', 'QA Driver Rawalpindi Four', '03211000018', true);

INSERT INTO fleet_staff (id, fleet_id, portal_user_id, role)
VALUES ('64284411-d1f2-4118-a52b-0c6293341673', '0ad2186e-6cd6-4369-81f2-74bda2d30558', 'ac239942-cf19-46a8-94ae-18295fdd1d0e', 'driver');

UPDATE route_day_assignments
SET co_driver_fleet_staff_id = '64284411-d1f2-4118-a52b-0c6293341673'
WHERE route_id = 'e3a42546-0b37-4944-b200-ea798cf0267c' AND assignment_date = '2026-12-31';
