-- Dec 27 signed-in test run, L17 (MEDIUM): confirm_counter_remittance
-- already stamps confirmed_by on the row, but fleet_counter_remittance_
-- history never selected it or resolved it to a name, so a confirmed
-- deposit's history line showed who recorded and who received it, but
-- never who actually confirmed it landed in the bank.
create or replace function public.fleet_counter_remittance_history(p_fleet_id uuid, p_limit integer DEFAULT 50)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE v_is_owner boolean; v_role varchar;
BEGIN
  v_is_owner := EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id());
  SELECT fs.role INTO v_role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
  IF NOT (v_is_owner OR v_role IS NOT NULL) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(row ORDER BY sort_time DESC) FROM (
      SELECT jsonb_build_object(
        'id', r.id, 'amount_pkr', r.amount_pkr, 'note', r.note, 'status', r.status,
        'created_at', r.created_at, 'confirmed_at', r.confirmed_at,
        'counter_label', fc.city || COALESCE(' · ' || fc.name, ''),
        'recorded_by_name', pu.full_name, 'received_by_name', pu2.full_name, 'confirmed_by_name', pu3.full_name
      ) AS row, r.created_at AS sort_time
      FROM fleet_counter_remittances r
      JOIN fleet_counters fc ON fc.id = r.counter_id
      LEFT JOIN portal_users pu ON pu.id = r.recorded_by_portal_user_id
      LEFT JOIN portal_users pu2 ON pu2.id = r.received_by_portal_user_id
      LEFT JOIN portal_users pu3 ON pu3.id = r.confirmed_by
      WHERE fc.fleet_id = p_fleet_id
        AND (
          v_is_owner OR v_role = 'accountant'
          OR r.recorded_by_portal_user_id = current_portal_user_id()
          OR r.received_by_portal_user_id = current_portal_user_id()
        )
      ORDER BY r.created_at DESC
      LIMIT p_limit
    ) sub
  ), '[]'::jsonb);
END;
$function$;
