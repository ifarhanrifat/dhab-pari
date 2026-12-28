-- Migration 1306, Part J item 5 (overnight order Dec 28, "New features"
-- list): "document expiry and maintenance-due reminders". Document
-- expiry alerts already existed (881, fleet_document_alerts) and already
-- surface on the Fleet Dashboard's Action Centre panel. Maintenance work
-- orders (892, vehicle_maintenance_orders) already carry a due_date and
-- a status, but a scheduled/in_progress order sitting past its due_date
-- was never surfaced anywhere except the one dedicated Maintenance page
-- a fleet owner has to remember to open — no proactive reminder at all.
--
-- fleet_document_alerts already returns a generic
-- {vehicle_id, owner_name, vehicle_number, document_type, expiry_date,
-- days_remaining, status} shape that fleet/page.tsx's Action Centre
-- renders purely off document_type (via mv.docType.*) and status —
-- it has no hardcoded knowledge of the 3 real document types. Unioning
-- a synthetic 'maintenance_due' row in means the existing panel picks
-- these up with zero frontend change beyond one new i18n key.

CREATE OR REPLACE FUNCTION fleet_document_alerts(p_fleet_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_result jsonb;
BEGIN
  IF NOT (EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id())) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(row ORDER BY (row->>'days_remaining')::int), '[]'::jsonb) INTO v_result FROM (
    SELECT jsonb_build_object(
      'vehicle_id', v.id, 'owner_name', v.owner_name, 'vehicle_number', v.vehicle_number,
      'document_type', vd.document_type, 'expiry_date', vd.expiry_date,
      'days_remaining', (vd.expiry_date - (now() AT TIME ZONE 'Asia/Karachi')::date),
      'status', CASE WHEN vd.expiry_date < (now() AT TIME ZONE 'Asia/Karachi')::date THEN 'expired' ELSE 'expiring_soon' END
    ) AS row
    FROM vehicle_documents vd JOIN vehicles v ON v.id = vd.vehicle_id
    WHERE v.fleet_id = p_fleet_id AND vd.expiry_date <= (now() AT TIME ZONE 'Asia/Karachi')::date + 30
    UNION ALL
    SELECT jsonb_build_object(
      'vehicle_id', v.id, 'owner_name', v.owner_name, 'vehicle_number', v.vehicle_number,
      'document_type', 'maintenance_due', 'expiry_date', mo.due_date,
      'days_remaining', (mo.due_date - (now() AT TIME ZONE 'Asia/Karachi')::date),
      'status', CASE WHEN mo.due_date < (now() AT TIME ZONE 'Asia/Karachi')::date THEN 'expired' ELSE 'expiring_soon' END
    ) AS row
    FROM vehicle_maintenance_orders mo JOIN vehicles v ON v.id = mo.vehicle_id
    WHERE v.fleet_id = p_fleet_id AND mo.status IN ('scheduled', 'in_progress') AND mo.due_date IS NOT NULL
      AND mo.due_date <= (now() AT TIME ZONE 'Asia/Karachi')::date + 30
  ) rows;
  RETURN v_result;
END;
$$;
REVOKE ALL ON FUNCTION fleet_document_alerts(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION fleet_document_alerts(uuid) TO authenticated;
