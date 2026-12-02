-- Migration 989: real gap found while auditing the self-registration
-- form (/portal/my-vehicle/register) for machinery/tractor/loader —
-- the Total Seats and Has AC inputs were showing unconditionally even
-- when the applicant picked a machinery/tractor/loader category
-- (meaningless for an excavator), same bug already fixed twice this
-- session for the fleet self-service form (create_fleet_vehicle_direct,
-- which hardcodes seats=1 for this exact category group) and the admin
-- add/edit-vehicle form. Hiding the inputs here exposed the deeper
-- issue: admin_approve_vehicle_registration (final body: 833) copies
-- r.total_seats/r.has_ac straight from the submission into the new
-- vehicles row with no category override at all — so a machinery
-- applicant, whose form now never touches that input, would have the
-- untouched default (4 seats) baked into their live vehicle forever,
-- inconsistent with every other machinery vehicle in the system
-- (always exactly 1). This true-replace adds the same hardcode.
CREATE OR REPLACE FUNCTION admin_approve_vehicle_registration(
  p_request_id uuid, p_is_village_resident boolean,
  p_per_km_pkr numeric DEFAULT NULL, p_hourly_rate_pkr numeric DEFAULT NULL, p_hourly_included_km numeric DEFAULT NULL,
  p_hourly_overage_per_km_pkr numeric DEFAULT NULL, p_shadi_full_day_rate_pkr numeric DEFAULT NULL,
  p_service_class_ids uuid[] DEFAULT NULL, p_category_id uuid DEFAULT NULL
) RETURNS uuid AS $$
DECLARE r vehicle_registration_requests%ROWTYPE; v_vehicle_id uuid; v_class_id uuid; v_category_id uuid; v_category_key varchar; v_total_seats int; v_has_ac boolean;
BEGIN
  IF NOT COALESCE(current_admin_permission('manage_parties'), false) THEN RAISE EXCEPTION 'Not authorized' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM vehicle_registration_requests WHERE id = p_request_id AND tenant_id = my_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request not found.' USING ERRCODE = 'P0001'; END IF;
  IF r.status <> 'pending' THEN RAISE EXCEPTION 'This request has already been reviewed.' USING ERRCODE = 'P0001'; END IF;
  IF EXISTS (SELECT 1 FROM vehicles WHERE portal_user_id = r.portal_user_id) THEN
    RAISE EXCEPTION 'This driver already has a linked vehicle.' USING ERRCODE = 'P0001';
  END IF;
  IF r.wants_delivers AND p_per_km_pkr IS NULL THEN RAISE EXCEPTION 'Per-km rate is required — this driver requested delivery.' USING ERRCODE = 'P0001'; END IF;
  IF r.wants_hourly AND (p_hourly_rate_pkr IS NULL OR p_hourly_included_km IS NULL OR p_hourly_overage_per_km_pkr IS NULL) THEN
    RAISE EXCEPTION 'Hourly rate, included km and overage rate are required — this driver requested hourly rental.' USING ERRCODE = 'P0001';
  END IF;
  IF r.wants_shadi AND p_shadi_full_day_rate_pkr IS NULL THEN RAISE EXCEPTION 'Shadi day-rate is required — this driver requested shadi bookings.' USING ERRCODE = 'P0001'; END IF;

  v_category_id := COALESCE(p_category_id, r.category_id);
  SELECT key INTO v_category_key FROM vehicle_categories WHERE id = v_category_id;
  -- Same category group used everywhere else this session: a crane,
  -- tractor, or loader has no real seat count or AC to speak of.
  IF v_category_key IN ('machinery', 'tractor', 'loader') THEN
    v_total_seats := 1; v_has_ac := false;
  ELSE
    v_total_seats := r.total_seats; v_has_ac := r.has_ac;
  END IF;

  INSERT INTO vehicles (
    owner_name, vehicle_type, vehicle_number, model, color, has_ac, total_seats, portal_user_id, is_active,
    delivers, per_km_pkr, offers_hourly, hourly_rate_pkr, hourly_included_km, hourly_overage_per_km_pkr,
    offers_shadi, shadi_full_day_rate_pkr, allows_out_of_city, night_booking_enabled, category_id,
    engine_cc, is_electric, is_loader, is_luxury_declared
  ) VALUES (
    r.owner_name, r.vehicle_type, r.vehicle_number, r.model, r.color, v_has_ac, v_total_seats, r.portal_user_id, true,
    r.wants_delivers, p_per_km_pkr, r.wants_hourly, p_hourly_rate_pkr, p_hourly_included_km, p_hourly_overage_per_km_pkr,
    r.wants_shadi, p_shadi_full_day_rate_pkr, r.wants_out_of_city, r.wants_night_booking, v_category_id,
    r.engine_cc, r.is_electric, r.is_loader, r.is_luxury_declared
  ) RETURNING id INTO v_vehicle_id;

  IF p_service_class_ids IS NOT NULL THEN
    FOREACH v_class_id IN ARRAY p_service_class_ids LOOP
      INSERT INTO vehicle_service_offers (vehicle_id, service_class_id) VALUES (v_vehicle_id, v_class_id)
      ON CONFLICT (vehicle_id, service_class_id) DO NOTHING;
    END LOOP;
  END IF;

  UPDATE vehicle_registration_requests SET
    status = 'approved', is_village_resident = p_is_village_resident, reviewed_by = current_admin_user_id(), reviewed_at = now(), vehicle_id = v_vehicle_id
  WHERE id = p_request_id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link, tenant_id)
  VALUES (r.portal_user_id, 'vehicle_registration_approved', 'Vehicle approved', r.owner_name || ' — ' || r.vehicle_type, '/portal/my-vehicle', r.tenant_id);

  RETURN v_vehicle_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- admin_list_vehicle_registrations (final body: 833) — true-replace,
