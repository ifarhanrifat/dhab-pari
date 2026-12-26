-- Real design feedback, 2026-12-26: the read-only Terminal Ledger
-- panel (1210, shipped a few hours ago) and this page's own
-- actionable "Find a booking" search (fleet_search_bookings) were
-- two separate lists of the same underlying bookings -- one could
-- act on a row (board/reschedule/cancel/correct/reprint), the other
-- could only display it. User's own words: "these two are
-- duplicating each others". Folds the ledger's whole value --
-- who booked a seat, and browsing a whole month or all-time by
-- CREATED date (when money was collected) rather than one exact
-- travel date, scoped to one counter -- into fleet_search_bookings
-- itself, and drops the now-redundant ledger function entirely.
drop function if exists fleet_terminal_monthly_bookings(uuid, date, boolean);

drop function if exists fleet_search_bookings(uuid, text, date, text, uuid);

create or replace function fleet_search_bookings(
  p_fleet_id uuid, p_query text default null, p_travel_date date default null, p_status text default null, p_route_id uuid default null,
  p_counter_id uuid default null, p_this_month boolean default false
)
returns jsonb
language plpgsql
stable security definer
set search_path to 'public'
as $function$
declare
  v_result jsonb; v_q text := nullif(trim(coalesce(p_query, '')), '');
  -- Computed server-side, not passed in as a client-built date range --
  -- this session's own earlier bug (the UTC-vs-local-date .toISOString()
  -- pattern) is exactly what a client-computed month boundary would
  -- risk repeating. The double "AT TIME ZONE" is deliberate, not a
  -- typo: the first strips now() down to Karachi wall-clock time (as a
  -- naive timestamp), date_trunc takes its calendar month, and the
  -- second AT TIME ZONE re-attaches the Karachi zone to get the real
  -- UTC instant that month actually started -- casting the naive
  -- timestamp straight to timestamptz instead (as 1210, now dropped
  -- above, did) silently assumes the UTC zone and lands 5 hours late.
  v_month_start timestamptz := date_trunc('month', (now() at time zone 'Asia/Karachi')) at time zone 'Asia/Karachi';
  v_month_end timestamptz := (date_trunc('month', (now() at time zone 'Asia/Karachi')) + interval '1 month') at time zone 'Asia/Karachi';
