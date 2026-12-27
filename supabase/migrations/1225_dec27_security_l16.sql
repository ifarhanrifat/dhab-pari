-- Dec 27 signed-in test run, L16 (HIGH): /portal/fleet/reports showed
-- Rs 0 profit for December for an accountant, despite real cash sitting
-- in terminals and with drivers -- not because there was nothing to
-- report, but because fleet_pl_report (already fleet-level gated via
-- fleet_viewer_is_owner_or_accountant, which lets owner/accountant
-- through) called vehicle_dashboard_summary(vehicle_id) per vehicle to
-- get each one's earnings, and THAT function has its own separate,
-- narrower gate (is_vehicle_operator OR is_admin_of_vehicle_village) --
-- an accountant satisfies neither, so every single vehicle in the loop
-- raised "You do not manage this vehicle.", the whole report call
-- failed, and the page's `pl?.fleet_month_profit_pkr ?? 0` fallback
-- silently rendered Rs 0 instead of surfacing the error.
--
-- Split the earnings computation itself out from vehicle_dashboard_summary's
-- own per-caller authorization check, so a caller that's already been
-- authorized at a higher level (the fleet, here) doesn't have to also
-- satisfy the single-vehicle-operator check meant for someone calling
-- this about one vehicle directly.
create or replace function public.vehicle_earnings_summary(p_vehicle_id uuid)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE
  v_vehicle vehicles%ROWTYPE;
  v_balance decimal := 0;
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_today_earnings decimal := 0; v_month_earnings decimal := 0;
  v_today_jobs int := 0; v_month_jobs int := 0;
  v_pending_bookings int;
  v_last_settle RECORD;
  v_avg_rating decimal;
