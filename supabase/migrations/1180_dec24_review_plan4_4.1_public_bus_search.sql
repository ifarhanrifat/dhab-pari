-- Dec 24 review, Plan 4, item 4.1: "Search buses without signing in."
-- vehicle_routes already has a public_read RLS policy for anon (a
-- signed-out visitor can already see origin/destination/fare/
-- departure time) -- the one missing piece for "see seats left" is
-- that route_seats_available() has no EXECUTE grant for anon. It's a
-- pure read (no auth check inside, nothing written), same safety
-- profile as the table read already open to anon.
GRANT EXECUTE ON FUNCTION public.route_seats_available(uuid, date) TO anon;
