-- Dec 27 fix order, M2 (money): two real gaps still live, found by
-- re-diffing these two functions against the actual review text --
-- the counter-side fix for no_show that fleet_vehicle_cash_positions
-- already carries (item 9, an earlier batch) was never mirrored onto
-- fleet_counter_cash_positions, and fleet_vehicle_cash_positions'
-- OWN ride_bookings half only ever looked for announced_method='cash',
-- never a pay-at-boarding fare that's actually been collected
-- (fare_collected_at set via mark_fare_collected_at_boarding).
create or replace function public.fleet_counter_cash_positions(p_fleet_id uuid)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE
  v_result jsonb;
  v_is_owner boolean;
  v_role varchar;
  v_my_counter_id uuid;
  v_is_admin boolean;
BEGIN
  v_is_owner := EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id());
  SELECT fs.role, fs.counter_id INTO v_role, v_my_counter_id FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
  v_is_admin := is_admin_of_fleet_village(p_fleet_id);

  IF NOT (
    v_is_owner
    OR fleet_staff_role_has_permission(p_fleet_id, v_role, 'cash')
    OR v_is_admin
  ) THEN
    RAISE EXCEPTION 'You do not have cash access on this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'counter_id', c.id, 'city', c.city, 'name', c.name,
    'total_collected_pkr', COALESCE(collected.amt, 0), 'total_remitted_pkr', COALESCE(remitted.amt, 0),
    'cash_in_hand_pkr', COALESCE(collected.amt, 0) - COALESCE(remitted.amt, 0)
  ) ORDER BY c.city), '[]'::jsonb) INTO v_result
  FROM fleet_counters c
  LEFT JOIN LATERAL (
    SELECT SUM(CASE
      WHEN mb.status = 'confirmed' OR mb.status = 'no_show' THEN mb.total_amount_pkr
      WHEN mb.status = 'cancelled' THEN mb.total_amount_pkr - COALESCE(mb.refund_amount_pkr, mb.total_amount_pkr)
      ELSE 0
    END) AS amt
    FROM manual_ride_bookings mb
    WHERE mb.counter_id = c.id AND mb.payment_method = 'cash' AND mb.status IN ('confirmed', 'no_show', 'cancelled')
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r.amount_pkr) AS amt FROM fleet_counter_remittances r WHERE r.counter_id = c.id AND r.status = 'confirmed') remitted ON true
  WHERE c.fleet_id = p_fleet_id
    AND (v_is_owner OR v_is_admin OR v_role = 'accountant' OR c.id = v_my_counter_id);
  RETURN v_result;
END;
$function$;

create or replace function public.fleet_vehicle_cash_positions(p_fleet_id uuid)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE v_result jsonb; v_role varchar;
BEGIN
  SELECT fs.role INTO v_role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
  IF NOT (
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
    OR COALESCE(v_role = 'accountant', false)
    OR is_admin_of_fleet_village(p_fleet_id)
  ) THEN
    RAISE EXCEPTION 'You do not have cash access on this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'vehicle_id', v.id, 'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type, 'vehicle_number', v.vehicle_number,
    'total_collected_pkr', COALESCE(collected.amt, 0), 'total_remitted_pkr', COALESCE(remitted.amt, 0),
    'cash_in_hand_pkr', COALESCE(collected.amt, 0) - COALESCE(remitted.amt, 0)
  ) ORDER BY v.owner_name), '[]'::jsonb) INTO v_result
  FROM vehicles v
  LEFT JOIN LATERAL (
    SELECT
      COALESCE((SELECT SUM(rb.total_amount_pkr) FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id
        WHERE vr.vehicle_id = v.id AND rb.status = 'confirmed'
          AND (rb.announced_method = 'cash' OR (rb.announced_method = 'pay_at_boarding' AND rb.fare_collected_at IS NOT NULL))), 0)
      + COALESCE((SELECT SUM(CASE
          WHEN mb.status = 'confirmed' OR mb.status = 'no_show' THEN mb.total_amount_pkr
          WHEN mb.status = 'cancelled' THEN mb.total_amount_pkr - COALESCE(mb.refund_amount_pkr, mb.total_amount_pkr)
          ELSE 0
        END) FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id
        WHERE vr.vehicle_id = v.id AND mb.payment_method = 'cash' AND mb.status IN ('confirmed', 'no_show', 'cancelled') AND mb.counter_id IS NULL), 0)
    AS amt
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r.amount_pkr) AS amt FROM vehicle_cash_remittances r WHERE r.vehicle_id = v.id) remitted ON true
  WHERE v.fleet_id = p_fleet_id AND v.is_active;
  RETURN v_result;
END;
$function$;
