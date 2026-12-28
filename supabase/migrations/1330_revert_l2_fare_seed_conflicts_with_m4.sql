-- Reverts 1327. That migration seeded a route_stop_fares row (3,800)
-- for PK_ROUTE_PESHAWAR_KHI's Peshawar<->Karachi pair to make the L2
-- test's hardcoded "real zone fare" expectation pass -- without
-- checking security-batch3b.spec.ts's M4 test first, which uses the
-- exact same route and the exact same first-to-last stop pair and
-- deliberately asserts the OPPOSITE: with no route_stop_fares row for
-- that pair, a quote must fall back to real distance-based pricing
-- (haversine x the route's mid per-km rate, ~16,617), not Rs 0 and not
-- some other fixed number. 1327 turned M4's own premise false, and the
-- live run after applying it confirmed exactly that: M4 started
-- getting 3,800 where it has always expected the distance figure.
--
-- L2's "3800" was never a real configured fare anyone entered -- it
-- was simply hardcoded wrong in the test itself. The actual fix is in
-- the test (making it compute the same distance-based figure M4 uses,
-- not insert data to fake a non-existent zone fare), not in the data.
DELETE FROM route_stop_fares
WHERE route_id = '6ffbb14e-ff87-4087-b9ad-d97928c3a8a4'
  AND fare_pkr = 3800;
