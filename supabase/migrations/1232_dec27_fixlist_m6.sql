-- Dec 27 fix order, M6 (money): the "counts unpaid announced" part of
-- this item was already fixed (status = 'confirmed' only, an earlier
-- batch's L3). Three more parts of the same review item are still
-- live: this filtered by travel_date, so an advance sale shows up on
-- the day of the TRIP rather than the day the cash/transfer actually
-- came in, making the figure useless for same-day reconciliation; it
-- dropped no_show and retained-late-cancel money the same way the
-- cash-position functions did before M2 above; and any fleet_staff
-- row at all -- a driver, a mere terminal clerk -- could see the
-- fleet's full collection figures, with no cash/financial permission
-- check like the other money-reporting functions already require.
create or replace function public.fleet_collection_channels(p_fleet_id uuid, p_date date DEFAULT NULL::date)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE
  v_date date := COALESCE(p_date, (now() AT TIME ZONE 'Asia/Karachi')::date);
  v_online numeric; v_terminal numeric; v_driver numeric;
  v_role varchar;
BEGIN
  SELECT fs.role INTO v_role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
  IF NOT (
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
    OR fleet_staff_role_has_permission(p_fleet_id, v_role, 'cash')
    OR is_admin_of_fleet_village(p_fleet_id)
  ) THEN
    RAISE EXCEPTION 'You do not have cash access on this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT
    COALESCE((SELECT SUM(CASE
        WHEN rb.announced_method = 'pay_at_boarding' AND rb.fare_collected_at IS NULL THEN 0
        WHEN rb.status IN ('confirmed', 'no_show') THEN rb.total_amount_pkr
        WHEN rb.status = 'cancelled' THEN rb.total_amount_pkr - COALESCE(rb.refund_amount_pkr, rb.total_amount_pkr)
        ELSE 0
      END) FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
       WHERE v.fleet_id = p_fleet_id AND rb.status IN ('confirmed', 'no_show', 'cancelled')
         AND (COALESCE(rb.fare_collected_at, rb.confirmed_at) AT TIME ZONE 'Asia/Karachi')::date = v_date), 0),
    COALESCE((SELECT SUM(CASE
        WHEN mb.status IN ('confirmed', 'no_show') THEN mb.total_amount_pkr
        WHEN mb.status = 'cancelled' THEN mb.total_amount_pkr - COALESCE(mb.refund_amount_pkr, mb.total_amount_pkr)
        ELSE 0
      END) FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
       WHERE v.fleet_id = p_fleet_id AND mb.status IN ('confirmed', 'no_show', 'cancelled') AND mb.counter_id IS NOT NULL
         AND (mb.created_at AT TIME ZONE 'Asia/Karachi')::date = v_date), 0),
    COALESCE((SELECT SUM(CASE
        WHEN mb.status IN ('confirmed', 'no_show') THEN mb.total_amount_pkr
        WHEN mb.status = 'cancelled' THEN mb.total_amount_pkr - COALESCE(mb.refund_amount_pkr, mb.total_amount_pkr)
        ELSE 0
      END) FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id JOIN vehicles v ON v.id = vr.vehicle_id
       WHERE v.fleet_id = p_fleet_id AND mb.status IN ('confirmed', 'no_show', 'cancelled') AND mb.counter_id IS NULL
         AND (mb.created_at AT TIME ZONE 'Asia/Karachi')::date = v_date), 0)
  INTO v_online, v_terminal, v_driver;

  RETURN jsonb_build_object('online_pkr', v_online, 'terminal_pkr', v_terminal, 'driver_pkr', v_driver, 'total_pkr', v_online + v_terminal + v_driver);
END;
$function$;
