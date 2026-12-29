-- Round 6 live check, item 7 (Round 5 leftover E): "terminal names
-- still English in Urdu mode" on the cash pages -- fleet_counter_cash_
-- positions (true-latest 1165) never selected fleet_counters.city_ur/
-- name_ur at all (added 1146, backfilled 1244, already used correctly
-- elsewhere e.g. my_terminal_departures_board per 1376), so the
-- frontend had no Urdu value to fall back to even once fixed there.
-- True-latest body reproduced verbatim with the two columns added.
CREATE OR REPLACE FUNCTION public.fleet_counter_cash_positions(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_result jsonb;
  v_is_owner boolean;
  v_role varchar;
  v_my_counter_id uuid;
BEGIN
  v_is_owner := EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id());
  SELECT fs.role, fs.counter_id INTO v_role, v_my_counter_id FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();

  IF NOT (
    v_is_owner
    OR fleet_staff_role_has_permission(p_fleet_id, v_role, 'cash')
    OR current_admin_permission('manage_parties')
  ) THEN
    RAISE EXCEPTION 'You do not have cash access on this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'counter_id', c.id, 'city', c.city, 'city_ur', c.city_ur, 'name', c.name, 'name_ur', c.name_ur,
    'total_collected_pkr', COALESCE(collected.amt, 0), 'total_remitted_pkr', COALESCE(remitted.amt, 0),
    'cash_in_hand_pkr', COALESCE(collected.amt, 0) - COALESCE(remitted.amt, 0)
  ) ORDER BY c.city), '[]'::jsonb) INTO v_result
  FROM fleet_counters c
  LEFT JOIN LATERAL (
    SELECT SUM(CASE
      WHEN mb.status = 'confirmed' THEN mb.total_amount_pkr
      WHEN mb.status = 'cancelled' THEN mb.total_amount_pkr - COALESCE(mb.refund_amount_pkr, mb.total_amount_pkr)
      ELSE 0
    END) AS amt
    FROM manual_ride_bookings mb
    WHERE mb.counter_id = c.id AND mb.payment_method = 'cash' AND mb.status IN ('confirmed', 'cancelled')
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r.amount_pkr) AS amt FROM fleet_counter_remittances r WHERE r.counter_id = c.id AND r.status = 'confirmed') remitted ON true
  WHERE c.fleet_id = p_fleet_id
    AND (v_is_owner OR current_admin_permission('manage_parties') OR v_role = 'accountant' OR c.id = v_my_counter_id);
  RETURN v_result;
END;
$function$;
