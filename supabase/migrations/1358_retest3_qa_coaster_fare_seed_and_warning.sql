-- Dec 29 retest item 3 (A4): "₨16,617/seat traced to route's ₨10-20/km
-- range over ~1,108km." Confirmed live, read-only: QA-COA-03 Peshawar
-- -> Karachi (route 6ffbb14e-ff87-4087-b9ad-d97928c3a8a4) is in
-- fare_mode = 'stop_pair' with fare_per_km_min/max_pkr = 10/20 and no
-- route_stop_fares row for the full Peshawar(d82111f6...)->Karachi
-- (9105791e...) pair at all -- the real booking fare falls back to the
-- per-km estimate (haversine ~1107.8km x 10-20/km = Rs 11,078-22,156,
-- matching the ~16,617 seen live), nowhere near a real bus's actual
-- fare for this route.
--
-- Fixes, QA fleet only:
--  1. Correct the per-km range itself (10-20 -> 3-6/km) -- the item's
--     own second ask ("warn when an estimate clears ~2x a comparable
--     bus fare for the same pair") only makes sense if the range
--     itself was the bug, and 3-6/km is what actually brackets a
--     real Rs 4,200 fare over this route's real distance.
--  2. The row set_route_stop_fare would otherwise insert for this
--     pair at Rs 4,200. Not called as the RPC itself: it gates on
--     is_route_administrator(), which reads current_portal_user_id()
--     from a real session's JWT claims -- there is no authenticated
--     session inside a migration, so the call would fail its own
--     permission check regardless of who runs this file. A plain
--     insert, matching the RPC's own validated shape (same lo/hi
--     from_stop_id/to_stop_id ordering, same table) stands in for it.
--
-- Not applied -- a seed file only, per this retest's own ground rules.
-- Read-only check once applied:
--   select rsf.fare_pkr, vr.fare_per_km_min_pkr, vr.fare_per_km_max_pkr
--     from route_stop_fares rsf join vehicle_routes vr on vr.id = rsf.route_id
--     where rsf.route_id = '6ffbb14e-ff87-4087-b9ad-d97928c3a8a4';
-- Expect fare_pkr = 4200, min/max = 3/6.

UPDATE vehicle_routes SET fare_per_km_min_pkr = 3, fare_per_km_max_pkr = 6
WHERE id = '6ffbb14e-ff87-4087-b9ad-d97928c3a8a4';

INSERT INTO route_stop_fares (route_id, from_stop_id, to_stop_id, fare_pkr)
VALUES (
  '6ffbb14e-ff87-4087-b9ad-d97928c3a8a4',
  LEAST('d82111f6-f8af-4a1f-9689-e831c29dee0d'::uuid, '9105791e-1748-492b-b762-8f4aaaea224a'::uuid),
  GREATEST('d82111f6-f8af-4a1f-9689-e831c29dee0d'::uuid, '9105791e-1748-492b-b762-8f4aaaea224a'::uuid),
  4200
)
ON CONFLICT (route_id, from_stop_id, to_stop_id) DO UPDATE SET fare_pkr = EXCLUDED.fare_pkr, updated_at = now();

-- The general route-setup warning this item also asked for (flag a
-- per-km estimate over ~2x a comparable bus's own fare for the same
-- city pair, on any route, not just this one) is a frontend-only
-- check -- RouteStopsEditor.tsx now computes it live against other
-- active vehicle_type='bus' routes for the same origin/destination,
-- no new schema or function needed.
