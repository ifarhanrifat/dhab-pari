-- Migration 1283 (F4, gender-aware seating) had to DROP and recreate
-- place_ride_booking to add a new trailing parameter -- a bare CREATE
-- FUNCTION always defaults to EXECUTE granted to PUBLIC, silently
-- undoing 1159's project-wide anon/PUBLIC revoke for this one
-- function. place_ride_booking requires a real signed-in rider
-- (current_portal_user_id()) and was never on 1159's deliberate
-- allowlist (scripts/public-function-allowlist.json), so this is a
-- straight regression, not an exception -- restore the 1159 rule for
-- it specifically.
--
-- Checked every DROP FUNCTION this session wrote (1240, 1268, 1283,
-- 1284) against live grants: all four regressed the same way, not
-- just this one -- none of the four are on the allowlist. Fixing all
-- four here rather than just the one asked about, since they're the
-- identical bug.
REVOKE EXECUTE ON FUNCTION place_ride_booking(uuid, date, integer, character varying, text, uuid, uuid, integer[], numeric, numeric, character varying, character varying, uuid, character varying, character varying[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION place_ride_booking(uuid, date, integer, character varying, text, uuid, uuid, integer[], numeric, numeric, character varying, character varying, uuid, character varying, character varying[]) TO authenticated, service_role;

REVOKE EXECUTE ON FUNCTION book_standalone_return_seat(uuid, date, uuid, character varying, text, integer, character varying, character varying, uuid, character varying) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION book_standalone_return_seat(uuid, date, uuid, character varying, text, integer, character varying, character varying, uuid, character varying) TO authenticated, service_role;

REVOKE EXECUTE ON FUNCTION record_manual_return_booking(uuid, date, integer, character varying, numeric, uuid, character varying, character varying, uuid, integer[], character varying, jsonb, uuid, numeric, numeric, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION record_manual_return_booking(uuid, date, integer, character varying, numeric, uuid, character varying, character varying, uuid, integer[], character varying, jsonb, uuid, numeric, numeric, text) TO authenticated, service_role;

REVOKE EXECUTE ON FUNCTION reschedule_ride_booking(uuid, date, uuid, uuid, boolean, integer[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION reschedule_ride_booking(uuid, date, uuid, uuid, boolean, integer[]) TO authenticated, service_role;
