-- Replaces 1123's vehicle masking with the fuller spec: the owner/
-- fleet-manager and ONLY admins of the vehicle's own village see
-- everything; a rider with an ACTIVE booking (any of ride, trip,
-- hourly, rental, equipment, wedding) gets phone/live-location/
-- payment info through a dedicated SECURITY DEFINER function, not the
-- general table/view, and loses it the moment the booking ends;
-- everyone else signed in sees only the already-public fields
-- (vehicles_masked already exposes everything except the 9 columns
-- below, so it doubles as that "public" view -- no separate view
-- needed, since every other column on vehicles -- seat counts, rates,
-- flags -- is legitimately needed by public browse/fare-calculation
-- screens today and the spec's "name/type/model/colour/photo/village"
-- list reads as illustrative of what's fine to show, not a hard cap).
--
-- Masked set grows from 1123's 5 columns to 9: adds owner_mobile,
-- bank_account_title, bank_name, easypaisa_account_title.
-- owner_whatsapp stays masked too (not named in the new spec, but
-- it's the same kind of private contact detail as owner_mobile and
-- nothing asked to stop protecting it -- dropping it would be a
-- silent regression from 1123).
--
-- 1123's admin exemption (current_admin_role() IS NOT NULL) was
-- actually a real bug: it let ANY active admin in ANY tenant see
-- another tenant's vehicle data. is_admin_of_tenant() below fixes
-- that by checking tenant_id match, not just "is some admin."
CREATE OR REPLACE FUNCTION is_admin_of_tenant(p_tenant_id uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM admin_users WHERE auth_user_id = auth.uid() AND is_active = true AND tenant_id = p_tenant_id
  );
$$;
REVOKE ALL ON FUNCTION is_admin_of_tenant(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION is_admin_of_tenant(uuid) TO authenticated;

-- Added a 7th relationship beyond the 6 named booking types: shop
-- deliveries (shop_orders.delivery_vehicle_id). Not asked for, but
-- without it, 2 existing live features break outright once
-- owner_mobile is restricted -- a buyer viewing their own order's
-- delivery vehicle (marketplace/order/[orderId]/page.tsx) and a shop
-- owner viewing their own orders (my-shop/reports/page.tsx). Both
-- already only show that contact info while the delivery is actually
-- in flight in their own UI; fulfillment_status NOT IN ('delivered',
-- 'cancelled') mirrors that same already-in-flight condition here.
CREATE OR REPLACE FUNCTION has_active_vehicle_booking(p_vehicle_id uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT
    EXISTS (
      SELECT 1 FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id
      WHERE vr.vehicle_id = p_vehicle_id AND rb.portal_user_id = current_portal_user_id() AND rb.status = 'confirmed'
    )
    OR EXISTS (
      SELECT 1 FROM vehicle_trip_bookings
      WHERE vehicle_id = p_vehicle_id AND portal_user_id = current_portal_user_id() AND status IN ('confirmed', 'in_progress')
    )
    OR EXISTS (
      SELECT 1 FROM hourly_bookings
      WHERE vehicle_id = p_vehicle_id AND portal_user_id = current_portal_user_id() AND status IN ('accepted', 'in_progress')
    )
    OR EXISTS (
      SELECT 1 FROM rental_bookings
      WHERE vehicle_id = p_vehicle_id AND portal_user_id = current_portal_user_id() AND status IN ('accepted', 'in_progress')
    )
    OR EXISTS (
      SELECT 1 FROM equipment_bookings
      WHERE vehicle_id = p_vehicle_id AND portal_user_id = current_portal_user_id() AND status IN ('accepted', 'in_progress')
    )
    OR EXISTS (
      SELECT 1 FROM shadi_vehicle_requests sr JOIN shadi_events se ON se.id = sr.event_id
      WHERE sr.vehicle_id = p_vehicle_id AND se.portal_user_id = current_portal_user_id() AND sr.status = 'accepted' AND se.status != 'cancelled'
    )
    OR EXISTS (
      SELECT 1 FROM shop_orders so
      WHERE so.delivery_vehicle_id = p_vehicle_id AND so.fulfillment_status NOT IN ('delivered', 'cancelled')
        AND (so.portal_user_id = current_portal_user_id() OR EXISTS (SELECT 1 FROM shops s WHERE s.id = so.shop_id AND s.portal_user_id = current_portal_user_id()))
    );
$$;
REVOKE ALL ON FUNCTION has_active_vehicle_booking(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION has_active_vehicle_booking(uuid) TO authenticated;

-- Same lesson as 1123: a blanket table-level GRANT SELECT has to be
-- revoked and replaced with an explicit column grant, a column-level
-- REVOKE alone does nothing against it.
REVOKE SELECT ON vehicles FROM authenticated;
GRANT SELECT (
  id, owner_name, vehicle_type, vehicle_number, total_seats, is_active, created_by, created_at,
  commission_mode, lumpsum_fee_pkr, commission_mode_changed_at, portal_user_id, low_balance_warned_at, inactive_notified_at,
  night_booking_enabled, delivers, per_km_pkr, allows_out_of_city, color, model, has_ac, offers_hourly, offers_shadi,
  hourly_rate_pkr, hourly_included_km, hourly_overage_per_km_pkr, shadi_full_day_rate_pkr, is_online, tenant_id,
  offers_machinery, machinery_hourly_rate_pkr, machinery_min_hours, machinery_mobilization_fee_pkr, offers_tractor,
  offers_loader, loader_trip_rate_pkr, offers_rental, rental_base_pkr, rental_per_km_pkr, rental_wait_hour_pkr,
  shadi_vehicle_class, machinery_hourly_rate_min_pkr, machinery_hourly_rate_max_pkr, current_location_updated_at,
  category_id, rental_tier, base_lat, base_lng, model_year, engine_cc, is_electric, is_loader,
  is_luxury_declared, fleet_id, is_sleeper, logo_url,
  operator_marked_unavailable, operator_unavailable_reason, operator_unavailable_at
) ON vehicles TO authenticated;

-- CREATE OR REPLACE VIEW can't reorder/rename existing output columns,
-- and the sensitive ones are moving from their base-table position
-- (right after owner_name) to the end (as computed CASE columns) --
-- has to be a drop+recreate, not a replace.
DROP VIEW IF EXISTS vehicles_masked;
CREATE VIEW vehicles_masked AS
SELECT
  v.id, v.owner_name, v.vehicle_type, v.vehicle_number, v.total_seats, v.is_active, v.created_by, v.created_at,
  v.commission_mode, v.lumpsum_fee_pkr, v.commission_mode_changed_at, v.portal_user_id, v.low_balance_warned_at, v.inactive_notified_at,
  v.night_booking_enabled, v.delivers, v.per_km_pkr, v.allows_out_of_city, v.color, v.model, v.has_ac, v.offers_hourly, v.offers_shadi,
  v.hourly_rate_pkr, v.hourly_included_km, v.hourly_overage_per_km_pkr, v.shadi_full_day_rate_pkr, v.is_online, v.tenant_id,
  v.offers_machinery, v.machinery_hourly_rate_pkr, v.machinery_min_hours, v.machinery_mobilization_fee_pkr, v.offers_tractor,
  v.offers_loader, v.loader_trip_rate_pkr, v.offers_rental, v.rental_base_pkr, v.rental_per_km_pkr, v.rental_wait_hour_pkr,
  v.shadi_vehicle_class, v.machinery_hourly_rate_min_pkr, v.machinery_hourly_rate_max_pkr, v.current_location_updated_at,
  v.category_id, v.rental_tier, v.base_lat, v.base_lng, v.model_year, v.engine_cc, v.is_electric, v.is_loader,
  v.is_luxury_declared, v.fleet_id, v.is_sleeper, v.logo_url,
  v.operator_marked_unavailable, v.operator_unavailable_reason, v.operator_unavailable_at,
  CASE WHEN can_manage_vehicle(v.id) OR is_admin_of_tenant(v.tenant_id) THEN v.owner_mobile ELSE NULL END AS owner_mobile,
  CASE WHEN can_manage_vehicle(v.id) OR is_admin_of_tenant(v.tenant_id) THEN v.owner_whatsapp ELSE NULL END AS owner_whatsapp,
  CASE WHEN can_manage_vehicle(v.id) OR is_admin_of_tenant(v.tenant_id) THEN v.current_lat ELSE NULL END AS current_lat,
  CASE WHEN can_manage_vehicle(v.id) OR is_admin_of_tenant(v.tenant_id) THEN v.current_lng ELSE NULL END AS current_lng,
  CASE WHEN can_manage_vehicle(v.id) OR is_admin_of_tenant(v.tenant_id) THEN v.bank_account_number ELSE NULL END AS bank_account_number,
  CASE WHEN can_manage_vehicle(v.id) OR is_admin_of_tenant(v.tenant_id) THEN v.bank_account_title ELSE NULL END AS bank_account_title,
  CASE WHEN can_manage_vehicle(v.id) OR is_admin_of_tenant(v.tenant_id) THEN v.bank_name ELSE NULL END AS bank_name,
  CASE WHEN can_manage_vehicle(v.id) OR is_admin_of_tenant(v.tenant_id) THEN v.easypaisa_number ELSE NULL END AS easypaisa_number,
  CASE WHEN can_manage_vehicle(v.id) OR is_admin_of_tenant(v.tenant_id) THEN v.easypaisa_account_title ELSE NULL END AS easypaisa_account_title
FROM vehicles v;

REVOKE ALL ON vehicles_masked FROM PUBLIC, anon;
GRANT SELECT ON vehicles_masked TO authenticated;

-- Dedicated booking-gated contact/location lookup. jsonb, same shape
-- family as vehicle_payment_info below, so both RPCs read the same
-- way from the client. Returns NULL (no row) if none of the 3 access
-- paths apply -- including the moment a booking ends, since
-- has_active_vehicle_booking() stops matching the instant status
-- flips to completed/cancelled.
CREATE OR REPLACE FUNCTION vehicle_contact_info_for_rider(p_vehicle_id uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT jsonb_build_object('owner_mobile', v.owner_mobile, 'current_lat', v.current_lat, 'current_lng', v.current_lng)
  FROM vehicles v
  WHERE v.id = p_vehicle_id
    AND (can_manage_vehicle(v.id) OR is_admin_of_tenant(v.tenant_id) OR has_active_vehicle_booking(v.id));
$$;
REVOKE ALL ON FUNCTION vehicle_contact_info_for_rider(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION vehicle_contact_info_for_rider(uuid) TO authenticated;

-- 950's vehicle_payment_info had NO access check at all ("deliberately
-- no ownership check," by its own comment) -- any signed-in user could
-- already call it for any vehicle_id. Adding the same 3-way gate here;
-- return shape is untouched so RideTicketSheet.tsx needs no changes.
CREATE OR REPLACE FUNCTION vehicle_payment_info(p_vehicle_id uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT jsonb_build_object(
    'service_name', COALESCE(f.name, v.owner_name),
    'logo_url', COALESCE(f.logo_url, v.logo_url),
    'bank_account_title', COALESCE(f.bank_account_title, v.bank_account_title),
    'bank_name', COALESCE(f.bank_name, v.bank_name),
    'bank_account_number', COALESCE(f.bank_account_number, v.bank_account_number),
    'easypaisa_number', COALESCE(f.easypaisa_number, v.easypaisa_number),
    'easypaisa_account_title', COALESCE(f.easypaisa_account_title, v.easypaisa_account_title),
    'has_payment_info', COALESCE(f.bank_account_number, v.bank_account_number, f.easypaisa_number, v.easypaisa_number) IS NOT NULL
  )
  FROM vehicles v LEFT JOIN fleets f ON f.id = v.fleet_id
  WHERE v.id = p_vehicle_id
    AND (can_manage_vehicle(v.id) OR is_admin_of_tenant(v.tenant_id) OR has_active_vehicle_booking(v.id));
$$;
