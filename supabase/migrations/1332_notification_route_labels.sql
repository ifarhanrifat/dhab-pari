-- D3.10, Dec 28 design order: the notifications screen (R-10) needs to
-- group rider notifications by trip, showing "{origin} ← {destination}"
-- and hiding test-fleet routes. Tried a plain client-side
-- vehicle_routes-select-with-embedded-vehicles(is_test) read first and
-- found a real, pre-existing, unrelated gap: `authenticated` has no
-- GRANT SELECT on `vehicles` at all (1106 only ever touched its RLS
-- policy, never the underlying grant) -- a bare 42501 permission-denied,
-- nothing to do with row visibility. The rest of this app's ~50 vehicle
-- read call sites apparently all go through SECURITY DEFINER RPCs
-- (which bypass grants entirely), which is exactly why this has never
-- surfaced before now. Following that same established convention
-- here, rather than depending on a separate grant fix to ship this.
CREATE OR REPLACE FUNCTION notification_route_labels(p_route_ids uuid[])
RETURNS TABLE(id uuid, origin varchar, destination varchar, origin_ur varchar, destination_ur varchar, is_test boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT vr.id, vr.origin, vr.destination, vr.origin_ur, vr.destination_ur, COALESCE(v.is_test, false)
  FROM vehicle_routes vr
  LEFT JOIN vehicles v ON v.id = vr.vehicle_id
  WHERE vr.id = ANY(p_route_ids);
$$;
REVOKE ALL ON FUNCTION notification_route_labels(uuid[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION notification_route_labels(uuid[]) TO authenticated;
