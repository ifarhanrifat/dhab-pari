-- Real bug hit live, 2026-12-26: the booking calendar (route_seats_
-- available_range, used for BOTH the outbound and the return date
-- picker) always checked v_route.days_of_week -- the OUTBOUND
-- schedule -- no matter which leg's calendar was open. A terminal
-- staff member picked a return date the calendar showed green
-- (because that weekday is an outbound day) and record_manual_return_
-- booking correctly rejected it, because that weekday is NOT in
-- return_days_of_week. The calendar and the actual booking rule were
-- checking two different schedules. Adds a p_direction param (default
-- 'outbound', so every existing caller is unaffected) and, for
-- 'return', checks COALESCE(return_days_of_week, days_of_week) --
-- the exact same fallback record_manual_return_booking itself uses.
-- A trailing default parameter does NOT replace the old signature in
-- place -- Postgres treats differing parameter counts as a genuinely
-- different overload, so without this drop both versions coexist and
-- any 3-arg call becomes ambiguous (caught live in this migration's
-- own dry-run).
drop function if exists route_seats_available_range(uuid, date, date);

create or replace function route_seats_available_range(p_route_id uuid, p_start_date date, p_end_date date, p_direction varchar default 'outbound')
returns table(travel_date date, is_running boolean, available integer)
language plpgsql
stable security definer
set search_path to 'public'
as $function$
declare v_route vehicle_routes%rowtype; v_d date; v_todow int; v_running boolean; v_days int[];
begin
  if p_end_date < p_start_date or p_end_date - p_start_date > 60 then
    raise exception 'Date range must be 60 days or less.' using errcode = 'P0001';
  end if;
  select * into v_route from vehicle_routes where id = p_route_id;
  if not found then return; end if;

  v_days := case when p_direction = 'return' then coalesce(v_route.return_days_of_week, v_route.days_of_week) else v_route.days_of_week end;

  v_d := p_start_date;
  while v_d <= p_end_date loop
    v_todow := extract(dow from v_d)::int;
    v_running := case when v_route.one_off_date is not null then v_route.one_off_date = v_d else v_todow = any(v_days) end;
    travel_date := v_d;
    is_running := v_running;
    available := case when v_running then route_seats_available(p_route_id, v_d) else null end;
    return next;
    v_d := v_d + 1;
  end loop;
end;
$function$;
