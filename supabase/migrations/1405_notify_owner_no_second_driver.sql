-- Part E Stage E3 (Dec 30 order), D5.1 duty card: "'دوسرا ڈرائیور:
-- نام · دستیاب' (or 'دوسرا ڈرائیور نہیں ملا · مالک کو بتا دیا گیا')
-- before start."
--
-- effective_route_co_driver (true-latest: 1355) already tells the
-- caller whether a co-driver was found at all (via = 'needs_cover' or
-- 'no_driver', fleet_staff_id NULL either way); this is the "مالک کو
-- بتا دیا گیا" half -- a real notification to the fleet owner (and
-- fleet_manager, since they run day-to-day duty the same way an
-- owner does elsewhere in this app) the first time the driver's own
-- duty card shows that state, so the owner actually learns about the
-- gap instead of the driver just seeing an empty status.
CREATE OR REPLACE FUNCTION public.notify_owner_no_second_driver(p_route_id uuid, p_date date)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_route vehicle_routes%ROWTYPE; v_vehicle vehicles%ROWTYPE; v_fleet fleets%ROWTYPE;
BEGIN
  SELECT * INTO v_route FROM vehicle_routes WHERE id = p_route_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Route not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_vehicle FROM vehicles WHERE id = v_route.vehicle_id;
  SELECT * INTO v_fleet FROM fleets WHERE id = v_vehicle.fleet_id;
  IF NOT (is_route_administrator(p_route_id) OR is_route_operator(p_route_id)) THEN
    RAISE EXCEPTION 'You do not manage this route.' USING ERRCODE = 'P0001';
  END IF;

  IF v_fleet.owning_portal_user_id IS NOT NULL THEN
    INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
    VALUES (v_fleet.owning_portal_user_id, 'route_needs_second_driver', 'No second driver assigned', 'دوسرا ڈرائیور مقرر نہیں',
      v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(p_date, 'DD Mon YYYY') || ' has no second driver assigned, and the route needs one.',
      COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' — ' || to_char(p_date, 'DD Mon') || ' کو دوسرا ڈرائیور مقرر نہیں، جبکہ اس روٹ کو درکار ہے۔',
      '/portal/fleet/roster');
  END IF;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, title_ur, body, body_ur, link)
  SELECT fs.portal_user_id, 'route_needs_second_driver', 'No second driver assigned', 'دوسرا ڈرائیور مقرر نہیں',
    v_route.origin || ' → ' || v_route.destination || ' on ' || to_char(p_date, 'DD Mon YYYY') || ' has no second driver assigned, and the route needs one.',
    COALESCE(v_route.origin_ur, v_route.origin) || ' سے ' || COALESCE(v_route.destination_ur, v_route.destination) || ' — ' || to_char(p_date, 'DD Mon') || ' کو دوسرا ڈرائیور مقرر نہیں، جبکہ اس روٹ کو درکار ہے۔',
    '/portal/fleet/roster'
  FROM fleet_staff fs WHERE fs.fleet_id = v_vehicle.fleet_id AND fs.role = 'fleet_manager';

  PERFORM log_fleet_action(v_vehicle.fleet_id, 'no_second_driver_notified', jsonb_build_object('route_id', p_route_id, 'date', p_date));
END;
$$;
REVOKE ALL ON FUNCTION public.notify_owner_no_second_driver(uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.notify_owner_no_second_driver(uuid, date) TO authenticated;
