-- Migration 1106 closed anon/signed-out access to vehicles but
-- deliberately left this for its own pass: bank_account_number,
-- easypaisa_number, current_lat, current_lng, and owner_whatsapp are
-- still readable by ANY signed-in portal user for ANY vehicle, not just
-- its own owner/fleet staff or an admin -- RLS is row-level only, it
-- can't vary which columns of an allowed row are visible.
--
-- owner_mobile is deliberately NOT included here -- confirmed via a full
-- source sweep that dozens of existing "call your driver"/dispatch RPCs
-- (vehicle_payment_info, ride-dispatch, RouteDetailPanel.tsx, etc.)
-- intentionally expose owner_mobile and even bank/easypaisa details to a
-- rider who has an active booking with that vehicle -- those are all
-- SECURITY DEFINER functions reading the base table directly, so they
-- are completely unaffected by this (no RLS/grant bypass involved,
-- they already bypass RLS by design). This migration only closes the
-- RAW, unmediated path: a signed-in user directly SELECTing these 5
-- columns off the vehicles table itself for a vehicle they have no
-- relationship with at all, which only 4 real call sites in src/ ever
-- did (3 self-filtered by portal_user_id, 1 the admin catalog page) --
-- confirmed via a full grep of every `.from('vehicles')` call site.
--
-- Column-level REVOKE actually enforces this (unlike a RLS policy,
-- which can't distinguish columns) -- but that means the view below
-- must be SECURITY DEFINER (the default), not security_invoker, since
-- it needs to read the real values internally before masking them;
-- its own CASE logic is the real access control, not RLS on vehicles.
--
-- A plain `REVOKE SELECT (col) ON vehicles FROM authenticated` is NOT
-- enough -- confirmed live, via a rolled-back impersonation test, that
-- authenticated's existing blanket `GRANT SELECT ON vehicles` (table-
-- level, covering every column as one ACL entry) still lets the read
-- through regardless, since table-level and column-level privileges
-- are tracked as separate ACL entries and either one passing is
-- enough. The blanket grant has to actually be revoked and replaced
-- with an explicit column grant on everything except the 5 sensitive
-- columns.
REVOKE SELECT ON vehicles FROM authenticated;
GRANT SELECT (
  id, owner_name, owner_mobile, vehicle_type, vehicle_number, total_seats, is_active, created_by, created_at,
  commission_mode, lumpsum_fee_pkr, commission_mode_changed_at, portal_user_id, low_balance_warned_at, inactive_notified_at,
  night_booking_enabled, delivers, per_km_pkr, allows_out_of_city, color, model, has_ac, offers_hourly, offers_shadi,
  hourly_rate_pkr, hourly_included_km, hourly_overage_per_km_pkr, shadi_full_day_rate_pkr, is_online, tenant_id,
  offers_machinery, machinery_hourly_rate_pkr, machinery_min_hours, machinery_mobilization_fee_pkr, offers_tractor,
  offers_loader, loader_trip_rate_pkr, offers_rental, rental_base_pkr, rental_per_km_pkr, rental_wait_hour_pkr,
  shadi_vehicle_class, machinery_hourly_rate_min_pkr, machinery_hourly_rate_max_pkr, current_location_updated_at,
  category_id, rental_tier, base_lat, base_lng, model_year, engine_cc, is_electric, is_loader,
  is_luxury_declared, fleet_id, is_sleeper, bank_account_title, bank_name, easypaisa_account_title, logo_url,
  operator_marked_unavailable, operator_unavailable_reason, operator_unavailable_at
) ON vehicles TO authenticated;

CREATE OR REPLACE VIEW vehicles_masked AS
SELECT
  v.id, v.owner_name, v.owner_mobile, v.vehicle_type, v.vehicle_number, v.total_seats, v.is_active, v.created_by, v.created_at,
  v.commission_mode, v.lumpsum_fee_pkr, v.commission_mode_changed_at, v.portal_user_id, v.low_balance_warned_at, v.inactive_notified_at,
  v.night_booking_enabled, v.delivers, v.per_km_pkr, v.allows_out_of_city, v.color, v.model, v.has_ac, v.offers_hourly, v.offers_shadi,
  v.hourly_rate_pkr, v.hourly_included_km, v.hourly_overage_per_km_pkr, v.shadi_full_day_rate_pkr, v.is_online, v.tenant_id,
  v.offers_machinery, v.machinery_hourly_rate_pkr, v.machinery_min_hours, v.machinery_mobilization_fee_pkr, v.offers_tractor,
  v.offers_loader, v.loader_trip_rate_pkr, v.offers_rental, v.rental_base_pkr, v.rental_per_km_pkr, v.rental_wait_hour_pkr,
  v.shadi_vehicle_class, v.machinery_hourly_rate_min_pkr, v.machinery_hourly_rate_max_pkr, v.current_location_updated_at,
  v.category_id, v.rental_tier, v.base_lat, v.base_lng, v.model_year, v.engine_cc, v.is_electric, v.is_loader,
  v.is_luxury_declared, v.fleet_id, v.is_sleeper, v.bank_account_title, v.bank_name, v.easypaisa_account_title, v.logo_url,
  v.operator_marked_unavailable, v.operator_unavailable_reason, v.operator_unavailable_at,
  CASE WHEN can_manage_vehicle(v.id) OR current_admin_role() IS NOT NULL THEN v.bank_account_number ELSE NULL END AS bank_account_number,
  CASE WHEN can_manage_vehicle(v.id) OR current_admin_role() IS NOT NULL THEN v.easypaisa_number ELSE NULL END AS easypaisa_number,
  CASE WHEN can_manage_vehicle(v.id) OR current_admin_role() IS NOT NULL THEN v.current_lat ELSE NULL END AS current_lat,
  CASE WHEN can_manage_vehicle(v.id) OR current_admin_role() IS NOT NULL THEN v.current_lng ELSE NULL END AS current_lng,
  CASE WHEN can_manage_vehicle(v.id) OR current_admin_role() IS NOT NULL THEN v.owner_whatsapp ELSE NULL END AS owner_whatsapp
FROM vehicles v;

REVOKE ALL ON vehicles_masked FROM PUBLIC, anon;
GRANT SELECT ON vehicles_masked TO authenticated;
