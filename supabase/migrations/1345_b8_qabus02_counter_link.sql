-- B8, Dec 29 fix order: "the 9 PM QA-BUS-02 departure from Peshawar is
-- missing" from the terminal page. Root cause confirmed via a
-- read-only query: QA-BUS-02's route (id 1a209a7e-81d3-41f9-922f-
-- 431decbac141, Peshawar->Karachi, 21:00:00, is_active, runs today's
-- day-of-week) has two route_stops rows (Peshawar stop_order 0,
-- Karachi stop_order 1000000) with counter_id left NULL on both --
-- public_terminal_departures (1333) joins on
-- route_stops.counter_id = p_counter_id, so with no link at all this
-- route can never appear on ANY terminal page, no matter which
-- counter a visitor is looking at. The matching fleet_counters rows
-- already exist for this exact fleet (QA Peshawar-Karachi Coaches):
-- "GT Road Terminal" (Peshawar) and "Sohrab Goth Terminal" (Karachi) --
-- confirmed unambiguous by an exact city-name match, one counter each,
-- same fleet_id as this route's own vehicle. Only linking these two
-- specific rows -- a system-wide scan found 13 total route_stops with
-- a null counter_id, but only these 2 have an unambiguous single
-- matching counter for their fleet; the other 11 have no counter row
-- to link to at all and are left untouched rather than guessed at.
UPDATE route_stops SET counter_id = 'e4e151c3-1dc0-4ba6-9f7a-339237492fac'
  WHERE id = '5ddb2bcc-2bcc-40fd-8785-d71feaac9eed';
UPDATE route_stops SET counter_id = 'bf5a8ea2-d0d9-4395-bd36-0bc50e57b085'
  WHERE id = 'dbab8246-d674-4bb9-bda3-2497f2ce7186';

-- Read-only check: run after applying.
-- select * from public_terminal_departures('e4e151c3-1dc0-4ba6-9f7a-339237492fac');
-- should now include QA-BUS-02's 21:00:00 outbound departure to Karachi.
