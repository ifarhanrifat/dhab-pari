-- Round-4-retest leftover 0.3: roster showed "تبدیلی درکار" (needs
-- cover) for QA-BUS-01's MAIN driver on Dec 30/31, even though the
-- route sells fine with the day-specific co-driver from 1367/1368.
--
-- Root cause traced to 1367/1368 themselves, not a general app bug:
-- those migrations inserted route_day_assignments rows with
-- fleet_staff_id = NULL (intending "don't override the main driver,
-- only set a co-driver"). But effective_route_driver() treats any
-- existing row for (route_id, date) as an explicit override, and a
-- NULL fleet_staff_id on that row means "explicitly needs a new
-- driver" (via='needs_cover'), not "no override". The real
-- set_route_day_co_driver() RPC already guards against exactly this:
-- when creating a NEW row it seeds fleet_staff_id with the date's
-- current effective_route_driver() result, specifically so adding a
-- co-driver override never blanks out the main driver. 1367/1368's
-- raw INSERT (bypassing the RPC, since it needs real JWT claims
-- unavailable in a migration) didn't do that same seeding.
--
-- Fix: seed fleet_staff_id with QA-BUS-01's real default main driver
-- ("QA Driver Bus One", confirmed via effective_route_driver), same
-- value the RPC itself would have used.
--
-- Check query, once applied:
--   select row->>'the_date', row->>'driver_name', row->>'via'
--   from jsonb_array_elements(fleet_route_roster('0ad2186e-6cd6-4369-81f2-74bda2d30558'::uuid, '2026-12-30'::date, '2026-12-31'::date)) row
--   where row->>'route_id' = 'e3a42546-0b37-4944-b200-ea798cf0267c';
--   -- expect driver_name='QA Driver Bus One', via='roster_override' on both dates.

UPDATE route_day_assignments
SET fleet_staff_id = 'd8a0ebdd-115c-4f74-ad5f-898aeb6c2710'
WHERE route_id = 'e3a42546-0b37-4944-b200-ea798cf0267c' AND assignment_date IN ('2026-12-30', '2026-12-31') AND fleet_staff_id IS NULL;
