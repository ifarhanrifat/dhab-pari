-- security-l-items.spec.ts's L2 test ("a counter sale must match the
-- route's real zone fare, not its bare per-seat default") was failing:
-- a full-route (Peshawar -> Karachi) counter sale at ₨3,800 got
-- rejected with "The fare collected (3800) differs from the route's
-- usual fare (16617)".
--
-- Not a code bug -- route_fare_quote (true-latest: 1316) is working
-- exactly as designed. This QA route's fare_mode is 'stop_pair', and
-- its route_stop_fares table has ZERO rows for ANY stop pair (confirmed
-- live, read-only), so every quote falls through to the distance
-- fallback: haversine_km(Peshawar, Karachi) (~1,100 km) × the route's
-- own mid per-km rate ((10+20)/2 = 15) ≈ 16,617 -- a real, internally
-- consistent number, just not the fare this QA fixture's test expects,
-- because nobody ever entered the route's actual configured stop-pair
-- fare. This is the "route_fare_quote data gap on the Peshawar-Karachi
-- QA route" item already flagged as open, non-code cleanup in Claude
-- Code's own Dec 28 report (reprinted at the top of
-- docs/design-order-dec28.md's "already built" table).
--
-- Fix: add the one missing route_stop_fares row this QA route's own
-- test expects, for the real first-stop-to-last-stop pair (Peshawar
-- <-> Karachi) -- QA data only, not a schema or function change. Picks
-- the pair up by route + stop_order instead of hardcoding stop ids, so
-- it stays correct if this route's stops are ever re-seeded.
INSERT INTO route_stop_fares (route_id, from_stop_id, to_stop_id, fare_pkr)
SELECT r.id,
  LEAST(first_stop.id, last_stop.id),
  GREATEST(first_stop.id, last_stop.id),
  3800
FROM vehicle_routes r
JOIN LATERAL (SELECT id FROM route_stops WHERE route_id = r.id ORDER BY stop_order ASC LIMIT 1) first_stop ON true
JOIN LATERAL (SELECT id FROM route_stops WHERE route_id = r.id ORDER BY stop_order DESC LIMIT 1) last_stop ON true
WHERE r.id = '6ffbb14e-ff87-4087-b9ad-d97928c3a8a4'
ON CONFLICT (route_id, from_stop_id, to_stop_id) DO UPDATE SET fare_pkr = EXCLUDED.fare_pkr, updated_at = now();
