-- F4: shared helpers for gender-aware seating.
--
-- route_seat_genders: seat_number -> gender map for a route/date/
-- direction, merging the two places gender actually lives (app
-- bookings on ride_booking_seat_numbers.gender, manual/counter
-- bookings on manual_ride_booking_passengers.gender). Used client-side
-- to colour the seat map.
--
-- route_seat_adjacency_conflicts: every pair of physically adjacent
-- seat numbers where both sides are a *single* traveller (their whole
-- booking is exactly 1 seat) from *different* bookings and of
-- different genders. "Adjacent" = seat_number differing by exactly 1 --
-- true for every van-kind layout this app renders (SeatPicker.tsx),
-- left/right-of-aisle splits included, since seat numbers are assigned
-- consecutively across a row. Deliberately non-blocking: this is read
-- by callers to *warn*, never to reject a booking.
create or replace function route_seat_genders(p_route_id uuid, p_travel_date date, p_direction character varying default 'outbound')
returns jsonb
language sql stable security definer
set search_path to 'public'
as $function$
  select coalesce(jsonb_object_agg(seat_number, gender), '{}'::jsonb)
  from (
    select sn.seat_number, coalesce(sn.gender, mbp.gender) as gender
    from ride_booking_seat_numbers sn
    left join ride_bookings rb on rb.id = sn.ride_booking_id and rb.status in ('announced', 'confirmed')
    left join manual_ride_bookings mb on mb.id = sn.manual_ride_booking_id and mb.status = 'confirmed'
    left join manual_ride_booking_passengers mbp on mbp.manual_ride_booking_id = sn.manual_ride_booking_id and mbp.seat_number = sn.seat_number
    where sn.route_id = p_route_id and sn.travel_date = p_travel_date and sn.direction = p_direction
      and (rb.id is not null or mb.id is not null)
      and coalesce(sn.gender, mbp.gender) is not null
  ) g;
$function$;

grant execute on function route_seat_genders(uuid, date, character varying) to anon, authenticated;

create or replace function route_seat_adjacency_conflicts(p_route_id uuid, p_travel_date date, p_direction character varying default 'outbound')
returns table (
  seat_number int, gender character varying, booking_kind character varying, booking_id uuid, portal_user_id uuid,
  other_seat_number int, other_gender character varying, other_booking_kind character varying, other_booking_id uuid, other_portal_user_id uuid
)
language sql stable security definer
set search_path to 'public'
as $function$
  with seats as (
    select sn.seat_number,
      coalesce(sn.gender, mbp.gender) as gender,
      case when sn.ride_booking_id is not null then 'app' else 'manual' end::varchar as kind,
      coalesce(sn.ride_booking_id, sn.manual_ride_booking_id) as booking_id,
      rb.portal_user_id,
      coalesce(rb.seats, mb.seats) as party_seats
    from ride_booking_seat_numbers sn
    left join ride_bookings rb on rb.id = sn.ride_booking_id and rb.status in ('announced', 'confirmed')
    left join manual_ride_bookings mb on mb.id = sn.manual_ride_booking_id and mb.status = 'confirmed'
    left join manual_ride_booking_passengers mbp on mbp.manual_ride_booking_id = sn.manual_ride_booking_id and mbp.seat_number = sn.seat_number
    where sn.route_id = p_route_id and sn.travel_date = p_travel_date and sn.direction = p_direction
      and (rb.id is not null or mb.id is not null)
  )
  select a.seat_number, a.gender, a.kind, a.booking_id, a.portal_user_id,
    b.seat_number, b.gender, b.kind, b.booking_id, b.portal_user_id
  from seats a join seats b on b.seat_number = a.seat_number + 1
  where a.gender is not null and b.gender is not null
    and a.party_seats = 1 and b.party_seats = 1
    and a.gender is distinct from b.gender
    and a.booking_id != b.booking_id;
$function$;

grant execute on function route_seat_adjacency_conflicts(uuid, date, character varying) to authenticated, service_role;
