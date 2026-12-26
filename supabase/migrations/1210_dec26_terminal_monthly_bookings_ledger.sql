-- Real ask, 2026-12-26: a terminal staff member booked a real round
-- trip paid via JazzCash and had no way to find it again except by
-- guessing the exact travel date in the search filter (fixed earlier
-- today), and no way at all to see what OTHER staff at the same
-- terminal booked and collected this month -- every page here was
-- scoped to either one exact date or one booking at a time. This adds
-- a whole-month, whole-terminal ledger: every booking recorded at a
-- counter this month, who recorded it, how it was paid, and its
-- status -- scoped by CREATED date (when the money was actually
-- collected), not travel date, so an advance booking shows up in the
-- month it was paid for, not buried in some future month.
--
-- Same counter-visibility rule as fleet_counter_cash_positions
-- (855): terminal staff see only their own counter; the fleet owner,
-- an accountant, or a platform admin with manage_parties can see any
-- counter on this fleet.
--
-- Follow-up, same day: "not only this month, but record will be
-- full, the default will display this month's record" -- p_all_time
-- lets the UI's own toggle fetch the whole history on demand while
-- still defaulting to the current month on first load.
create or replace function fleet_terminal_monthly_bookings(p_counter_id uuid, p_month date default null, p_all_time boolean default false)
returns jsonb
language plpgsql
stable security definer
set search_path to 'public'
as $function$
declare
  v_result jsonb;
  v_month date := coalesce(date_trunc('month', p_month)::date, date_trunc('month', (now() at time zone 'Asia/Karachi')::date)::date);
  v_month_end date := (v_month + interval '1 month')::date;
  v_fleet_id uuid;
  v_is_owner boolean;
  v_role varchar;
  v_my_counter_id uuid;
begin
  select fleet_id into v_fleet_id from fleet_counters where id = p_counter_id;
  if v_fleet_id is null then raise exception 'Terminal not found.' using errcode = 'P0001'; end if;

  v_is_owner := exists (select 1 from fleets f where f.id = v_fleet_id and f.owning_portal_user_id = current_portal_user_id());
  select fs.role, fs.counter_id into v_role, v_my_counter_id from fleet_staff fs where fs.fleet_id = v_fleet_id and fs.portal_user_id = current_portal_user_id();

  if not (
    v_is_owner
    or current_admin_permission('manage_parties')
    or v_role = 'accountant'
    or p_counter_id = v_my_counter_id
  ) then
    raise exception 'You do not have access to this terminal.' using errcode = 'P0001';
  end if;

  select coalesce(jsonb_agg(row order by row->>'created_at' desc), '[]'::jsonb) into v_result from (
    select jsonb_build_object(
      'id', mb.id, 'ticket_no', mb.ticket_no, 'passenger_name', mb.passenger_name, 'passenger_mobile', mb.passenger_mobile,
      'travel_date', mb.travel_date, 'seats', mb.seats,
      'seat_numbers', (select array_agg(sn.seat_number order by sn.seat_number) from ride_booking_seat_numbers sn where sn.manual_ride_booking_id = mb.id),
      'amount_pkr', mb.total_amount_pkr, 'payment_method', mb.payment_method, 'status', mb.status,
      'booked_by_name', pu.full_name, 'created_at', mb.created_at,
      'origin', vr.origin, 'destination', vr.destination, 'return_leg_of', mb.return_leg_of
    ) as row
    from manual_ride_bookings mb
    join vehicle_routes vr on vr.id = mb.route_id
    left join portal_users pu on pu.id = mb.recorded_by_portal_user_id
    where mb.counter_id = p_counter_id
      and (p_all_time or (mb.created_at >= v_month and mb.created_at < v_month_end))
  ) rows;
  return v_result;
end;
$function$;
