-- Urgent revert: 1201's "revoke select on fleets; grant select on 4
-- safe columns" broke production. RLS predicates on OTHER tables
-- (vehicles, fleet_staff, route_stops, etc.) evaluate under the
-- CALLING role's own privileges, not security-definer — any policy
-- elsewhere whose USING clause references fleets.owning_portal_user_id
-- (or any column outside the 4 granted) for an ownership check now
-- fails with "permission denied for table fleets" the instant it's
-- evaluated, which cascades into every fleet page and the rider trips
-- page. Confirmed live: test:roles went from a clean pass after 1200
-- to 12 failures immediately after 1201, unchanged after a schema-
-- cache reload, which rules out caching and points straight at the
-- privilege change itself.
--
-- Reverting to the exact pre-1201 grant (full SELECT on fleets, same
-- as every other table here) restores the known-good state. The
-- fleets-embed-silently-returns-null bug this was trying to fix goes
-- back to being unfixed, not fixed-but-broken — the right trade while
-- a safer fix (a definer RPC, which can't have this blast radius,
-- instead of a base-table grant/policy change) gets designed properly.
-- fleet_help_numbers' new confirmed-only policy is left in place: it's
-- a brand new table nothing else's RLS could already be referencing.

drop policy if exists fleets_public_read_safe_fields on public.fleets;
revoke select (id, name, name_ur, logo_url) on public.fleets from anon, authenticated;
grant select on public.fleets to anon, authenticated;
