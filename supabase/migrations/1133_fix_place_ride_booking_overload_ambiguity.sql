-- Real bug self-caused in 1132, 2026-12-22: CREATE OR REPLACE with a
-- different parameter list creates a second overload instead of
-- replacing the old one -- the exact gotcha 1126's own comment already
-- documented, missed here. Two real existing callers
-- (buses/page.tsx's cross-tenant place_ride_booking call,
-- travel/page.tsx's book_standalone_return_seat call) pass only the
-- original, smaller named-param set, which now matches BOTH overloads
-- (every added param has a default) -- Postgres would raise "function
-- is not unique" on those calls. Drop the stale 10/6-param signatures;
-- the 12/8-param versions already cover every existing caller via
-- their own defaults.
DROP FUNCTION IF EXISTS public.place_ride_booking(uuid, date, integer, character varying, text, uuid, uuid, integer[], numeric, numeric);
DROP FUNCTION IF EXISTS public.book_standalone_return_seat(uuid, date, uuid, character varying, text, integer);