BEGIN
  SELECT * INTO v_vehicle FROM vehicles WHERE id = p_vehicle_id;
  v_balance := seller_account_balance(ensure_vehicle_account(p_vehicle_id));

  WITH jobs AS (
    SELECT b.total_amount_pkr AS amount, COALESCE(b.confirmed_at, b.seat_accepted_at, b.announced_at) AT TIME ZONE 'Asia/Karachi' AS at
    FROM ride_bookings b JOIN vehicle_routes r ON r.id = b.route_id
    WHERE r.vehicle_id = p_vehicle_id AND b.status = 'confirmed'
    UNION ALL
    SELECT mb.total_amount_pkr, mb.created_at AT TIME ZONE 'Asia/Karachi'
    FROM manual_ride_bookings mb JOIN vehicle_routes r ON r.id = mb.route_id
    WHERE r.vehicle_id = p_vehicle_id AND mb.status = 'confirmed'
    UNION ALL
    SELECT lb.fare_pkr, lb.created_at AT TIME ZONE 'Asia/Karachi'
    FROM route_luggage_bookings lb JOIN vehicle_routes r ON r.id = lb.route_id
    WHERE r.vehicle_id = p_vehicle_id AND lb.status != 'cancelled'
    UNION ALL
    SELECT b.total_amount_pkr, b.completed_at AT TIME ZONE 'Asia/Karachi'
    FROM vehicle_trip_bookings b
    WHERE b.vehicle_id = p_vehicle_id AND b.status = 'completed' AND b.completed_at IS NOT NULL
    UNION ALL
    SELECT coalesce(b.total_amount_pkr, b.base_amount_pkr), b.ended_at AT TIME ZONE 'Asia/Karachi'
    FROM hourly_bookings b
    WHERE b.vehicle_id = p_vehicle_id AND b.status_confirmed AND b.ended_at IS NOT NULL
    UNION ALL
    SELECT sr.advance_share_pkr, sr.paid_out_at AT TIME ZONE 'Asia/Karachi'
    FROM shadi_vehicle_requests sr
    WHERE sr.vehicle_id = p_vehicle_id AND sr.payout_voucher_id IS NOT NULL AND sr.paid_out_at IS NOT NULL
    UNION ALL
    SELECT o.delivery_fee_pkr, o.delivered_at AT TIME ZONE 'Asia/Karachi'
    FROM shop_orders o
    WHERE o.delivery_vehicle_id = p_vehicle_id AND o.fulfillment_status = 'delivered' AND o.delivered_at IS NOT NULL
    UNION ALL
    SELECT GREATEST(0, coalesce(c.total_pkr, 0) - coalesce(c.goods_budget_pkr, 0)), c.completed_at AT TIME ZONE 'Asia/Karachi'
    FROM dispatch_calls c
    WHERE c.accepted_vehicle_id = p_vehicle_id AND c.status = 'completed' AND c.completed_at IS NOT NULL
    UNION ALL
    SELECT b.total_amount_pkr, b.ended_at AT TIME ZONE 'Asia/Karachi'
    FROM equipment_bookings b
    WHERE b.vehicle_id = p_vehicle_id AND b.status_confirmed AND b.ended_at IS NOT NULL
    UNION ALL
    SELECT b.total_amount_pkr, b.ended_at AT TIME ZONE 'Asia/Karachi'
    FROM rental_bookings b
    WHERE b.vehicle_id = p_vehicle_id AND b.status_confirmed AND b.ended_at IS NOT NULL
  )
  SELECT
    COALESCE(SUM(amount) FILTER (WHERE at::date = v_today), 0),
    COALESCE(SUM(amount) FILTER (WHERE date_trunc('month', at) = date_trunc('month', v_today::timestamp)), 0),
    COUNT(*) FILTER (WHERE at::date = v_today),
    COUNT(*) FILTER (WHERE date_trunc('month', at) = date_trunc('month', v_today::timestamp))
  INTO v_today_earnings, v_month_earnings, v_today_jobs, v_month_jobs
  FROM jobs;

  SELECT count(*) INTO v_pending_bookings FROM ride_bookings b JOIN vehicle_routes r ON r.id = b.route_id
    WHERE r.vehicle_id = p_vehicle_id AND b.status = 'announced';

  SELECT settled_date, amount_pkr INTO v_last_settle FROM collector_settlements WHERE vehicle_id = p_vehicle_id ORDER BY settled_date DESC LIMIT 1;

  SELECT round(avg(r.stars)::numeric, 1) INTO v_avg_rating FROM ratings r WHERE r.target_party_type = 'vehicle' AND r.target_party_id = p_vehicle_id;

  RETURN jsonb_build_object(
    'balance_pkr', v_balance, 'commission_mode', v_vehicle.commission_mode, 'lumpsum_fee_pkr', v_vehicle.lumpsum_fee_pkr,
    'commission_pct', vehicle_commission_pct(v_vehicle.vehicle_type, 'intercity'),
    'today_earnings_pkr', v_today_earnings, 'month_earnings_pkr', v_month_earnings,
    'today_jobs_count', v_today_jobs, 'month_jobs_count', v_month_jobs,
    'pending_bookings_count', v_pending_bookings,
    'last_settlement_date', v_last_settle.settled_date, 'last_settlement_amount', v_last_settle.amount_pkr,
    'avg_rating', v_avg_rating
  );
END;
$function$;

