-- Draft only, per Rizwan's request via the relayed recheck note --
-- NOT applied. fleet_counters.city/name are the departures board's own
-- page title (e.g. "Peshawar · GT Road Terminal") and have no Urdu
-- counterpart today, unlike vehicle_routes.origin_ur/destination_ur
-- which already exist and are populated elsewhere. Two new nullable
-- columns, additive only -- no existing reader is affected until a row
-- actually has a value in them, and no RPC is changed here (that's a
-- separate, later step: once these columns exist and have real data,
-- my_terminal_departures_board()/fleet_vehicle_schedule() would need
-- their own small additive change to select and return them, mirroring
-- 1145's pattern for vehicle_routes).
--
-- Real cost this doesn't solve by itself: the column existing doesn't
-- give any fleet_counters row an Urdu value -- that's manual data entry
-- (or a translation pass) per counter, same gap 1145's own comment
-- flagged for this table.
--
-- WRITE ONLY -- do not run against the live database without asking
-- Rizwan first, per standing instruction.
ALTER TABLE fleet_counters
  ADD COLUMN IF NOT EXISTS city_ur varchar,
  ADD COLUMN IF NOT EXISTS name_ur varchar;
