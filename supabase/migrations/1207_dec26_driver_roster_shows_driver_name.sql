-- Real complaint, 2026-12-26: /portal/fleet/drivers ("Driver List") showed
-- vehicles.owner_name under the vehicle number instead of the actual
-- assigned driver's name -- for one QA vehicle that field happened to
-- equal the fleet owner's own display name, reading like the page was
-- mislabeling the owner as the driver. The original 875 spec deliberately
-- chose registration-number-first with owner_name as a secondary
-- identifier; today's explicit instruction reverses that -- the driver's
-- real name should show here instead. fs.portal_user_id is already
-- joined (used for the "View Profile" link), just add the name lookup.
create or replace function fleet_driver_roster(p_fleet_id uuid)
returns jsonb
language plpgsql
stable security definer
set search_path to 'public'
as $function$
declare v_result jsonb;
begin
  if not (exists (select 1 from fleets f where f.id = p_fleet_id and f.owning_portal_user_id = current_portal_user_id())
      or exists (select 1 from fleet_staff fs where fs.fleet_id = p_fleet_id and fs.portal_user_id = current_portal_user_id())) then
    raise exception 'You do not manage this fleet.' using errcode = 'P0001';
  end if;

  select coalesce(jsonb_agg(row order by row->>'vehicle_number'), '[]'::jsonb) into v_result from (
    select jsonb_build_object(
      'vehicle_id', v.id, 'vehicle_number', v.vehicle_number, 'owner_name', v.owner_name, 'owner_mobile', v.owner_mobile, 'vehicle_type', v.vehicle_type,
      'fleet_staff_id', fs.id, 'driver_name', pu.full_name,
      'status', case when active.id is not null then 'on_trip' else 'free' end,
      'active_route', case when active.id is not null then jsonb_build_object('origin', avr.origin, 'destination', avr.destination, 'started_at', active.started_at) else null end,
      'free_at_station', case when active.id is null then coalesce(last_run.city, home.origin) else null end
    ) as row
    from vehicles v
    left join fleet_staff fs on fs.portal_user_id = v.portal_user_id and fs.fleet_id = p_fleet_id
    left join portal_users pu on pu.id = fs.portal_user_id
    left join lateral (
      select rr.id, rr.started_at, rr.route_id from route_runs rr join vehicle_routes vr2 on vr2.id = rr.route_id
      where vr2.vehicle_id = v.id and rr.ended_at is null order by rr.started_at desc limit 1
    ) active on true
    left join vehicle_routes avr on avr.id = active.route_id
    left join lateral (
      select case when rr.direction = 'outbound' then vr3.destination else vr3.origin end as city
      from route_runs rr join vehicle_routes vr3 on vr3.id = rr.route_id
      where vr3.vehicle_id = v.id and rr.ended_at is not null order by rr.ended_at desc limit 1
    ) last_run on true
    left join lateral (
      select origin from vehicle_routes where vehicle_id = v.id and is_active order by created_at limit 1
    ) home on true
    where v.fleet_id = p_fleet_id
  ) rows;
  return v_result;
end;
$function$;