-- vehicle_earnings_summary has no auth check of its own by design --
-- it's meant to only ever be reached through a caller that already
-- gated the request (vehicle_dashboard_summary's own operator/admin
-- check, or fleet_pl_report's fleet-level one). Revoking execute from
-- anon/authenticated (naming them explicitly -- revoking from PUBLIC
-- alone does nothing on Supabase, PUBLIC isn't in either role's grant
-- chain) stops a client calling it directly and getting any vehicle's
-- earnings/balance with no check at all; SECURITY DEFINER functions
-- still reach it fine since they run as the owning role, not the caller.
revoke execute on function public.vehicle_earnings_summary(uuid) from public, anon, authenticated;

create or replace function public.vehicle_dashboard_summary(p_vehicle_id uuid)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
DECLARE v_portal_user_id uuid := current_portal_user_id();
BEGIN
  IF v_portal_user_id IS NULL THEN RAISE EXCEPTION 'Sign in required.' USING ERRCODE = 'P0001'; END IF;
  IF NOT (is_vehicle_operator(p_vehicle_id) OR is_admin_of_vehicle_village(p_vehicle_id)) THEN RAISE EXCEPTION 'You do not manage this vehicle.' USING ERRCODE = 'P0001'; END IF;
  RETURN vehicle_earnings_summary(p_vehicle_id);
END;
$function$;

create or replace function public.fleet_pl_report(p_fleet_id uuid)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE
  v_today date := (now() AT TIME ZONE 'Asia/Karachi')::date;
  v_vehicles jsonb := '[]'::jsonb;
  v_fleet_today_profit decimal := 0; v_fleet_month_profit decimal := 0;
  v_cash_in_counters decimal := 0; v_cash_with_drivers decimal := 0;
  r record; v_summary jsonb; v_today_exp decimal; v_month_exp decimal;
BEGIN
  IF NOT fleet_viewer_is_owner_or_accountant(p_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can view this report.' USING ERRCODE = 'P0001';
  END IF;

  FOR r IN SELECT v.id, v.owner_name, v.vehicle_type, v.vehicle_number FROM vehicles v WHERE v.fleet_id = p_fleet_id AND v.is_active
  LOOP
    v_summary := vehicle_earnings_summary(r.id);

    SELECT COALESCE(SUM(amount_pkr) FILTER (WHERE expense_date = v_today), 0),
           COALESCE(SUM(amount_pkr) FILTER (WHERE date_trunc('month', expense_date) = date_trunc('month', v_today)), 0)
      INTO v_today_exp, v_month_exp FROM vehicle_expenses WHERE vehicle_id = r.id;

    v_vehicles := v_vehicles || jsonb_build_object(
      'vehicle_id', r.id, 'owner_name', r.owner_name, 'vehicle_type', r.vehicle_type, 'vehicle_number', r.vehicle_number,
      'today_earnings_pkr', v_summary->'today_earnings_pkr', 'today_expenses_pkr', v_today_exp,
      'today_profit_pkr', (v_summary->>'today_earnings_pkr')::decimal - v_today_exp,
      'month_earnings_pkr', v_summary->'month_earnings_pkr', 'month_expenses_pkr', v_month_exp,
      'month_profit_pkr', (v_summary->>'month_earnings_pkr')::decimal - v_month_exp,
      'wallet_balance_pkr', v_summary->'balance_pkr'
    );
    v_fleet_today_profit := v_fleet_today_profit + (v_summary->>'today_earnings_pkr')::decimal - v_today_exp;
    v_fleet_month_profit := v_fleet_month_profit + (v_summary->>'month_earnings_pkr')::decimal - v_month_exp;
  END LOOP;

  -- Same formula fleet_counter_cash_positions uses per-counter, summed
  -- fleet-wide (now refund-aware too, item 9).
  SELECT COALESCE(SUM(collected.amt), 0) - COALESCE(SUM(remitted.amt), 0) INTO v_cash_in_counters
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
  LEFT JOIN LATERAL (SELECT SUM(r2.amount_pkr) AS amt FROM fleet_counter_remittances r2 WHERE r2.counter_id = c.id AND r2.status = 'confirmed') remitted ON true
  WHERE c.fleet_id = p_fleet_id;

  -- Same formula fleet_vehicle_cash_positions uses per-vehicle, summed
  -- fleet-wide (now refund-aware too, item 9).
  SELECT COALESCE(SUM(collected.amt), 0) - COALESCE(SUM(remitted.amt), 0) INTO v_cash_with_drivers
  FROM vehicles v
  LEFT JOIN LATERAL (
    SELECT
      COALESCE((SELECT SUM(rb.total_amount_pkr) FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id
        WHERE vr.vehicle_id = v.id AND rb.announced_method = 'cash' AND rb.status = 'confirmed'), 0)
      + COALESCE((SELECT SUM(CASE
          WHEN mb.status = 'confirmed' OR mb.status = 'no_show' THEN mb.total_amount_pkr
          WHEN mb.status = 'cancelled' THEN mb.total_amount_pkr - COALESCE(mb.refund_amount_pkr, mb.total_amount_pkr)
          ELSE 0
        END) FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id
        WHERE vr.vehicle_id = v.id AND mb.payment_method = 'cash' AND mb.status IN ('confirmed', 'no_show', 'cancelled') AND mb.counter_id IS NULL), 0)
    AS amt
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r3.amount_pkr) AS amt FROM vehicle_cash_remittances r3 WHERE r3.vehicle_id = v.id) remitted ON true
  WHERE v.fleet_id = p_fleet_id AND v.is_active;

  RETURN jsonb_build_object(
    'vehicles', v_vehicles, 'fleet_today_profit_pkr', v_fleet_today_profit, 'fleet_month_profit_pkr', v_fleet_month_profit,
    'cash_in_counters_pkr', v_cash_in_counters, 'cash_with_drivers_pkr', v_cash_with_drivers
  );
END;
$function$;
