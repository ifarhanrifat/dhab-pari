-- Found during the Dec 28 follow-up pass's final role-test run, not on
-- any checklist: two real, live overload-ambiguity bugs (PGRST203),
-- both from the exact "DROP old function signature in same migration"
-- mistake this project has a standing rule about.
--
-- start_route_run: migration 1301 (c4_late_start_reason_and_owner_notify)
-- added a p_delay_reason param via CREATE OR REPLACE
-- FUNCTION start_route_run(uuid, varchar, text DEFAULT NULL) without
-- dropping the pre-existing 2-arg start_route_run(uuid, varchar)
-- (last redefined at 990/975). Both signatures are live at once, so
-- PostgREST can no longer choose between them for a 2-arg call --
-- confirmed live via the role-test suite: "Could not choose the best
-- candidate function between: public.start_route_run(p_route_id =>
-- uuid, p_direction => character varying), public.start_route_run(...,
-- p_delay_reason => character varying)". Every real call site already
-- uses the 3-arg form (the only one with p_delay_reason wired up), so
-- the 2-arg one is pure dead weight now.
--
-- accept_ride_booking_seat: same mistake, migration 1303
-- (g3_zero_amount_claims_and_badge_count) added p_reason via CREATE OR
-- REPLACE FUNCTION accept_ride_booking_seat(uuid, text DEFAULT NULL)
-- without dropping the pre-existing 1-arg accept_ride_booking_seat(uuid)
-- (last redefined at 1151/1150). Same live PGRST203 ambiguity,
-- confirmed the same way.

DROP FUNCTION IF EXISTS public.start_route_run(uuid, varchar);
REVOKE ALL ON FUNCTION public.start_route_run(uuid, varchar, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_route_run(uuid, varchar, text) TO authenticated;

DROP FUNCTION IF EXISTS public.accept_ride_booking_seat(uuid);
REVOKE ALL ON FUNCTION public.accept_ride_booking_seat(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_ride_booking_seat(uuid, text) TO authenticated;
