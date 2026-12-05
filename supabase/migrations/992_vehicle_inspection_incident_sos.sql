-- Real build, 2026-12-05: Vehicle Check (pre-trip inspection), Safety &
-- Incident (structured report), and the driver's Emergency/SOS "Send
-- Alert" action -- three screens shown in a reference driver-app
-- mockup that had NO backing data model anywhere in this app before
-- today (vehicle records only ever stored registration documents, not
-- an inspection or incident log). Built as real, persisted features
-- rather than decorative screens, matching this session's own standard.
--
-- Authorization on all three: can_manage_vehicle(vehicle_id) (the
-- vehicle's own bound driver, the fleet owner, or fleet staff -- 854)
-- OR the caller is that vehicle's CURRENT route's co-driver (not
-- covered by can_manage_vehicle, which only ever looks at
-- vehicles.portal_user_id, not vehicle_routes.co_driver_portal_user_id).

CREATE TABLE IF NOT EXISTS vehicle_inspections (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  vehicle_id uuid NOT NULL REFERENCES vehicles(id) ON DELETE CASCADE,
  portal_user_id uuid NOT NULL REFERENCES portal_users(id),
  tyres_ok boolean NOT NULL, lights_ok boolean NOT NULL, brakes_ok boolean NOT NULL,
  mirrors_ok boolean NOT NULL, documents_ok boolean NOT NULL,
  fuel_level_pct int,
  remarks text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS vehicle_inspections_vehicle_idx ON vehicle_inspections(vehicle_id, created_at DESC);
ALTER TABLE vehicle_inspections ENABLE ROW LEVEL SECURITY;
CREATE POLICY "vehicle_inspections_member_read" ON vehicle_inspections FOR SELECT TO authenticated
  USING (can_manage_vehicle(vehicle_id) OR EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.vehicle_id = vehicle_inspections.vehicle_id AND vr.co_driver_portal_user_id = current_portal_user_id()));
-- No direct INSERT policy -- writes only via submit_vehicle_inspection below.

CREATE TABLE IF NOT EXISTS vehicle_incidents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  vehicle_id uuid NOT NULL REFERENCES vehicles(id) ON DELETE CASCADE,
  portal_user_id uuid NOT NULL REFERENCES portal_users(id),
  incident_type varchar NOT NULL,
  description text,
  photo_url text,
  status varchar NOT NULL DEFAULT 'reported',
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS vehicle_incidents_vehicle_idx ON vehicle_incidents(vehicle_id, created_at DESC);
ALTER TABLE vehicle_incidents ENABLE ROW LEVEL SECURITY;
CREATE POLICY "vehicle_incidents_member_read" ON vehicle_incidents FOR SELECT TO authenticated
  USING (can_manage_vehicle(vehicle_id) OR EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.vehicle_id = vehicle_incidents.vehicle_id AND vr.co_driver_portal_user_id = current_portal_user_id()));
-- No direct INSERT policy -- writes only via report_vehicle_incident below.

-- ═════════════════════════════════════════════════════════════════════
-- submit_vehicle_inspection — Vehicle Check's "Submit Report" button.
-- ═════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION submit_vehicle_inspection(
  p_vehicle_id uuid, p_tyres_ok boolean, p_lights_ok boolean, p_brakes_ok boolean,
  p_mirrors_ok boolean, p_documents_ok boolean, p_fuel_level_pct int, p_remarks text
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid; v_portal_user_id uuid := current_portal_user_id();
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  IF NOT (can_manage_vehicle(p_vehicle_id) OR EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.vehicle_id = p_vehicle_id AND vr.co_driver_portal_user_id = v_portal_user_id)) THEN
    RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO vehicle_inspections (vehicle_id, portal_user_id, tyres_ok, lights_ok, brakes_ok, mirrors_ok, documents_ok, fuel_level_pct, remarks)
  VALUES (p_vehicle_id, v_portal_user_id, p_tyres_ok, p_lights_ok, p_brakes_ok, p_mirrors_ok, p_documents_ok, p_fuel_level_pct, NULLIF(trim(coalesce(p_remarks, '')), ''))
  RETURNING id INTO v_id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  SELECT DISTINCT r.pu_id, 'vehicle_inspection_submitted', 'Vehicle inspection submitted',
    'A pre-trip inspection was just submitted' || (CASE WHEN NOT (p_tyres_ok AND p_lights_ok AND p_brakes_ok AND p_mirrors_ok AND p_documents_ok) THEN ' — one or more items flagged' ELSE '' END), '/portal/fleet/vehicles'
  FROM (
    SELECT f.owning_portal_user_id AS pu_id FROM vehicles v JOIN fleets f ON f.id = v.fleet_id WHERE v.id = p_vehicle_id
    UNION
    SELECT fs.portal_user_id FROM vehicles v JOIN fleet_staff fs ON fs.fleet_id = v.fleet_id WHERE v.id = p_vehicle_id
  ) r WHERE r.pu_id IS NOT NULL AND r.pu_id <> v_portal_user_id;

  RETURN v_id;
END;
$$;
GRANT EXECUTE ON FUNCTION submit_vehicle_inspection(uuid, boolean, boolean, boolean, boolean, boolean, int, text) TO authenticated;

