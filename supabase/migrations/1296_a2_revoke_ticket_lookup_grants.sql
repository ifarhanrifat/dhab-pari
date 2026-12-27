-- A2, Dec 27 deep retest, continued: lookup_ride_booking_by_ticket and
-- cancel_ride_booking_by_ticket (1257) are granted to anon and
-- authenticated directly on the Postgres function, so anyone can call
-- them straight through PostgREST's /rest/v1/rpc/... endpoint,
-- completely bypassing the rate-limited /api/transport/track/{lookup,
-- cancel} routes that are supposed to be the only door in. Both API
-- routes already call these RPCs through src/lib/supabase/admin.ts's
-- service-role client (confirmed by reading both route.ts files), so
-- revoking anon/authenticated here breaks nothing for the real flow --
-- it only closes the direct-RPC bypass. Signatures are unchanged, so
-- this is a pure REVOKE/GRANT, no DROP/CREATE and no 1286-rule concern.
REVOKE EXECUTE ON FUNCTION public.lookup_ride_booking_by_ticket(text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.lookup_ride_booking_by_ticket(text, text) TO service_role;

REVOKE EXECUTE ON FUNCTION public.cancel_ride_booking_by_ticket(text, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_ride_booking_by_ticket(text, text, text) TO service_role;
