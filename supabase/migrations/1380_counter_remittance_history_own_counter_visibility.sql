-- Round 6 live check, item 2 (money): Peshawar counter's staff deposit
-- history listed only 2 of 4 deposits counted toward its own balance
-- (confirmed live: GT Road Terminal has 4 confirmed fleet_counter_
-- remittances totalling ₨60,000 against ₨54,600 collected -- the
-- -₨5,400 balance -- but 2 of those 4 were entered directly by the
-- fleet owner with received_by_portal_user_id left null, so the
-- terminal staff member viewing their own counter's history, who
-- neither recorded nor received those two rows, never saw them).
--
-- fleet_counter_remittance_history's own true-latest (1226) scopes
-- a non-owner/non-accountant viewer to "rows I personally recorded or
-- received" -- fleet_counter_cash_positions (true-latest 1165) scopes
-- the same viewer's BALANCE to "every confirmed remittance against my
-- assigned counter" instead, regardless of who recorded/received it.
-- History needs the same "my own counter" scope as the balance it's
-- explaining, or the two can disagree exactly like this. True-latest
-- body reproduced verbatim with fleet_staff.counter_id resolved and
-- added as one more OR branch.
create or replace function public.fleet_counter_remittance_history(p_fleet_id uuid, p_limit integer DEFAULT 50)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE v_is_owner boolean; v_role varchar; v_my_counter_id uuid;
BEGIN
  v_is_owner := EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id());
  SELECT fs.role, fs.counter_id INTO v_role, v_my_counter_id FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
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
          OR r.counter_id = v_my_counter_id
        )
      ORDER BY r.created_at DESC
      LIMIT p_limit
    ) sub
  ), '[]'::jsonb);
END;
$function$;
