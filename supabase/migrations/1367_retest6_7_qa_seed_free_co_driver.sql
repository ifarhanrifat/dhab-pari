-- Dec 29 third live retest (round 4), item 7 -- QA-only test setup,
-- NOT a product fix. Written as a file so it's reviewable before
-- Rizwan applies it; touches no real fleet, no real driver, no real
-- route assignment outside this one QA fixture.
--
-- Confirmed live (read-only, this session): every one of the QA
-- Peshawar-Karachi fleet's 5 existing drivers is already committed
-- elsewhere on 2026-12-30/31 -- QA-BUS-01 (e3a42546-...) resolves no
-- co-driver at all ('no_driver'), and QA-BUS-02/QA-COA-03's own
-- "default" co-drivers both fail 1362's new rest-gap check (they're
-- each already driving a different QA bus the same day). So today no
-- QA route can actually be sold end-to-end by a retest.
--
-- Adds one brand-new QA driver with no login of its own (auth_user_id
-- left null -- this fixture only needs to exist for roster/duty-gate
-- purposes, never to sign in) and day-specifically assigns them as
-- QA-BUS-01's co-driver for Dec 30 and Dec 31 via the same
-- route_day_assignments row set_route_day_co_driver itself writes to
-- (that RPC needs an authenticated session's JWT claims that don't
-- exist inside a plain migration run, same reason 1358 seeded a fare
-- row directly rather than calling set_route_stop_fare). Leaves
-- fleet_staff_id (the *primary* driver override) null, same as
-- set_route_day_co_driver's own behavior when it only means to touch
-- the co-driver slot.
--
-- Check query, once applied:
--   select route_day_has_rest_violation('e3a42546-0b37-4944-b200-ea798cf0267c'::uuid, '2026-12-30'::date, 'b067eb10-9c7f-46e5-bd85-c6b7a1bf7317'::uuid) as violates_30,
--          route_day_has_rest_violation('e3a42546-0b37-4944-b200-ea798cf0267c'::uuid, '2026-12-31'::date, 'b067eb10-9c7f-46e5-bd85-c6b7a1bf7317'::uuid) as violates_31;
--   -- expect both false.
--   set local role authenticated;
--   set local request.jwt.claims = '{"sub":"14fb8c6d-2042-4ba9-a3da-05ee697f77fd","role":"authenticated"}';
--   select * from effective_route_co_driver('e3a42546-0b37-4944-b200-ea798cf0267c'::uuid, '2026-12-30'::date);
--   -- expect fleet_staff_id = 'b067eb10-9c7f-46e5-bd85-c6b7a1bf7317', via = 'override' (or whatever
--   -- effective_route_co_driver's own override tier reports).

INSERT INTO portal_users (id, full_name, mobile, is_active)
VALUES ('524f1043-1c1e-421f-8e4f-cef7025caec2', 'QA Driver Rawalpindi Three', '03211000017', true);

INSERT INTO fleet_staff (id, fleet_id, portal_user_id, role)
VALUES ('b067eb10-9c7f-46e5-bd85-c6b7a1bf7317', '0ad2186e-6cd6-4369-81f2-74bda2d30558', '524f1043-1c1e-421f-8e4f-cef7025caec2', 'driver');

INSERT INTO route_day_assignments (route_id, assignment_date, fleet_staff_id, co_driver_fleet_staff_id, co_driver_touched)
VALUES
  ('e3a42546-0b37-4944-b200-ea798cf0267c', '2026-12-30', NULL, 'b067eb10-9c7f-46e5-bd85-c6b7a1bf7317', true),
  ('e3a42546-0b37-4944-b200-ea798cf0267c', '2026-12-31', NULL, 'b067eb10-9c7f-46e5-bd85-c6b7a1bf7317', true)
ON CONFLICT (route_id, assignment_date) DO UPDATE SET co_driver_fleet_staff_id = excluded.co_driver_fleet_staff_id, co_driver_touched = true;
