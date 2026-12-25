-- Plan 5, item 5.6: "Admin bookings in Urdu, with paging" (AD8).
-- Review: "Statuses and payment methods show as raw codes (cancelled,
-- no_show, pay_at_boarding), many rows have no name, and about 100
-- rows load at once."
--
-- The raw-code part was already fixed in an earlier pass (2.1,
-- bookingStatusKey/paymentMethodKey in trip-history/page.tsx) -- this
-- migration covers the other two:
--
-- "Many rows have no name": confirmed live, 50 of 51 ride_bookings
-- rows (app bookings) have a blank passenger_name -- the app booking
-- flow never wrote it, since the rider's name already lives on their
-- portal_users row. manual_ride_bookings (counter bookings, always
-- typed in by staff at booking time) never has this problem. Fixed by
-- falling back to the rider's own portal_users.full_name when
-- passenger_name is blank, instead of a data backfill -- this also
-- covers every future app booking without touching place_ride_booking.
--
-- "About 100 rows load at once": the function had a flat LIMIT 200
-- with no way for the page to ask for more or know there was more.
-- Added real p_limit/p_offset and a total_count alongside the rows,
-- so admin can page through the real result instead of only ever
-- seeing the newest 200.

drop function if exists public.admin_search_bookings(text, date, character varying);

create or replace function public.admin_search_bookings(
  p_query text default null::text,
  p_date date default null::date,
  p_status character varying default null::character varying,
  p_limit integer default 50,
  p_offset integer default 0
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_tenant_id uuid;
  v_q text := nullif(trim(p_query), '');
begin
  if not current_admin_permission('manage_parties') then
    raise exception 'You do not have permission to view this.' using errcode = 'P0001';
  end if;
  select tenant_id into v_tenant_id from admin_users where id = current_admin_user_id();

  return jsonb_build_object(
    'rows', coalesce((
      select jsonb_agg(row_to_json(x) order by x.travel_date desc, x.created_at desc)
      from (
        select all_rows.* from (
          select b.id, 'app'::text as source, b.ticket_no,
            coalesce(nullif(b.passenger_name, ''), pu.full_name) as passenger_name,
            b.passenger_mobile,
            b.status, b.travel_date, b.created_at, b.seats, b.total_amount_pkr, b.announced_method as payment_method,
            r.origin, r.destination, v.owner_name
          from ride_bookings b
            join vehicle_routes r on r.id = b.route_id
            join vehicles v on v.id = r.vehicle_id
            left join portal_users pu on pu.id = b.portal_user_id
          where b.tenant_id = v_tenant_id and (p_date is null or b.travel_date = p_date) and (p_status is null or b.status = p_status)
            and (v_q is null or b.ticket_no ilike '%'||v_q||'%' or b.passenger_name ilike '%'||v_q||'%' or b.passenger_mobile ilike '%'||v_q||'%' or pu.full_name ilike '%'||v_q||'%')
          union all
          select b.id, 'counter'::text as source, b.ticket_no, b.passenger_name, b.passenger_mobile,
            b.status, b.travel_date, b.created_at, b.seats, b.total_amount_pkr, b.payment_method,
            r.origin, r.destination, v.owner_name
          from manual_ride_bookings b
            join vehicle_routes r on r.id = b.route_id
            join vehicles v on v.id = r.vehicle_id
          where v.tenant_id = v_tenant_id and (p_date is null or b.travel_date = p_date) and (p_status is null or b.status = p_status)
            and (v_q is null or b.ticket_no ilike '%'||v_q||'%' or b.passenger_name ilike '%'||v_q||'%' or b.passenger_mobile ilike '%'||v_q||'%')
        ) all_rows
        order by all_rows.travel_date desc, all_rows.created_at desc
        limit p_limit offset p_offset
      ) x
    ), '[]'::jsonb),
    'total_count', (
      select count(*)
      from (
        select b.id
        from ride_bookings b
          join vehicle_routes r on r.id = b.route_id
          join vehicles v on v.id = r.vehicle_id
          left join portal_users pu on pu.id = b.portal_user_id
        where b.tenant_id = v_tenant_id and (p_date is null or b.travel_date = p_date) and (p_status is null or b.status = p_status)
          and (v_q is null or b.ticket_no ilike '%'||v_q||'%' or b.passenger_name ilike '%'||v_q||'%' or b.passenger_mobile ilike '%'||v_q||'%' or pu.full_name ilike '%'||v_q||'%')
        union all
        select b.id
        from manual_ride_bookings b
          join vehicle_routes r on r.id = b.route_id
          join vehicles v on v.id = r.vehicle_id
        where v.tenant_id = v_tenant_id and (p_date is null or b.travel_date = p_date) and (p_status is null or b.status = p_status)
          and (v_q is null or b.ticket_no ilike '%'||v_q||'%' or b.passenger_name ilike '%'||v_q||'%' or b.passenger_mobile ilike '%'||v_q||'%')
      ) all_rows
    )
  );
end;
$function$;