-- same signature. Only change: exposes the category's own `key`
-- (machinery/tractor/loader/etc, never shown before — only the car/
-- rickshaw/bike sub-kind was) so the review screen can hide Total
-- Seats/Has AC for a pending machinery/tractor/loader request, same
-- gate as the self-registration form that submitted it.
CREATE OR REPLACE FUNCTION admin_list_vehicle_registrations(p_status varchar DEFAULT 'pending') RETURNS jsonb AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', r.id, 'owner_name', r.owner_name, 'cnic_number', r.cnic_number, 'father_husband_name', r.father_husband_name, 'address', r.address,
    'vehicle_type', r.vehicle_type, 'vehicle_number', r.vehicle_number, 'model', r.model, 'color', r.color, 'has_ac', r.has_ac, 'total_seats', r.total_seats,
    'owner_id_card_url', r.owner_id_card_url, 'license_url', r.license_url, 'vehicle_doc_url', r.vehicle_doc_url, 'driver_photo_url', r.driver_photo_url,
    'wants_delivers', r.wants_delivers, 'wants_hourly', r.wants_hourly, 'wants_shadi', r.wants_shadi,
    'wants_out_of_city', r.wants_out_of_city, 'wants_night_booking', r.wants_night_booking, 'wants_service_class_ids', r.wants_service_class_ids,
    'status', r.status, 'is_village_resident', r.is_village_resident, 'rejection_reason', r.rejection_reason,
    'created_at', r.created_at, 'reviewed_at', r.reviewed_at,
    'submitter_name', pu.full_name, 'submitter_mobile', pu.mobile,
    'category_id', r.category_id, 'category_key', vc.key, 'category_name', vc.name, 'category_name_ur', vc.name_ur, 'category_emoji', vc.emoji,
    'category_per_km_pkr', vc.per_km_pkr, 'category_vehicle_kind', vc.vehicle_kind, 'category_min_cc', vc.min_cc, 'category_max_cc', vc.max_cc,
    'engine_cc', r.engine_cc, 'is_electric', r.is_electric, 'is_loader', r.is_loader, 'is_luxury_declared', r.is_luxury_declared
  ) ORDER BY r.created_at DESC), '[]'::jsonb)
  FROM vehicle_registration_requests r JOIN portal_users pu ON pu.id = r.portal_user_id
  LEFT JOIN vehicle_categories vc ON vc.id = r.category_id
  WHERE current_admin_permission('manage_parties') AND (p_status IS NULL OR r.status = p_status)
  LIMIT 200;
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;
