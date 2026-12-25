-- Dec 24 review, Plan 4, 4.9: "A trip edit screen with 'logged by'."
-- Let owner and admin correct a trip's times, bus and driver after the
-- fact, with every change logged by name. Done when: a corrected trip
-- shows the old and new values and who changed them.
--
-- route_runs itself has no vehicle/driver column at all (confirmed
-- live) — "which bus/driver ran it" is entirely derived at read time
-- (route_run_detail) from vehicle_routes.vehicle_id as the default,
-- overridden by an active route_run_substitutions row (whole-day
-- vehicle swap) and/or route_run_driver_shifts rows (mid-route driver
-- handover). A correction reuses those same live tables — so it
-- flows straight into the existing driver_timeline display everyone
-- already trusts — rather than building a second, parallel notion of
-- "who really drove this." The one genuinely new thing is a log of
-- what changed, since nothing before this recorded old value / new
-- value / who.

CREATE TABLE route_run_corrections (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  route_run_id uuid NOT NULL REFERENCES route_runs(id) ON DELETE CASCADE,
  field character varying NOT NULL CHECK (field IN ('started_at', 'ended_at', 'vehicle', 'driver')),
  old_value text,
  new_value text,
  reason text,
  corrected_by uuid NOT NULL REFERENCES portal_users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX route_run_corrections_run_idx ON route_run_corrections (route_run_id);
-- No grants to anon/authenticated at all (same pattern as
-- route_day_delays) — read and write only through the SECURITY
-- DEFINER RPCs below, which apply the real permission check.
ALTER TABLE route_run_corrections ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.correct_route_run(
  p_route_run_id uuid, p_started_at timestamptz DEFAULT NULL, p_ended_at timestamptz DEFAULT NULL,
  p_vehicle_id uuid DEFAULT NULL, p_driver_portal_user_id uuid DEFAULT NULL, p_reason text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_run route_runs%ROWTYPE; v_route vehicle_routes%ROWTYPE; v_date date;
  v_current_vehicle_id uuid; v_current_vehicle_label text; v_new_vehicle_label text;
  v_current_driver_name text; v_new_driver_name text;
  v_changed jsonb := '[]'::jsonb;
BEGIN
  SELECT * INTO v_run FROM route_runs WHERE id = p_route_run_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Trip not found.' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO v_route FROM vehicle_routes WHERE id = v_run.route_id;
  IF NOT (can_administer_vehicle(v_route.vehicle_id) OR COALESCE(current_admin_permission('manage_parties'), false)) THEN
    RAISE EXCEPTION 'Only a fleet manager, the owner or an admin can correct a trip.' USING ERRCODE = 'P0001';
  END IF;
  v_date := (v_run.started_at AT TIME ZONE 'Asia/Karachi')::date;

  IF p_started_at IS NOT NULL AND p_started_at IS DISTINCT FROM v_run.started_at THEN
    INSERT INTO route_run_corrections (route_run_id, field, old_value, new_value, reason, corrected_by)
    VALUES (p_route_run_id, 'started_at', to_char(v_run.started_at, 'DD Mon HH24:MI'), to_char(p_started_at, 'DD Mon HH24:MI'), p_reason, current_portal_user_id());
    UPDATE route_runs SET started_at = p_started_at WHERE id = p_route_run_id;
    v_changed := v_changed || '"started_at"'::jsonb;
  END IF;

  IF p_ended_at IS NOT NULL AND p_ended_at IS DISTINCT FROM v_run.ended_at THEN
    INSERT INTO route_run_corrections (route_run_id, field, old_value, new_value, reason, corrected_by)
    VALUES (p_route_run_id, 'ended_at', to_char(v_run.ended_at, 'DD Mon HH24:MI'), to_char(p_ended_at, 'DD Mon HH24:MI'), p_reason, current_portal_user_id());
    UPDATE route_runs SET ended_at = p_ended_at WHERE id = p_route_run_id;
    v_changed := v_changed || '"ended_at"'::jsonb;
  END IF;

  IF p_vehicle_id IS NOT NULL THEN
    SELECT COALESCE(
      (SELECT s.substitute_vehicle_id FROM route_run_substitutions s WHERE s.route_id = v_run.route_id AND s.run_date = v_date AND s.status = 'active'),
      v_route.vehicle_id
    ) INTO v_current_vehicle_id;
    IF p_vehicle_id IS DISTINCT FROM v_current_vehicle_id THEN
      IF NOT EXISTS (SELECT 1 FROM vehicles WHERE id = p_vehicle_id AND is_active) THEN
        RAISE EXCEPTION 'Pick an active vehicle.' USING ERRCODE = 'P0001';
      END IF;
      SELECT owner_name || ' · ' || COALESCE(vehicle_number, vehicle_type) INTO v_current_vehicle_label FROM vehicles WHERE id = v_current_vehicle_id;
      SELECT owner_name || ' · ' || COALESCE(vehicle_number, vehicle_type) INTO v_new_vehicle_label FROM vehicles WHERE id = p_vehicle_id;
      INSERT INTO route_run_corrections (route_run_id, field, old_value, new_value, reason, corrected_by)
      VALUES (p_route_run_id, 'vehicle', v_current_vehicle_label, v_new_vehicle_label, p_reason, current_portal_user_id());

      IF p_vehicle_id = v_route.vehicle_id THEN
        UPDATE route_run_substitutions SET status = 'cancelled' WHERE route_id = v_run.route_id AND run_date = v_date AND status = 'active';
      ELSE
        INSERT INTO route_run_substitutions (route_id, run_date, original_vehicle_id, substitute_vehicle_id, reason, created_by)
        VALUES (v_run.route_id, v_date, v_route.vehicle_id, p_vehicle_id, 'admin_assigned', current_portal_user_id())
        ON CONFLICT (route_id, run_date) DO UPDATE SET substitute_vehicle_id = excluded.substitute_vehicle_id, reason = 'admin_assigned', status = 'active', created_by = excluded.created_by, created_at = now();
      END IF;
      v_changed := v_changed || '"vehicle"'::jsonb;
    END IF;
  END IF;

  IF p_driver_portal_user_id IS NOT NULL THEN
    SELECT pu.full_name INTO v_current_driver_name
    FROM route_run_driver_shifts sh JOIN portal_users pu ON pu.id = sh.driver_portal_user_id
    WHERE sh.route_run_id = p_route_run_id ORDER BY sh.started_at DESC LIMIT 1;
    IF v_current_driver_name IS NULL THEN
      SELECT v.owner_name INTO v_current_driver_name FROM vehicles v WHERE v.id = v_route.vehicle_id;
    END IF;
    SELECT full_name INTO v_new_driver_name FROM portal_users WHERE id = p_driver_portal_user_id;
    IF v_new_driver_name IS NULL THEN RAISE EXCEPTION 'Driver not found.' USING ERRCODE = 'P0001'; END IF;
    IF v_new_driver_name IS DISTINCT FROM v_current_driver_name THEN
      INSERT INTO route_run_corrections (route_run_id, field, old_value, new_value, reason, corrected_by)
      VALUES (p_route_run_id, 'driver', v_current_driver_name, v_new_driver_name, p_reason, current_portal_user_id());
      -- Setting the definitive driver for the whole run overrides
      -- whatever shift intervals were on record — this is a correction
      -- to the final record, not another live handover. Span it across
      -- whatever the run's times are AFTER the started_at/ended_at
      -- correction above, not the stale pre-correction v_run copy.
      DELETE FROM route_run_driver_shifts WHERE route_run_id = p_route_run_id;
      INSERT INTO route_run_driver_shifts (route_run_id, driver_portal_user_id, started_at, ended_at)
      VALUES (p_route_run_id, p_driver_portal_user_id, COALESCE(p_started_at, v_run.started_at), COALESCE(p_ended_at, v_run.ended_at));
      v_changed := v_changed || '"driver"'::jsonb;
    END IF;
  END IF;

  RETURN jsonb_build_object('changed', v_changed);
END;
$function$;

CREATE OR REPLACE FUNCTION public.route_run_corrections_for(p_route_run_id uuid) RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'field', c.field, 'old_value', c.old_value, 'new_value', c.new_value, 'reason', c.reason,
    'corrected_by_name', pu.full_name, 'created_at', c.created_at
  ) ORDER BY c.created_at DESC), '[]'::jsonb)
  FROM route_run_corrections c
  JOIN portal_users pu ON pu.id = c.corrected_by
  JOIN route_runs rr ON rr.id = c.route_run_id
  JOIN vehicle_routes vr ON vr.id = rr.route_id
  WHERE c.route_run_id = p_route_run_id
    AND (can_manage_vehicle(vr.vehicle_id) OR COALESCE(current_admin_permission('manage_parties'), false));
$function$;

-- Fleet owners had no list of their own past runs at all (only
-- admin_recent_route_runs, admin-only) — needed for the new owner-
-- facing Trips page this correction screen lives on.
CREATE OR REPLACE FUNCTION public.my_recent_route_runs(p_from date, p_to date) RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', rr.id, 'route_id', rr.route_id, 'direction', rr.direction, 'started_at', rr.started_at, 'ended_at', rr.ended_at,
    'origin', vr.origin, 'destination', vr.destination, 'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type
  ) ORDER BY rr.started_at DESC), '[]'::jsonb)
  FROM route_runs rr
  JOIN vehicle_routes vr ON vr.id = rr.route_id
  JOIN vehicles v ON v.id = vr.vehicle_id
  WHERE can_administer_vehicle(v.id)
    AND (rr.started_at AT TIME ZONE 'Asia/Karachi')::date BETWEEN p_from AND p_to
$function$;