-- Read-only: lets the client prefill the checklist with whatever the
-- last submitted inspection said, same "show what's already known"
-- convention vehicle_ride_stake_info (734) established.
CREATE OR REPLACE FUNCTION latest_vehicle_inspection(p_vehicle_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT (can_manage_vehicle(p_vehicle_id) OR EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.vehicle_id = p_vehicle_id AND vr.co_driver_portal_user_id = current_portal_user_id())) THEN
    RETURN NULL;
  END IF;
  RETURN (
    SELECT jsonb_build_object(
      'created_at', vi.created_at, 'tyres_ok', vi.tyres_ok, 'lights_ok', vi.lights_ok, 'brakes_ok', vi.brakes_ok,
      'mirrors_ok', vi.mirrors_ok, 'documents_ok', vi.documents_ok, 'fuel_level_pct', vi.fuel_level_pct, 'remarks', vi.remarks
    )
    FROM vehicle_inspections vi WHERE vi.vehicle_id = p_vehicle_id ORDER BY vi.created_at DESC LIMIT 1
  );
END;
$$;
GRANT EXECUTE ON FUNCTION latest_vehicle_inspection(uuid) TO authenticated;

-- ═════════════════════════════════════════════════════════════════════
-- report_vehicle_incident — Safety & Incident's "Report Incident" button.
-- ═════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION report_vehicle_incident(p_vehicle_id uuid, p_incident_type varchar, p_description text, p_photo_url text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid; v_portal_user_id uuid := current_portal_user_id();
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  IF NOT (can_manage_vehicle(p_vehicle_id) OR EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.vehicle_id = p_vehicle_id AND vr.co_driver_portal_user_id = v_portal_user_id)) THEN
    RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001';
  END IF;
  IF p_incident_type IS NULL OR trim(p_incident_type) = '' THEN RAISE EXCEPTION 'Pick an incident type.' USING ERRCODE = 'P0001'; END IF;

  INSERT INTO vehicle_incidents (vehicle_id, portal_user_id, incident_type, description, photo_url)
  VALUES (p_vehicle_id, v_portal_user_id, p_incident_type, NULLIF(trim(coalesce(p_description, '')), ''), p_photo_url)
  RETURNING id INTO v_id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  SELECT DISTINCT r.pu_id, 'vehicle_incident_reported', 'Incident reported',
    initcap(p_incident_type) || ' reported' || (CASE WHEN p_description IS NOT NULL AND trim(p_description) <> '' THEN ' — ' || left(p_description, 140) ELSE '' END), '/portal/fleet/vehicles'
  FROM (
    SELECT f.owning_portal_user_id AS pu_id FROM vehicles v JOIN fleets f ON f.id = v.fleet_id WHERE v.id = p_vehicle_id
    UNION
    SELECT fs.portal_user_id FROM vehicles v JOIN fleet_staff fs ON fs.fleet_id = v.fleet_id WHERE v.id = p_vehicle_id
  ) r WHERE r.pu_id IS NOT NULL AND r.pu_id <> v_portal_user_id;

  RETURN v_id;
END;
$$;
GRANT EXECUTE ON FUNCTION report_vehicle_incident(uuid, varchar, text, text) TO authenticated;

-- ═════════════════════════════════════════════════════════════════════
-- send_driver_sos_alert — Emergency screen's "Send Alert" button.
-- Shares the driver's current GPS point (plain Google-Maps search URL,
-- no API key needed -- same mapsSearchUrl() trick already used
-- elsewhere) with the fleet owner and fleet staff as a real
-- portal_notifications row. "Call Now" (tel:1122) needs no backend at
-- all and is handled entirely client-side.
-- ═════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION send_driver_sos_alert(p_lat decimal, p_lng decimal) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_portal_user_id uuid := current_portal_user_id(); v_name text; v_maps_url text;
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  SELECT full_name INTO v_name FROM portal_users WHERE id = v_portal_user_id;
  v_maps_url := 'https://www.google.com/maps/search/?api=1&query=' || p_lat::text || ',' || p_lng::text;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  SELECT DISTINCT r.pu_id, 'driver_sos_alert', 'SOS — driver needs help',
    COALESCE(v_name, 'A driver') || ' sent an SOS alert from the road.', v_maps_url
  FROM (
    SELECT f.owning_portal_user_id AS pu_id FROM vehicles v JOIN fleets f ON f.id = v.fleet_id WHERE v.portal_user_id = v_portal_user_id
    UNION
    SELECT fs.portal_user_id FROM vehicles v JOIN fleet_staff fs ON fs.fleet_id = v.fleet_id WHERE v.portal_user_id = v_portal_user_id
  ) r WHERE r.pu_id IS NOT NULL AND r.pu_id <> v_portal_user_id;
END;
$$;
GRANT EXECUTE ON FUNCTION send_driver_sos_alert(decimal, decimal) TO authenticated;

-- notification_preferences is keyed (tenant_id, event_type) since
-- migration 590 -- one row per tenant per event type, not global.
INSERT INTO notification_preferences (tenant_id, event_type, label, whatsapp_enabled, popup_enabled)
SELECT t.id, e.event_type, e.label, false, true
FROM tenants t CROSS JOIN (VALUES
  ('vehicle_inspection_submitted', 'Vehicle inspection submitted'),
  ('vehicle_incident_reported', 'Vehicle incident reported'),
  ('driver_sos_alert', 'Driver SOS alert')
) AS e(event_type, label)
ON CONFLICT (tenant_id, event_type) DO NOTHING;
