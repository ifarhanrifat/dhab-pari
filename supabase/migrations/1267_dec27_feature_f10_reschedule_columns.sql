-- F10, Dec 27 fix order: "Rider reschedule with first change free above
-- an owner-set cutoff." reschedule_ride_booking already exists and
-- handles the mechanics of moving a booking to a new date/seats, but
-- has no concept of "first reschedule" or any cutoff/fee at all.
--
-- reschedule_count tracks how many times THIS booking has been moved,
-- so we can tell "first" from "subsequent." reschedule_cutoff_hours
-- and reschedule_fee_pkr are owner-settable per route (plain columns,
-- editable the same way every other route setting already is via a
-- direct update against vehicle_routes, gated by the existing
-- vehicle_routes_update RLS policy -- no new RPC needed for that).
alter table ride_bookings add column if not exists reschedule_count int not null default 0;
alter table vehicle_routes add column if not exists reschedule_cutoff_hours numeric not null default 24;
alter table vehicle_routes add column if not exists reschedule_fee_pkr numeric not null default 100;
