-- B14, Dec 29 fix order: "QA Driver Bus One ... have no home terminal."
-- set_vehicle_primary_driver (1249/L21) auto-defaults a driver's
-- home_terminal_id to their vehicle's own first active route's origin
-- counter, but only at the moment of assignment -- this driver was
-- already assigned to QA-BUS-01 before that logic shipped, so it never
-- ran for them. QA-BUS-01's active Peshawar->Karachi route has an
-- unambiguous origin counter (GT Road Terminal, Peshawar). One-time
-- backfill, same narrow scope as 1345's B8 counter_id backfill.
--
-- "QA Driver Rawalpindi Two" is NOT touched here: their current
-- vehicle (QA-VERIFY-928) has no active route at all, so there is no
-- route origin to infer a terminal from -- a genuine data gap, not a
-- bug, and nothing to backfill without guessing.
UPDATE fleet_staff
SET home_terminal_id = 'e4e151c3-1dc0-4ba6-9f7a-339237492fac'
WHERE id = 'd8a0ebdd-115c-4f74-ad5f-898aeb6c2710'
  AND home_terminal_id IS NULL;

-- Read-only check: run after applying.
-- select id, home_terminal_id from fleet_staff where id = 'd8a0ebdd-115c-4f74-ad5f-898aeb6c2710';
