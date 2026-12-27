-- Dec 27 signed-in test run, L25 (HIGH): /admin/vehicle-registrations
-- document tiles broken on a real pending request. Root cause for the
-- image tiles themselves turned out to be the QA fixture's own seed
-- data (fake example.com URLs and null columns a real submission can
-- never have -- submit_vehicle_registration requires all six document
-- URLs), not an app bug; the live signed-URL path
-- (admin_vehicle_registration_document_path + createSignedUrl) is
-- already correct and already tenant-scoped, same as
-- admin_list_vehicle_registrations/admin_approve_vehicle_registration/
-- admin_reject_vehicle_registration -- "other-village admin refused"
-- was already true before this migration.
--
-- Two real things found while verifying that, fixed here:
--
-- 1. admin_approve_vehicle_registration has a second, dead 9-argument
--    overload from before the Nov 2026 category-driven rewrite (the
--    comment at the call site: "no manual input for the admin end --
--    just attach a category"). The app only ever calls the 3-argument
--    version now, but the old overload still exists, unreachable from
--    the UI but callable directly, and still lets a caller bypass the
--    category-rate validation by typing arbitrary per-km/hourly/shadi
--    rates. Same "drop the old signature" gap as migration 1165's bug.
--
-- 2. admin_list_vehicle_registrations returns the pre-split
--    owner_id_card_url/license_url columns, which submit_vehicle_
--    registration stopped writing once the form split into front/back
--    photos -- every real row has had these null since then. Swapped
--    for the four columns actually in use.
drop function if exists public.admin_approve_vehicle_registration(uuid, boolean, numeric, numeric, numeric, numeric, numeric, uuid[], uuid);

create or replace function public.admin_list_vehicle_registrations(p_status character varying DEFAULT 'pending'::character varying)
 returns jsonb language sql stable security definer set search_path to 'public'
as $function$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', r.id, 'owner_name', r.owner_name, 'cnic_number', r.cnic_number, 'father_husband_name', r.father_husband_name, 'address', r.address,
    'vehicle_type', r.vehicle_type, 'vehicle_number', r.vehicle_number, 'model', r.model, 'color', r.color, 'has_ac', r.has_ac, 'total_seats', r.total_seats,
    'owner_id_card_front_url', r.owner_id_card_front_url, 'owner_id_card_back_url', r.owner_id_card_back_url,
    'license_front_url', r.license_front_url, 'license_back_url', r.license_back_url,
    'vehicle_doc_url', r.vehicle_doc_url, 'driver_photo_url', r.driver_photo_url,
    'wants_delivers', r.wants_delivers, 'wants_hourly', r.wants_hourly, 'wants_shadi', r.wants_shadi,
    'wants_out_of_city', r.wants_out_of_city, 'wants_night_booking', r.wants_night_booking, 'wants_service_class_ids', r.wants_service_class_ids,
    'status', r.status, 'is_village_resident', r.is_village_resident, 'rejection_reason', r.rejection_reason,
    'created_at', r.created_at, 'reviewed_at', r.reviewed_at,
    'submitter_name', pu.full_name, 'submitter_mobile', pu.mobile,
    'category_id', r.category_id, 'category_key', vc.key, 'category_name', vc.name, 'category_name_ur', vc.name_ur, 'category_emoji', vc.emoji,
    'category_per_km_pkr', vc.per_km_pkr, 'category_vehicle_kind', vc.vehicle_kind, 'category_min_cc', vc.min_cc, 'category_max_cc', vc.max_cc,
    'category_out_of_city_per_km_pkr', vc.out_of_city_per_km_pkr, 'category_hourly_rate_pkr', vc.hourly_rate_pkr,
    'category_hourly_included_km', vc.hourly_included_km, 'category_hourly_overage_per_km_pkr', vc.hourly_overage_per_km_pkr,
    'category_shadi_full_day_rate_pkr', vc.shadi_full_day_rate_pkr,
    'engine_cc', r.engine_cc, 'is_electric', r.is_electric, 'is_loader', r.is_loader, 'is_luxury_declared', r.is_luxury_declared
  ) ORDER BY r.created_at DESC), '[]'::jsonb)
  FROM vehicle_registration_requests r JOIN portal_users pu ON pu.id = r.portal_user_id
  LEFT JOIN vehicle_categories vc ON vc.id = r.category_id
  WHERE current_admin_permission('manage_parties') AND r.tenant_id = my_tenant_id() AND (p_status IS NULL OR r.status = p_status)
  LIMIT 200;
$function$;
