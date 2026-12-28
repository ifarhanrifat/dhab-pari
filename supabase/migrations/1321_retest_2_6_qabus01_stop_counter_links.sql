-- Retest fix order, item 2.6: "chalan says Peshawar route doesn't
-- pass the Peshawar terminal for QA Staff Peshawar Counter on
-- QA-BUS-01."
--
-- Confirmed live: QA-BUS-01's route (Peshawar -> Karachi) has a real
-- "Peshawar" stop at stop_order 0 -- it's the route's own origin --
-- but every stop on this route has counter_id = NULL, never linked
-- to a real fleet_counters row. Whatever reads "does this route pass
-- this terminal" for the chalan/staff-assignment view goes by
-- route_stops.counter_id, not the stop's label, so a staff member
-- tied to a real counter (qastaffpeshawar -> GT Road Terminal,
-- e4e151c3-1dc0-4ba6-9f7a-339237492fac) sees "doesn't pass" even
-- though the stop named Peshawar is right there.
--
-- Data-only migration, no function change -- links QA-BUS-01's
-- Peshawar/Multan/Karachi stops to the real fleet_counters rows that
-- already exist for this fleet and already match by city (the same
-- ones qastaffpeshawar/qastaffkarachi are themselves assigned to).
-- Lahore has no fleet_counters row in this QA fleet at all, so that
-- stop is left unlinked -- correct, not a gap, since no staff member
-- manages a stop there.
UPDATE route_stops SET counter_id = 'e4e151c3-1dc0-4ba6-9f7a-339237492fac'
  WHERE id = '33fa5b54-6c5d-472d-8b29-6b7fd87cec93'; -- Peshawar -> GT Road Terminal

UPDATE route_stops SET counter_id = 'ea8c18ee-d058-45e2-80f7-9311d7921866'
  WHERE id = '173b54f2-ef80-4d6c-b62e-c8b4512811da'; -- Multan -> Multan General Bus Stand

UPDATE route_stops SET counter_id = 'bf5a8ea2-d0d9-4395-bd36-0bc50e57b085'
  WHERE id = '17b321e1-8e2f-4f5f-8fa5-bd3f7c4c5022'; -- Karachi -> Sohrab Goth Terminal

-- Read-only check after applying: all three should show their real
-- counter name/city, Lahore should stay null.
-- SELECT rs.label, rs.counter_id, fc.name, fc.city FROM route_stops rs
--   LEFT JOIN fleet_counters fc ON fc.id = rs.counter_id
--   WHERE rs.route_id = 'e3a42546-0b37-4944-b200-ea798cf0267c' ORDER BY rs.stop_order;
