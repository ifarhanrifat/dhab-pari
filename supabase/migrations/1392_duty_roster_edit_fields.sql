-- Migration 1392: Round 7, item A1 follow-up. edit_duty_shift (1386)
-- was built but never actually wired to a frontend edit control --
-- only delete was. The roster list only ever returned display labels
-- (vehicle_number, route_label), not the raw vehicle_id/route_id an
-- edit form needs to pre-fill its vehicle/route selects the same way
-- the create form already does. fleet_driver_duty_roster (true-latest:
-- 912) true-replace, adding those two ids to the output -- same
-- query, nothing else changed.
CREATE OR REPLACE FUNCTION fleet_driver_duty_roster(p_fleet_id uuid, p_date date DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_date date := COALESCE(p_date, (now() AT TIME ZONE 'Asia/Karachi')::date);
BEGIN
  IF NOT (EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id())) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'id', s.id, 'driver_name', pu.full_name, 'vehicle_id', v.id, 'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type,
      'route_id', vr.id, 'route_label', CASE WHEN vr.id IS NOT NULL THEN vr.origin || ' → ' || vr.destination ELSE NULL END,
      'shift_start', s.shift_start, 'shift_end', s.shift_end, 'incident_note', s.incident_note,
      'handover_from_shift_id', s.handover_from_shift_id,
      'rest_break_count', (SELECT COUNT(*) FROM driver_duty_rest_breaks b WHERE b.duty_shift_id = s.id)
    ) ORDER BY s.shift_start)
    FROM driver_duty_shifts s
    JOIN fleet_staff fs ON fs.id = s.fleet_staff_id
    JOIN portal_users pu ON pu.id = fs.portal_user_id
    JOIN vehicles v ON v.id = s.vehicle_id
    LEFT JOIN vehicle_routes vr ON vr.id = s.route_id
    WHERE v.fleet_id = p_fleet_id AND s.shift_start::date = v_date
  ), '[]'::jsonb);
END;
$$;
REVOKE ALL ON FUNCTION fleet_driver_duty_roster(uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION fleet_driver_duty_roster(uuid, date) TO authenticated;
