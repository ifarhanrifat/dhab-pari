-- H5, overnight order Dec 28: "the pre-trip vehicle check is really
-- 2-state (tap = ok / leave alone = not-ok), with no way to tell 'I
-- looked at the tyres and they're fine' apart from 'I never looked at
-- the tyres' -- both just read as the same default grey button."
-- Checked first (same discipline as every other part tonight): a
-- fail already blocks start_route_run (1184/1301's own
-- NOT (tyres_ok AND lights_ok AND brakes_ok AND mirrors_ok AND
-- documents_ok) check) and already alerts every owner/fleet staff
-- member (submit_vehicle_inspection's own portal_notifications
-- insert) -- both halves of H5's own "a fail blocks Start and alerts
-- the owner" ask were already real. The one actual gap is the missing
-- third state itself: vehicle_inspections.*_ok are plain NOT NULL
-- booleans, so "not checked" cannot be stored or displayed as
-- anything other than "failed" -- which erases a genuinely useful
-- distinction for whoever reviews the history (a real reported brake
-- failure needs to look different from a driver who rushed the form).
--
-- Adding varchar status columns ('pass' | 'fail' | 'not_checked') as
-- the new source of truth, backfilling every existing row from its
-- own boolean (those were real explicit submissions, not unchecked
-- defaults, so they backfill to pass/fail, never not_checked). The
-- boolean columns stay and keep being written -- derived from status
-- as (status = 'pass') -- so start_route_run's own gate above needs
-- no change at all: 'fail' and 'not_checked' both still compute to
-- false and still block the run, exactly the policy H5 asks for.

ALTER TABLE vehicle_inspections
  ADD COLUMN IF NOT EXISTS tyres_status varchar,
  ADD COLUMN IF NOT EXISTS lights_status varchar,
  ADD COLUMN IF NOT EXISTS brakes_status varchar,
  ADD COLUMN IF NOT EXISTS mirrors_status varchar,
  ADD COLUMN IF NOT EXISTS documents_status varchar;

UPDATE vehicle_inspections SET
  tyres_status = COALESCE(tyres_status, CASE WHEN tyres_ok THEN 'pass' ELSE 'fail' END),
  lights_status = COALESCE(lights_status, CASE WHEN lights_ok THEN 'pass' ELSE 'fail' END),
  brakes_status = COALESCE(brakes_status, CASE WHEN brakes_ok THEN 'pass' ELSE 'fail' END),
  mirrors_status = COALESCE(mirrors_status, CASE WHEN mirrors_ok THEN 'pass' ELSE 'fail' END),
  documents_status = COALESCE(documents_status, CASE WHEN documents_ok THEN 'pass' ELSE 'fail' END)
WHERE tyres_status IS NULL OR lights_status IS NULL OR brakes_status IS NULL OR mirrors_status IS NULL OR documents_status IS NULL;

ALTER TABLE vehicle_inspections
  ALTER COLUMN tyres_status SET NOT NULL, ALTER COLUMN tyres_status SET DEFAULT 'not_checked',
  ALTER COLUMN lights_status SET NOT NULL, ALTER COLUMN lights_status SET DEFAULT 'not_checked',
  ALTER COLUMN brakes_status SET NOT NULL, ALTER COLUMN brakes_status SET DEFAULT 'not_checked',
  ALTER COLUMN mirrors_status SET NOT NULL, ALTER COLUMN mirrors_status SET DEFAULT 'not_checked',
  ALTER COLUMN documents_status SET NOT NULL, ALTER COLUMN documents_status SET DEFAULT 'not_checked',
  ADD CONSTRAINT vehicle_inspections_tyres_status_check CHECK (tyres_status IN ('pass', 'fail', 'not_checked')),
  ADD CONSTRAINT vehicle_inspections_lights_status_check CHECK (lights_status IN ('pass', 'fail', 'not_checked')),
  ADD CONSTRAINT vehicle_inspections_brakes_status_check CHECK (brakes_status IN ('pass', 'fail', 'not_checked')),
  ADD CONSTRAINT vehicle_inspections_mirrors_status_check CHECK (mirrors_status IN ('pass', 'fail', 'not_checked')),
  ADD CONSTRAINT vehicle_inspections_documents_status_check CHECK (documents_status IN ('pass', 'fail', 'not_checked'));

