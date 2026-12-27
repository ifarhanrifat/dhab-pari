-- G1, Dec 27 fix order: terminal staff can't see riders' app bookings.
--
-- Root cause, found live: migration 1213's S10 fix for "a terminal_staff
-- could pass p_counter_id = NULL and see every passenger fleet-wide" was
-- applied correctly to the manual-booking branch (scoped to
-- mb.counter_id = v_effective_counter_id), but the app-booking branch
-- was given a blunt `and v_role != 'terminal_staff' and p_counter_id is
-- null` instead -- which excludes EVERY app booking for a terminal_staff
-- caller, unconditionally, in both the per-trip list and the phone
-- search (both go through this one RPC). App bookings never carry a
-- counter_id (nothing sold it at a counter), so there was no scoping
-- column to reuse directly; this replaces the blanket exclusion with
-- the same "boards at my stop, or boards at my terminal's city with no
-- specific stop chosen" scoping the frontend already uses to decide
-- which routes a terminal_staff sees at all (fleet/bookings/page.tsx's
-- own route_stops/city filter, 1160-item-0).
create or replace function public.fleet_search_bookings(p_fleet_id uuid, p_query text DEFAULT NULL::text, p_travel_date date DEFAULT NULL::date, p_status text DEFAULT NULL::text, p_route_id uuid DEFAULT NULL::uuid, p_counter_id uuid DEFAULT NULL::uuid, p_this_month boolean DEFAULT false)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
declare
  v_result jsonb; v_q text := nullif(trim(coalesce(p_query, '')), '');
  v_month_start timestamptz := date_trunc('month', (now() at time zone 'Asia/Karachi')) at time zone 'Asia/Karachi';
  v_month_end timestamptz := (date_trunc('month', (now() at time zone 'Asia/Karachi')) + interval '1 month') at time zone 'Asia/Karachi';
  v_role varchar; v_my_counter_id uuid; v_effective_counter_id uuid;
begin
  if not (exists (select 1 from fleets f where f.id = p_fleet_id and f.owning_portal_user_id = current_portal_user_id())
      or exists (select 1 from fleet_staff fs where fs.fleet_id = p_fleet_id and fs.portal_user_id = current_portal_user_id())) then
    raise exception 'You do not manage this fleet.' using errcode = 'P0001';
  end if;

  select fs.role, fs.counter_id into v_role, v_my_counter_id from fleet_staff fs where fs.fleet_id = p_fleet_id and fs.portal_user_id = current_portal_user_id();

  -- S10 fix: terminal_staff can never widen past their own assigned
  -- counter, whatever the client sends.
  if v_role = 'terminal_staff' and v_my_counter_id is not null then
    v_effective_counter_id := v_my_counter_id;
  else
    v_effective_counter_id := p_counter_id;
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
      and (v_effective_counter_id is null or mb.counter_id = v_effective_counter_id)
      and (v_role != 'terminal_staff' or mb.counter_id is not null)
      and (p_travel_date is null or mb.travel_date = p_travel_date)
      and (p_route_id is null or mb.route_id = p_route_id)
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
      -- G1 fix: a counter-scoped caller (terminal_staff, or anyone
      -- drilling into one counter) sees an app booking only if it
      -- boards at that counter's own stop, or has no specific stop
      -- chosen and the counter's city matches the route's origin --
      -- same two conditions the frontend already uses to decide which
      -- routes a terminal_staff sees at all.
      and (
        v_effective_counter_id is null
        or exists (select 1 from route_stops rs where rs.id = rb.board_stop_id and rs.counter_id = v_effective_counter_id)
        or (rb.board_stop_id is null and exists (select 1 from fleet_counters fc where fc.id = v_effective_counter_id and lower(fc.city) = lower(vr.origin)))
      )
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
