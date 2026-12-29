-- Dec 29 third live retest (round 4), item 4: the roster already
-- computes route_day_has_rest_violation for the co-driver (half of
-- its own existing "rest_violation" OR'd flag, true-latest: 1356/
-- 1359's fleet_route_roster) but never exposed that half on its own
-- -- so a row whose *co-driver* specifically is busy elsewhere (the
-- exact "default co-driver" case 1362's sale gate now blocks) only
-- ever got the generic, unattributed "rest violation" badge, never
-- the dedicated red "دوسرا ڈرائیور چاہیے" chip the counter's own
-- sale-blocked error already shows for the same condition. No new
-- RPC call -- route_day_has_rest_violation(co_eff.fleet_staff_id) was
-- already being computed as one side of the existing OR; this just
-- also returns it standalone. Every other key copied verbatim.
--
-- Check query, once applied:
--   set local role authenticated;
--   set local request.jwt.claims = '{"sub":"14fb8c6d-2042-4ba9-a3da-05ee697f77fd","role":"authenticated"}';
--   select r->>'vehicle_number', r->>'the_date', r->>'co_driver_via', r->>'co_driver_rest_violation'
--   from jsonb_array_elements(fleet_route_roster('0ad2186e-6cd6-4369-81f2-74bda2d30558'::uuid, '2026-12-30'::date, '2026-12-31'::date)) r
--   where (r->>'vehicle_number') in ('QA-BUS-02','QA-COA-03');
--   -- expect co_driver_rest_violation = true on both.

CREATE OR REPLACE FUNCTION public.fleet_route_roster(p_fleet_id uuid, p_date_from date, p_date_to date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT (EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id())) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF p_date_to - p_date_from > 60 THEN RAISE EXCEPTION 'Pick a range of at most 60 days.' USING ERRCODE = 'P0001'; END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(row ORDER BY (row->>'the_date')::date, row->>'departure_time') FROM (
      SELECT jsonb_build_object(
        'route_id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'origin_ur', vr.origin_ur, 'destination_ur', vr.destination_ur, 'departure_time', vr.departure_time,
        'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type,
        'the_date', d::date, 'is_return_leg', false,
        'driver_fleet_staff_id', eff.fleet_staff_id, 'driver_name', eff.driver_name, 'via', eff.via,
        'is_override', EXISTS (SELECT 1 FROM route_day_assignments a WHERE a.route_id = vr.id AND a.assignment_date = d::date),
        'override_note', (SELECT note FROM route_day_assignments a WHERE a.route_id = vr.id AND a.assignment_date = d::date),
        'driver_on_leave', eff.fleet_staff_id IS NOT NULL AND EXISTS (SELECT 1 FROM driver_leave dl WHERE dl.fleet_staff_id = eff.fleet_staff_id AND dl.leave_date = d::date),
        'duty_hours', round(((SELECT window_end_min FROM route_busy_window(vr.departure_time, vr.return_departure_time, vr.route_duration_min)) - (SELECT window_start_min FROM route_busy_window(vr.departure_time, vr.return_departure_time, vr.route_duration_min))) / 60.0, 1),
        'requires_second_driver', route_requires_second_driver(vr.id),
        'co_driver_fleet_staff_id', co_eff.fleet_staff_id, 'co_driver_name', co_eff.driver_name, 'co_driver_via', co_eff.via,
        'co_driver_rest_violation', co_eff.fleet_staff_id IS NOT NULL AND route_day_has_rest_violation(vr.id, d::date, co_eff.fleet_staff_id),
        'rest_violation', route_day_has_rest_violation(vr.id, d::date, eff.fleet_staff_id) OR route_day_has_rest_violation(vr.id, d::date, co_eff.fleet_staff_id)
      ) AS row
      FROM vehicle_routes vr
      JOIN vehicles v ON v.id = vr.vehicle_id
      CROSS JOIN generate_series(p_date_from, p_date_to, interval '1 day') d
      LEFT JOIN LATERAL effective_route_driver(vr.id, d::date) eff ON true
      LEFT JOIN LATERAL effective_route_co_driver(vr.id, d::date) co_eff ON true
      WHERE v.fleet_id = p_fleet_id AND vr.is_active AND v.is_active
        AND extract(dow FROM d)::int = ANY(vr.days_of_week)

      UNION ALL

      SELECT jsonb_build_object(
        'route_id', vr.id, 'origin', vr.destination, 'destination', vr.origin, 'origin_ur', vr.destination_ur, 'destination_ur', vr.origin_ur, 'departure_time', vr.return_departure_time,
        'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type,
        'the_date', d::date, 'is_return_leg', true,
        'driver_fleet_staff_id', eff.fleet_staff_id, 'driver_name', eff.driver_name, 'via', eff.via,
        'is_override', EXISTS (SELECT 1 FROM route_day_assignments a WHERE a.route_id = vr.id AND a.assignment_date = d::date),
        'override_note', (SELECT note FROM route_day_assignments a WHERE a.route_id = vr.id AND a.assignment_date = d::date),
        'driver_on_leave', eff.fleet_staff_id IS NOT NULL AND EXISTS (SELECT 1 FROM driver_leave dl WHERE dl.fleet_staff_id = eff.fleet_staff_id AND dl.leave_date = d::date),
        'duty_hours', round(((SELECT window_end_min FROM route_busy_window(vr.departure_time, vr.return_departure_time, vr.route_duration_min)) - (SELECT window_start_min FROM route_busy_window(vr.departure_time, vr.return_departure_time, vr.route_duration_min))) / 60.0, 1),
        'requires_second_driver', route_requires_second_driver(vr.id),
        'co_driver_fleet_staff_id', co_eff.fleet_staff_id, 'co_driver_name', co_eff.driver_name, 'co_driver_via', co_eff.via,
        'co_driver_rest_violation', co_eff.fleet_staff_id IS NOT NULL AND route_day_has_rest_violation(vr.id, d::date, co_eff.fleet_staff_id),
        'rest_violation', route_day_has_rest_violation(vr.id, d::date, eff.fleet_staff_id) OR route_day_has_rest_violation(vr.id, d::date, co_eff.fleet_staff_id)
      ) AS row
      FROM vehicle_routes vr
      JOIN vehicles v ON v.id = vr.vehicle_id
      CROSS JOIN generate_series(p_date_from, p_date_to, interval '1 day') d
      LEFT JOIN LATERAL effective_route_driver(vr.id, d::date) eff ON true
      LEFT JOIN LATERAL effective_route_co_driver(vr.id, d::date) co_eff ON true
      WHERE v.fleet_id = p_fleet_id AND vr.is_active AND v.is_active AND vr.is_two_way AND vr.return_departure_time IS NOT NULL
        AND extract(dow FROM d)::int = ANY(vr.return_days_of_week)
    ) rows
  ), '[]'::jsonb);
END;
$function$;