-- Additive trailing params -- a legacy caller passing only the old
-- booleans still works exactly as before (status derives from the
-- boolean it gave); the new driver UI passes real status strings and
-- the boolean columns are derived from THOSE instead, so the
-- 'not_checked' case still correctly blocks start_route_run.
CREATE OR REPLACE FUNCTION submit_vehicle_inspection(
  p_vehicle_id uuid, p_tyres_ok boolean, p_lights_ok boolean, p_brakes_ok boolean,
  p_mirrors_ok boolean, p_documents_ok boolean, p_fuel_level_pct int, p_remarks text,
  p_tyres_status varchar DEFAULT NULL, p_lights_status varchar DEFAULT NULL, p_brakes_status varchar DEFAULT NULL,
  p_mirrors_status varchar DEFAULT NULL, p_documents_status varchar DEFAULT NULL
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_id uuid; v_portal_user_id uuid := current_portal_user_id();
  v_tyres_status varchar := COALESCE(p_tyres_status, CASE WHEN p_tyres_ok THEN 'pass' ELSE 'fail' END);
  v_lights_status varchar := COALESCE(p_lights_status, CASE WHEN p_lights_ok THEN 'pass' ELSE 'fail' END);
  v_brakes_status varchar := COALESCE(p_brakes_status, CASE WHEN p_brakes_ok THEN 'pass' ELSE 'fail' END);
  v_mirrors_status varchar := COALESCE(p_mirrors_status, CASE WHEN p_mirrors_ok THEN 'pass' ELSE 'fail' END);
  v_documents_status varchar := COALESCE(p_documents_status, CASE WHEN p_documents_ok THEN 'pass' ELSE 'fail' END);
  v_tyres_ok boolean := v_tyres_status = 'pass'; v_lights_ok boolean := v_lights_status = 'pass';
  v_brakes_ok boolean := v_brakes_status = 'pass'; v_mirrors_ok boolean := v_mirrors_status = 'pass';
  v_documents_ok boolean := v_documents_status = 'pass';
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in first.' USING ERRCODE = 'P0001'; END IF;
  IF NOT (can_manage_vehicle(p_vehicle_id) OR EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.vehicle_id = p_vehicle_id AND vr.co_driver_portal_user_id = v_portal_user_id)) THEN
    RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001';
  END IF;
  IF v_tyres_status NOT IN ('pass', 'fail', 'not_checked') OR v_lights_status NOT IN ('pass', 'fail', 'not_checked')
    OR v_brakes_status NOT IN ('pass', 'fail', 'not_checked') OR v_mirrors_status NOT IN ('pass', 'fail', 'not_checked')
    OR v_documents_status NOT IN ('pass', 'fail', 'not_checked') THEN
    RAISE EXCEPTION 'Invalid check status.' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO vehicle_inspections (
    vehicle_id, portal_user_id, tyres_ok, lights_ok, brakes_ok, mirrors_ok, documents_ok,
    tyres_status, lights_status, brakes_status, mirrors_status, documents_status, fuel_level_pct, remarks
  )
  VALUES (
    p_vehicle_id, v_portal_user_id, v_tyres_ok, v_lights_ok, v_brakes_ok, v_mirrors_ok, v_documents_ok,
    v_tyres_status, v_lights_status, v_brakes_status, v_mirrors_status, v_documents_status,
    p_fuel_level_pct, NULLIF(trim(coalesce(p_remarks, '')), '')
  )
  RETURNING id INTO v_id;

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  SELECT DISTINCT r.pu_id, 'vehicle_inspection_submitted', 'Vehicle inspection submitted',
    'A pre-trip inspection was just submitted' || (CASE
      WHEN NOT (v_tyres_ok AND v_lights_ok AND v_brakes_ok AND v_mirrors_ok AND v_documents_ok) THEN
        ' — ' || (SELECT string_agg(label, ', ') FROM (
          SELECT 'tyres ' || v_tyres_status AS label WHERE v_tyres_status != 'pass'
          UNION ALL SELECT 'lights ' || v_lights_status WHERE v_lights_status != 'pass'
          UNION ALL SELECT 'brakes ' || v_brakes_status WHERE v_brakes_status != 'pass'
          UNION ALL SELECT 'mirrors ' || v_mirrors_status WHERE v_mirrors_status != 'pass'
          UNION ALL SELECT 'documents ' || v_documents_status WHERE v_documents_status != 'pass'
        ) flagged)
      ELSE '' END),
    '/portal/fleet/vehicles'
  FROM (
    SELECT f.owning_portal_user_id AS pu_id FROM vehicles v JOIN fleets f ON f.id = v.fleet_id WHERE v.id = p_vehicle_id
    UNION
    SELECT fs.portal_user_id FROM vehicles v JOIN fleet_staff fs ON fs.fleet_id = v.fleet_id WHERE v.id = p_vehicle_id
  ) r WHERE r.pu_id IS NOT NULL AND r.pu_id <> v_portal_user_id;

  RETURN v_id;
END;
$$;
GRANT EXECUTE ON FUNCTION submit_vehicle_inspection(uuid, boolean, boolean, boolean, boolean, boolean, int, text, varchar, varchar, varchar, varchar, varchar) TO authenticated;

CREATE OR REPLACE FUNCTION latest_vehicle_inspection(p_vehicle_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT (can_manage_vehicle(p_vehicle_id) OR EXISTS (SELECT 1 FROM vehicle_routes vr WHERE vr.vehicle_id = p_vehicle_id AND vr.co_driver_portal_user_id = current_portal_user_id())) THEN
    RETURN NULL;
  END IF;
  RETURN (
    SELECT jsonb_build_object(
      'created_at', vi.created_at, 'tyres_ok', vi.tyres_ok, 'lights_ok', vi.lights_ok, 'brakes_ok', vi.brakes_ok,
      'mirrors_ok', vi.mirrors_ok, 'documents_ok', vi.documents_ok, 'fuel_level_pct', vi.fuel_level_pct, 'remarks', vi.remarks,
      'tyres_status', vi.tyres_status, 'lights_status', vi.lights_status, 'brakes_status', vi.brakes_status,
      'mirrors_status', vi.mirrors_status, 'documents_status', vi.documents_status
    )
    FROM vehicle_inspections vi WHERE vi.vehicle_id = p_vehicle_id ORDER BY vi.created_at DESC LIMIT 1
  );
END;
$$;