begin
  if not (exists (select 1 from fleets f where f.id = p_fleet_id and f.owning_portal_user_id = current_portal_user_id())
      or exists (select 1 from fleet_staff fs where fs.fleet_id = p_fleet_id and fs.portal_user_id = current_portal_user_id())) then
    raise exception 'You do not manage this fleet.' using errcode = 'P0001';
  end if;

  select coalesce(jsonb_agg(row order by row->>'travel_date' desc), '[]'::jsonb) into v_result from (
    select jsonb_build_object(
      'id', mb.id, 'source', 'manual', 'passenger_name', mb.passenger_name, 'passenger_mobile', mb.passenger_mobile,
      'route_id', mb.route_id, 'origin', vr.origin, 'destination', vr.destination, 'owner_name', v.owner_name,
      'travel_date', mb.travel_date, 'seats', mb.seats, 'amount_pkr', mb.total_amount_pkr,
      'status', mb.status, 'payment_method', mb.payment_method, 'counter_id', mb.counter_id,
      'vehicle_id', v.id, 'is_van_kind', vc.vehicle_kind = 'van', 'total_seats', v.total_seats, 'is_sleeper', v.is_sleeper,
      'seat_numbers', (select array_agg(sn.seat_number order by sn.seat_number) from ride_booking_seat_numbers sn where sn.manual_ride_booking_id = mb.id),
      'ticket_no', mb.ticket_no, 'boarded_at', mb.boarded_at, 'vehicle_number', v.vehicle_number, 'service_code', vr.service_code,
      'emergency_contact_phone', mb.emergency_contact_phone, 'luggage_note', mb.luggage_note,
      'seat_accepted_at', null::timestamptz, 'dropped_off_at', mb.dropped_off_at,
      'board_stop_id', mb.board_stop_id, 'board_stop_label', bs.label, 'alight_stop_id', mb.alight_stop_id, 'alight_stop_label', als.label,
      'discount_pct', mb.discount_pct, 'discount_value', mb.discount_value,
      'cancellation_reason', mb.cancellation_reason, 'refund_pct', mb.refund_pct, 'refund_amount_pkr', mb.refund_amount_pkr, 'cancelled_at', mb.cancelled_at,
      'booked_by_name', rec.full_name, 'created_at', mb.created_at, 'return_leg_of', mb.return_leg_of
    ) as row
    from manual_ride_bookings mb join vehicle_routes vr on vr.id = mb.route_id join vehicles v on v.id = vr.vehicle_id
    left join vehicle_categories vc on vc.id = v.category_id
    left join route_stops bs on bs.id = mb.board_stop_id
    left join route_stops als on als.id = mb.alight_stop_id
    left join portal_users rec on rec.id = mb.recorded_by_portal_user_id
    where v.fleet_id = p_fleet_id
      and (p_travel_date is null or mb.travel_date = p_travel_date)
      and (p_route_id is null or mb.route_id = p_route_id)
      and (p_counter_id is null or mb.counter_id = p_counter_id)
      and (not p_this_month or (mb.created_at >= v_month_start and mb.created_at < v_month_end))
      and (v_q is null or mb.passenger_name ilike '%' || v_q || '%' or mb.passenger_mobile ilike '%' || v_q || '%' or mb.ticket_no ilike '%' || v_q || '%')
      and (
        (p_status is null and mb.status = 'confirmed')
        or p_status = 'all'
        or (p_status = 'confirmed' and mb.status = 'confirmed')
        or (p_status = 'cancelled' and mb.status = 'cancelled')
        or (p_status = 'no_show' and mb.status = 'no_show')
      )

    union all

    select jsonb_build_object(
      'id', rb.id, 'source', 'app', 'passenger_name', pu.full_name, 'passenger_mobile', pu.mobile,
      'route_id', rb.route_id, 'origin', vr.origin, 'destination', vr.destination, 'owner_name', v.owner_name,
      'travel_date', rb.travel_date, 'seats', rb.seats, 'amount_pkr', rb.total_amount_pkr,
      'status', rb.status, 'payment_method', rb.announced_method, 'counter_id', null,
      'vehicle_id', v.id, 'is_van_kind', vc.vehicle_kind = 'van', 'total_seats', v.total_seats, 'is_sleeper', v.is_sleeper,
      'seat_numbers', (select array_agg(sn.seat_number order by sn.seat_number) from ride_booking_seat_numbers sn where sn.ride_booking_id = rb.id),
      'ticket_no', rb.ticket_no, 'boarded_at', rb.boarded_at, 'vehicle_number', v.vehicle_number, 'service_code', vr.service_code,
      'emergency_contact_phone', null, 'luggage_note', rb.luggage_note,
      'seat_accepted_at', rb.seat_accepted_at, 'dropped_off_at', rb.dropped_off_at,
      'board_stop_id', rb.board_stop_id, 'board_stop_label', bs.label, 'alight_stop_id', rb.alight_stop_id, 'alight_stop_label', als.label,
      'discount_pct', null::numeric, 'discount_value', null::numeric,
      'cancellation_reason', rb.cancellation_reason, 'refund_pct', rb.refund_pct, 'refund_amount_pkr', rb.refund_amount_pkr, 'cancelled_at', rb.cancelled_at,
      'booked_by_name', null::text, 'created_at', rb.created_at, 'return_leg_of', null::uuid
    ) as row
    from ride_bookings rb join vehicle_routes vr on vr.id = rb.route_id join vehicles v on v.id = vr.vehicle_id
    left join vehicle_categories vc on vc.id = v.category_id
    join portal_users pu on pu.id = rb.portal_user_id
    left join route_stops bs on bs.id = rb.board_stop_id
    left join route_stops als on als.id = rb.alight_stop_id
    where v.fleet_id = p_fleet_id
      -- app/online bookings aren't tied to a walk-up counter at all
      and p_counter_id is null
      and (p_travel_date is null or rb.travel_date = p_travel_date)
      and (p_route_id is null or rb.route_id = p_route_id)
      and (not p_this_month or (rb.created_at >= v_month_start and rb.created_at < v_month_end))
      and (v_q is null or pu.full_name ilike '%' || v_q || '%' or pu.mobile ilike '%' || v_q || '%' or rb.ticket_no ilike '%' || v_q || '%')
      and (
        (p_status is null and rb.status in ('announced', 'confirmed'))
        or p_status = 'all'
        or (p_status = 'confirmed' and rb.status = 'confirmed')
        or (p_status = 'pending' and rb.status = 'announced')
        or (p_status = 'cancelled' and rb.status in ('cancelled', 'rejected'))
        or (p_status = 'no_show' and rb.status = 'no_show')
      )
  ) rows;
  return v_result;
end;
$function$;
