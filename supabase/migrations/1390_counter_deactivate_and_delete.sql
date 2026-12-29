-- Migration 1390: Round 7, item A5 — "Counters can't be deleted or
-- deactivated (only edit + save)."
--
-- fleet_counters (855) never had an is_active column at all, and
-- create_fleet_counter/update_fleet_counter (true-latest: 1138) are
-- its only write RPCs -- there was no way to retire a counter short
-- of leaving it in the list forever. "QA Test Counter 7" is actually
-- assigned to a real fleet_staff member (confirmed live, its id
-- matches a terminal_staff row's counter_id) -- exactly the case
-- deactivate (not delete) is for; delete is for a counter nobody
-- ever used.

ALTER TABLE fleet_counters ADD COLUMN IF NOT EXISTS is_active boolean NOT NULL DEFAULT true;

-- my_fleet_counters: CORRECTING MY OWN PRIOR MISTAKE. 1384 (this
-- engagement's own Round 6 fix, already applied live) was built on
-- 908's stale body and silently dropped 1198's address/address_ur/
-- phone/opening_hours fields -- a fourth instance of the stale-base-
-- regression bug class found this engagement (after route_departure_
-- chalan, my_fleet_staff, set_fleet_role_permission), this one
-- self-inflicted. True cumulative state is 1245 (city_ur/name_ur AND
-- address/phone/opening_hours together) -- reproduced in full below,
-- with is_active added and a new DEFAULT-false param to include
-- inactive rows. A trailing DEFAULT param still needs the old exact
-- signature dropped first: confirmed live just now that CREATE OR
-- REPLACE alone creates a SECOND overload instead of replacing the
-- first, and every existing one-argument call site then becomes
-- ambiguous ("is not unique") rather than quietly picking either --
-- 1310's own comment claiming otherwise for an identical case was
-- wrong, caught here by actually testing it instead of trusting that
-- precedent. Every existing consumer (every counter-picker dropdown
-- across the portal) keeps calling this with one argument and
-- transparently stops being offered a deactivated counter; only the
-- counters management page itself passes p_include_inactive: true, so
-- the owner can still see and reactivate one.
DROP FUNCTION IF EXISTS my_fleet_counters(uuid);

CREATE OR REPLACE FUNCTION my_fleet_counters(p_fleet_id uuid, p_include_inactive boolean DEFAULT false) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', c.id, 'city', c.city, 'city_ur', c.city_ur, 'name', c.name, 'name_ur', c.name_ur, 'lat', c.lat, 'lng', c.lng, 'cash_office_code', c.cash_office_code,
    'address', c.address, 'address_ur', c.address_ur, 'phone', c.phone, 'opening_hours', c.opening_hours,
    'is_active', c.is_active,
    'manager_name', (SELECT pu.full_name FROM fleet_staff fs JOIN portal_users pu ON pu.id = fs.portal_user_id WHERE fs.counter_id = c.id LIMIT 1),
    'today_bookings_count', (
      SELECT COUNT(*) FROM manual_ride_bookings mb WHERE mb.counter_id = c.id AND mb.status = 'confirmed'
        AND mb.travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date
    ),
    'cash_in_hand_pkr', COALESCE(collected.amt, 0) - COALESCE(remitted.amt, 0)
  ) ORDER BY c.city), '[]'::jsonb)
  FROM fleet_counters c
  LEFT JOIN LATERAL (
    SELECT SUM(mb.total_amount_pkr) AS amt FROM manual_ride_bookings mb
    WHERE mb.counter_id = c.id AND mb.payment_method = 'cash' AND mb.status = 'confirmed'
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r.amount_pkr) AS amt FROM fleet_counter_remittances r WHERE r.counter_id = c.id) remitted ON true
  WHERE c.fleet_id = p_fleet_id
    AND (c.is_active OR p_include_inactive)
    AND (EXISTS (SELECT 1 FROM fleets f WHERE f.id = c.fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = c.fleet_id AND fs.portal_user_id = current_portal_user_id()));
$$;
-- DROP FUNCTION resets grants to PUBLIC -- re-apply, same as the
-- original 855/1384 grant.
REVOKE ALL ON FUNCTION my_fleet_counters(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION my_fleet_counters(uuid, boolean) TO authenticated;

CREATE OR REPLACE FUNCTION set_fleet_counter_active(p_counter_id uuid, p_is_active boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_fleet_id uuid;
BEGIN
  SELECT c.fleet_id INTO v_fleet_id FROM fleet_counters c WHERE c.id = p_counter_id;
  IF v_fleet_id IS NULL OR NOT fleet_viewer_is_owner_or_fleet_manager(v_fleet_id) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;
  UPDATE fleet_counters SET is_active = p_is_active WHERE id = p_counter_id;
  PERFORM log_fleet_action(v_fleet_id, CASE WHEN p_is_active THEN 'counter_reactivated' ELSE 'counter_deactivated' END, jsonb_build_object('counter_id', p_counter_id));
END;
$$;
REVOKE ALL ON FUNCTION set_fleet_counter_active(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION set_fleet_counter_active(uuid, boolean) TO authenticated;

-- delete_fleet_counter: a genuine hard delete, only when truly unused.
-- fleet_counter_remittances CASCADEs on counter_id (855) -- deliberately
-- checked here too rather than letting that silently wipe real cash
-- history; every other FK (fleet_staff.counter_id/home_terminal_id,
-- fleet_staff_invites, manual_ride_bookings, route_stops,
-- driver_attendance_log, route_driver_cash_handovers.received_by_
-- counter_id) is plain REFERENCES (RESTRICT), so the DELETE itself
-- would fail loudly anyway -- this just gives a clear, specific reason
-- instead of a raw FK-violation error.
CREATE OR REPLACE FUNCTION delete_fleet_counter(p_counter_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_fleet_id uuid;
BEGIN
  SELECT c.fleet_id INTO v_fleet_id FROM fleet_counters c WHERE c.id = p_counter_id;
  IF v_fleet_id IS NULL OR NOT fleet_viewer_is_owner_or_fleet_manager(v_fleet_id) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;

  IF EXISTS (SELECT 1 FROM fleet_staff WHERE counter_id = p_counter_id OR home_terminal_id = p_counter_id)
    OR EXISTS (SELECT 1 FROM fleet_staff_invites WHERE counter_id = p_counter_id)
    OR EXISTS (SELECT 1 FROM manual_ride_bookings WHERE counter_id = p_counter_id)
    OR EXISTS (SELECT 1 FROM route_stops WHERE counter_id = p_counter_id)
    OR EXISTS (SELECT 1 FROM driver_attendance_log WHERE counter_id = p_counter_id)
    OR EXISTS (SELECT 1 FROM route_driver_cash_handovers WHERE received_by_counter_id = p_counter_id)
    OR EXISTS (SELECT 1 FROM fleet_counter_remittances WHERE counter_id = p_counter_id)
  THEN
    RAISE EXCEPTION 'This counter has staff, bookings or cash history on it -- deactivate it instead.' USING ERRCODE = 'P0001';
  END IF;

  DELETE FROM fleet_counters WHERE id = p_counter_id;
  PERFORM log_fleet_action(v_fleet_id, 'counter_deleted', jsonb_build_object('counter_id', p_counter_id));
END;
$$;
REVOKE ALL ON FUNCTION delete_fleet_counter(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION delete_fleet_counter(uuid) TO authenticated;
