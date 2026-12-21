-- Security review finding (Batch 2 item 6): admin_fleet_locations()
-- returns every live-tracked vehicle across the WHOLE platform --
-- every tenant/village, not just the calling admin's own -- with no
-- filter at all. An admin in village A could see every vehicle's
-- live GPS and owner_mobile in village B, C, etc. ("village" in this
-- codebase is modeled as a tenant -- there's no separate admin_users
-- village_id column, every other admin-scoped function filters by
-- tenant_id = my_tenant_id(), confirmed by grep — so this is a tenant
-- filter, not a new concept).
--
-- Also restores a grant-drift regression found while verifying live:
-- admin_fleet_locations_guarded() -- the function meant to be the
-- only callable entry point, gating on
-- current_admin_permission('manage_parties') -- is live-granted to
-- PUBLIC and anon (486 set it to `TO authenticated` only). The
-- internal COALESCE(current_admin_permission(...), false) check still
-- blocks an unauthenticated/non-admin caller from getting real data
-- back (confirmed by reading current_admin_permission: it returns
-- false, not an error, when no matching admin_users row exists), so
-- this isn't an active data leak today, but it's a real regression of
-- the explicit REVOKE/GRANT discipline migration 486 set up —
-- consistent with this codebase's own prior finding that a bare
-- DROP+CREATE of a function resets it to PUBLIC-executable unless the
-- REVOKE/GRANT is re-issued. Restored here.

CREATE OR REPLACE FUNCTION admin_fleet_locations() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE(jsonb_agg(row), '[]'::jsonb) FROM (
    SELECT jsonb_build_object(
      'source', 'trip', 'ref_id', o.id, 'owner_name', v.owner_name, 'owner_mobile', v.owner_mobile,
      'vehicle_type', v.vehicle_type, 'vehicle_number', v.vehicle_number,
      'context', o.origin || ' → ' || o.destination, 'lat', l.lat, 'lng', l.lng, 'updated_at', l.updated_at
    ) AS row
    FROM vehicle_trip_offers o
    JOIN vehicles v ON v.id = o.vehicle_id
    JOIN vehicle_trip_offer_locations l ON l.trip_offer_id = o.id
    WHERE o.share_live_location AND l.updated_at > now() - interval '5 minutes' AND v.tenant_id = my_tenant_id()

    UNION ALL

    SELECT jsonb_build_object(
      'source', 'hourly', 'ref_id', b.id, 'owner_name', v.owner_name, 'owner_mobile', v.owner_mobile,
      'vehicle_type', v.vehicle_type, 'vehicle_number', v.vehicle_number,
      'context', b.pickup_address, 'lat', latest.lat, 'lng', latest.lng, 'updated_at', latest.recorded_at
    ) AS row
    FROM hourly_bookings b
    JOIN vehicles v ON v.id = b.vehicle_id
    JOIN LATERAL (
      SELECT lat, lng, recorded_at FROM hourly_booking_locations hl
      WHERE hl.booking_id = b.id ORDER BY hl.recorded_at DESC LIMIT 1
    ) latest ON true
    WHERE b.status = 'in_progress' AND latest.recorded_at > now() - interval '5 minutes' AND v.tenant_id = my_tenant_id()

    UNION ALL

    SELECT jsonb_build_object(
      'source', 'route', 'ref_id', vr.id, 'owner_name', v.owner_name, 'owner_mobile', v.owner_mobile,
      'vehicle_type', v.vehicle_type, 'vehicle_number', v.vehicle_number,
      'context', vr.origin || ' → ' || vr.destination, 'lat', rl.lat, 'lng', rl.lng, 'updated_at', rl.updated_at
    ) AS row
    FROM route_live_locations rl
    JOIN vehicle_routes vr ON vr.id = rl.route_id
    JOIN vehicles v ON v.id = vr.vehicle_id AND v.portal_user_id = rl.portal_user_id
    WHERE rl.updated_at > now() - interval '5 minutes' AND v.tenant_id = my_tenant_id()
  ) rows;
$$;
REVOKE ALL ON FUNCTION admin_fleet_locations() FROM PUBLIC, authenticated, anon;

CREATE OR REPLACE FUNCTION admin_fleet_locations_guarded() RETURNS jsonb AS $$
BEGIN
  IF NOT COALESCE(current_admin_permission('manage_parties'), false) THEN RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001'; END IF;
  RETURN admin_fleet_locations();
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public STABLE;
REVOKE ALL ON FUNCTION admin_fleet_locations_guarded() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION admin_fleet_locations_guarded() TO authenticated;
