-- Dec 27 fix order, B10 (broken flow): assign_route_substitute only
-- ever notified the ORIGINAL vehicle's own registered portal_user_id
-- -- on a fleet that rosters drivers onto vehicles per shift
-- (driver_duty_shifts), that's not necessarily today's actual driver
-- at all, so the person being replaced today could never find out.
-- Now also notifies whoever's on-duty shift for that vehicle covers
-- today, if that's a different person.
create or replace function public.assign_route_substitute(p_route_id uuid, p_substitute_vehicle_id uuid, p_reason character varying)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  v_route vehicle_routes%ROWTYPE; v_original_owner_name varchar; v_substitute_portal_user_id uuid; v_original_portal_user_id uuid;
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_substitute_seats int; v_mismatched_count int;
  v_original_duty_driver_id uuid;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;

  IF NOT (can_administer_vehicle(v_route.vehicle_id) OR is_admin_of_vehicle_village(v_route.vehicle_id)) THEN
    RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001';
  END IF;

  SELECT total_seats INTO v_substitute_seats FROM vehicles WHERE id = p_substitute_vehicle_id AND is_active;
  IF v_substitute_seats IS NULL THEN
    RAISE EXCEPTION 'Pick an active vehicle.' USING ERRCODE = 'P0001';
  END IF;
  IF p_substitute_vehicle_id = v_route.vehicle_id THEN RAISE EXCEPTION 'That is already this route''s own vehicle.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO route_run_substitutions (route_id, run_date, original_vehicle_id, substitute_vehicle_id, reason, created_by)
  VALUES (p_route_id, v_today, v_route.vehicle_id, p_substitute_vehicle_id, p_reason, current_portal_user_id())
  ON CONFLICT (route_id, run_date) DO UPDATE SET substitute_vehicle_id = excluded.substitute_vehicle_id, reason = excluded.reason, status = 'active', created_by = excluded.created_by, created_at = now();

  SELECT owner_name, portal_user_id INTO v_original_owner_name, v_original_portal_user_id FROM vehicles WHERE id = v_route.vehicle_id;
  SELECT portal_user_id INTO v_substitute_portal_user_id FROM vehicles WHERE id = p_substitute_vehicle_id;

  SELECT fs.portal_user_id INTO v_original_duty_driver_id
  FROM driver_duty_shifts s JOIN fleet_staff fs ON fs.id = s.fleet_staff_id
  WHERE s.vehicle_id = v_route.vehicle_id AND s.shift_start::date = v_today
  ORDER BY (s.route_id = p_route_id) DESC, s.shift_start DESC LIMIT 1;

  SELECT count(*) INTO v_mismatched_count FROM (
    SELECT seat_number FROM ride_booking_seat_numbers WHERE route_id = p_route_id AND travel_date = v_today AND seat_number > v_substitute_seats
    UNION
    SELECT seat_number FROM route_subscriptions WHERE route_id = p_route_id AND status IN ('active', 'pending') AND seat_number > v_substitute_seats
  ) x;
  IF v_mismatched_count > 0 AND v_original_portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_original_portal_user_id, 'route_substitute_seat_mismatch', 'Seat mismatch with today''s substitute vehicle',
      'آج کی متبادل گاڑی میں نشست کا فرق',
      v_mismatched_count || ' already-booked seat(s) don''t exist on today''s substitute (' || v_substitute_seats || ' seats) — contact the affected rider(s) to arrange their seat.',
      v_mismatched_count || ' پہلے سے بک شدہ نشست(یں) آج کی متبادل گاڑی (' || v_substitute_seats || ' نشستیں) میں موجود نہیں — متاثرہ مسافر(وں) سے رابطہ کر کے نشست طے کریں۔',
      '/portal/my-vehicle/routes');
  END IF;

  IF v_substitute_portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_substitute_portal_user_id, 'route_substitute_assigned', 'You''re covering a route today',
      'آج آپ یہ روٹ سنبھال رہے ہیں',
      v_route.origin || ' → ' || v_route.destination || ' for today — settle today''s fare with ' || COALESCE(v_original_owner_name, 'the regular driver') || ' directly, the app does not move this money.',
      COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' — آج کا کرایہ ' || COALESCE(v_original_owner_name, 'باقاعدہ ڈرائیور') || ' سے خود طے کریں، ایپ یہ رقم منتقل نہیں کرتی۔',
      '/portal/my-vehicle/routes');
  END IF;
  IF v_original_portal_user_id IS NOT NULL AND v_original_portal_user_id IS DISTINCT FROM v_substitute_portal_user_id THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_original_portal_user_id, 'route_substitute_assigned', 'A substitute is covering your route today',
      'آج آپ کے روٹ پر متبادل گاڑی چلے گی',
      v_route.origin || ' → ' || v_route.destination || ' is being covered today.',
      COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' آج متبادل گاڑی سنبھال رہی ہے۔',
      '/portal/my-vehicle/routes');
  END IF;
  IF v_original_duty_driver_id IS NOT NULL AND v_original_duty_driver_id IS DISTINCT FROM v_original_portal_user_id AND v_original_duty_driver_id IS DISTINCT FROM v_substitute_portal_user_id THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_original_duty_driver_id, 'route_substitute_assigned', 'A substitute is covering your route today',
      'آج آپ کے روٹ پر متبادل گاڑی چلے گی',
      v_route.origin || ' → ' || v_route.destination || ' is being covered today.',
      COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' آج متبادل گاڑی سنبھال رہی ہے۔',
      '/portal/my-vehicle/routes');
  END IF;
  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
  SELECT rp.portal_user_id, 'route_substitute_assigned', 'A substitute driver is covering today',
    'آج متبادل گاڑی یہ سفر کرے گی',
    v_route.origin || ' → ' || v_route.destination || ' will be run by a substitute vehicle today.',
    COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' آج متبادل گاڑی چلائے گی۔',
    '/portal/marketplace/route/' || p_route_id
  FROM route_participants rp WHERE rp.route_id = p_route_id AND rp.is_active = true;
END;
$function$;
