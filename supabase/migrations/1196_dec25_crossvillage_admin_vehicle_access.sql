-- Part 1(a) of the post-Plan-5 work order: fleet_bus_detail (migration
-- 1182) lets ANY admin with manage_parties, from ANY tenant, open ANY
-- bus's detail page including owner_mobile and driver mobile -- the
-- admin branch never checks the vehicle's own tenant_id. Confirmed
-- live: the same unscoped pattern (can_manage_vehicle(...) OR
-- current_admin_permission('manage_parties'), with no tenant check in
-- that OR) showed up a 3rd+ time (after 1143, 1144) and was swept for
-- here across every function combining the two checks: 9 total.
--
-- Fix: replace the bare manage_parties check with is_admin_of_tenant
-- (<the relevant vehicle's own tenant_id>) -- same helper and pattern
-- already used correctly by vehicle_payment_info and
-- vehicle_contact_info_for_rider. No signature changes, so plain
-- CREATE OR REPLACE throughout.

create or replace function public.fleet_bus_detail(p_vehicle_id uuid)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare
  v_today date := (now() at time zone 'Asia/Karachi')::date;
  v_route_id uuid;
  v_account_id uuid;
  v_tenant_id uuid;
  v_result jsonb;
begin
  select tenant_id into v_tenant_id from vehicles where id = p_vehicle_id;
  if not found then raise exception 'Vehicle not found.' using errcode = 'P0001'; end if;

  if not (can_manage_vehicle(p_vehicle_id) or is_admin_of_tenant(v_tenant_id)) then
    raise exception 'You do not manage this vehicle.' using errcode = 'P0001';
  end if;

  select vr.id into v_route_id from vehicle_routes vr where vr.vehicle_id = p_vehicle_id
  order by vr.is_active desc, vr.created_at desc nulls last limit 1;
  select a.id into v_account_id from accounts a where a.vehicle_id = p_vehicle_id;

  select jsonb_build_object(
    'vehicle', (select jsonb_build_object(
      'id', v.id, 'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type, 'model', v.model, 'color', v.color,
      'total_seats', v.total_seats, 'has_ac', v.has_ac, 'is_sleeper', v.is_sleeper, 'is_electric', v.is_electric,
      'owner_name', v.owner_name, 'owner_mobile', v.owner_mobile, 'photo_urls', v.photo_urls,
      'fleet_id', v.fleet_id, 'fleet_name', f.name
    ) from vehicles v join fleets f on f.id = v.fleet_id where v.id = p_vehicle_id),

    'route', (select jsonb_build_object(
      'id', vr.id, 'origin', vr.origin, 'destination', vr.destination, 'departure_time', vr.departure_time, 'is_active', vr.is_active
    ) from vehicle_routes vr where vr.id = v_route_id),

    'today', (select jsonb_build_object(
      'delay_minutes', delay.delay_minutes, 'not_run', coalesce(delay.not_run, false), 'not_run_reason', delay.not_run_reason,
      'state', case
        when v_route_id is null then 'no_route'
        when last_run.id is null then 'not_started'
        when last_run.direction = 'outbound' and last_run.ended_at is null then 'outbound_in_progress'
        when last_run.direction = 'outbound' and last_run.ended_at is not null then 'waiting_at_destination'
        when last_run.direction = 'return' and last_run.ended_at is null then 'return_in_progress'
        else 'completed_today' end,
      'started_at', last_run.started_at, 'ended_at', last_run.ended_at
    ) from (select 1) one
      left join lateral (
        select id, direction, started_at, ended_at from route_runs where route_id = v_route_id and started_at::date = v_today
        order by started_at desc limit 1
      ) last_run on true
      left join route_day_delays delay on delay.route_id = v_route_id and delay.travel_date = v_today and delay.direction = coalesce(last_run.direction, 'outbound')
    ),

    'live_position', (select jsonb_build_object('lat', rll.lat, 'lng', rll.lng, 'updated_at', rll.updated_at)
      from route_live_locations rll where rll.route_id = v_route_id order by rll.updated_at desc limit 1),

    'driver', (select jsonb_build_object('name', coalesce(eff.driver_name, v.owner_name), 'mobile', coalesce(pu.mobile, v.owner_mobile))
      from vehicles v
      left join lateral effective_route_driver(v_route_id, v_today) eff on v_route_id is not null
      left join portal_users pu on pu.id = eff.portal_user_id
      where v.id = p_vehicle_id),

    'documents', coalesce((select jsonb_agg(jsonb_build_object(
      'document_type', vd.document_type, 'expiry_date', vd.expiry_date, 'file_url', vd.file_url,
      'days_remaining', (vd.expiry_date - v_today),
      'status', case
        when vd.expiry_date < v_today then 'expired'
        when vd.expiry_date <= v_today + 30 then 'expiring_soon'
        else 'valid' end
    ) order by vd.expiry_date) from vehicle_documents vd where vd.vehicle_id = p_vehicle_id), '[]'::jsonb),

    'trip_history', coalesce((select jsonb_agg(jsonb_build_object(
      'direction', r.direction, 'started_at', r.started_at, 'ended_at', r.ended_at
    ) order by r.started_at desc) from (
      select direction, started_at, ended_at from route_runs where route_id = v_route_id order by started_at desc limit 10
    ) r), '[]'::jsonb),

    'fuel_log', coalesce((select jsonb_agg(jsonb_build_object(
      'odometer_km', fl.odometer_km, 'litres', fl.litres, 'rate_pkr', fl.rate_pkr, 'total_pkr', fl.total_pkr, 'created_at', fl.created_at
    ) order by fl.created_at desc) from (
      select * from vehicle_fuel_log where vehicle_id = p_vehicle_id order by created_at desc limit 10
    ) fl), '[]'::jsonb),

    'repairs', coalesce((select jsonb_agg(jsonb_build_object(
      'amount_pkr', e.amount_pkr, 'note', e.note, 'expense_date', e.expense_date
    ) order by e.expense_date desc) from (
      select * from vehicle_expenses where vehicle_id = p_vehicle_id and category = 'maintenance' order by expense_date desc limit 10
    ) e), '[]'::jsonb),

    'income', jsonb_build_object(
      'wallet_balance_pkr', case when v_account_id is null then 0 else seller_account_balance(v_account_id) end,
      'commission_owed_pkr', case when v_account_id is null then 0 else greatest(0, -seller_account_balance(v_account_id)) end
    )
  ) into v_result;

  return v_result;
end;
$function$;

create or replace function public.route_run_detail(p_route_run_id uuid)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare
  v_run route_runs%rowtype; v_route vehicle_routes%rowtype; v_vehicle vehicles%rowtype;
  v_date date; v_result jsonb;
begin
  select * into v_run from route_runs where id = p_route_run_id;
  if not found then raise exception 'Trip not found.' using errcode = 'P0001'; end if;
  select * into v_route from vehicle_routes where id = v_run.route_id;
  select * into v_vehicle from vehicles where id = v_route.vehicle_id;
  if not (can_manage_vehicle(v_vehicle.id) or is_admin_of_tenant(v_vehicle.tenant_id)) then
    raise exception 'Not authorized' using errcode = 'P0001';
  end if;
  v_date := (v_run.started_at at time zone 'Asia/Karachi')::date;

  with passengers as (
    select mb.id, 'manual'::varchar as source, mb.passenger_name, mb.seats, mb.total_amount_pkr as amount, null::timestamptz as boarded_at, null::timestamptz as dropped_off_at
    from manual_ride_bookings mb where mb.route_id = v_run.route_id and mb.travel_date = v_date and mb.status = 'confirmed'
    union all
    select rb.id, 'app'::varchar as source, pu.full_name, rb.seats, rb.total_amount_pkr as amount, rb.boarded_at, rb.dropped_off_at
    from ride_bookings rb join portal_users pu on pu.id = rb.portal_user_id
    where rb.route_id = v_run.route_id and rb.travel_date = v_date and rb.status in ('announced', 'confirmed')
  ),
  luggage as (
    select id, sender_name, receiver_name, fare_pkr, status, loaded_at, delivered_at
    from route_luggage_bookings where route_id = v_run.route_id and travel_date = v_date and status != 'cancelled'
  ),
  driver_timeline as (
    select jsonb_build_object('owner_name', v_vehicle.owner_name, 'reason', 'regular', 'created_at', null) as row
    union all
    select jsonb_build_object('owner_name', sv.owner_name, 'reason', s.reason, 'created_at', s.created_at)
    from route_run_substitutions s join vehicles sv on sv.id = s.substitute_vehicle_id
    where s.route_id = v_run.route_id and s.run_date = v_date and s.status = 'active'
    union all
    select jsonb_build_object('owner_name', pu.full_name, 'reason', 'shift', 'created_at', sh.started_at, 'ended_at', sh.ended_at)
    from route_run_driver_shifts sh join portal_users pu on pu.id = sh.driver_portal_user_id
    where sh.route_run_id = p_route_run_id
  ),
  expenses as (
    select id, category, amount_pkr, note, station_name, lat, lng, expense_date
    from vehicle_expenses where route_run_id = p_route_run_id
  )
  select jsonb_build_object(
    'route_run_id', p_route_run_id, 'route_id', v_run.route_id, 'origin', v_route.origin, 'destination', v_route.destination,
    'owner_name', v_vehicle.owner_name, 'vehicle_type', v_vehicle.vehicle_type, 'direction', v_run.direction,
    'started_at', v_run.started_at, 'ended_at', v_run.ended_at, 'travel_date', v_date,
    'planned_path', v_route.route_path,
    'actual_path', (select coalesce(jsonb_agg(jsonb_build_object('lat', lat, 'lng', lng) order by recorded_at), '[]'::jsonb) from route_run_path_points where route_run_id = p_route_run_id),
    'passengers', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'source', source, 'passenger_name', passenger_name, 'seats', seats, 'amount', amount, 'boarded_at', boarded_at, 'dropped_off_at', dropped_off_at)), '[]'::jsonb) from passengers),
    'luggage', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'sender_name', sender_name, 'receiver_name', receiver_name, 'fare_pkr', fare_pkr, 'status', status, 'loaded_at', loaded_at, 'delivered_at', delivered_at)), '[]'::jsonb) from luggage),
    'driver_timeline', (select coalesce(jsonb_agg(row), '[]'::jsonb) from driver_timeline),
    'expenses', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'category', category, 'amount_pkr', amount_pkr, 'note', note, 'station_name', station_name, 'lat', lat, 'lng', lng, 'expense_date', expense_date)), '[]'::jsonb) from expenses),
    'total_passengers', (select coalesce(sum(seats), 0) from passengers),
    'total_luggage_count', (select count(*) from luggage),
    'earnings_pkr', (select coalesce(sum(amount), 0) from passengers) + (select coalesce(sum(fare_pkr), 0) from luggage),
    'expenses_pkr', (select coalesce(sum(amount_pkr), 0) from expenses)
  ) into v_result;

  return v_result;
end;
$function$;

create or replace function public.route_run_correction_options(p_route_run_id uuid)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare v_route vehicle_routes%rowtype; v_fleet_id uuid; v_tenant_id uuid; v_result jsonb;
begin
  select vr.* into v_route from route_runs rr join vehicle_routes vr on vr.id = rr.route_id where rr.id = p_route_run_id;
  if not found then raise exception 'Trip not found.' using errcode = 'P0001'; end if;
  select fleet_id, tenant_id into v_fleet_id, v_tenant_id from vehicles where id = v_route.vehicle_id;
  if not (can_administer_vehicle(v_route.vehicle_id) or is_admin_of_tenant(v_tenant_id)) then
    raise exception 'Only a fleet manager, the owner or an admin can correct a trip.' using errcode = 'P0001';
  end if;

  select jsonb_build_object(
    'vehicles', (
      select coalesce(jsonb_agg(jsonb_build_object('id', v.id, 'owner_name', v.owner_name, 'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type) order by v.owner_name), '[]'::jsonb)
      from vehicles v where v.fleet_id = v_fleet_id and v.is_active
    ),
    'drivers', (
      select coalesce(jsonb_agg(jsonb_build_object('portal_user_id', fs.portal_user_id, 'full_name', pu.full_name, 'role', fs.role) order by pu.full_name), '[]'::jsonb)
      from fleet_staff fs join portal_users pu on pu.id = fs.portal_user_id where fs.fleet_id = v_fleet_id
    )
  ) into v_result;
  return v_result;
end;
$function$;

create or replace function public.vehicle_equipment_bookings(p_vehicle_id uuid)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare v_tenant_id uuid; v_result jsonb;
begin
  select tenant_id into v_tenant_id from vehicles where id = p_vehicle_id;
  if not found then raise exception 'Vehicle not found.' using errcode = 'P0001'; end if;
  if not (is_admin_of_tenant(v_tenant_id) or can_manage_vehicle(p_vehicle_id)) then
    raise exception 'You do not manage this vehicle.' using errcode = 'P0001';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', b.id, 'kind', b.kind, 'service_key', b.service_key, 'site_address', b.site_address, 'site_lat', b.site_lat, 'site_lng', b.site_lng, 'material', b.material,
    'requested_hours', b.requested_hours, 'status', b.status, 'decline_reason', b.decline_reason, 'rate_pkr', b.rate_pkr, 'mobilization_fee_pkr', b.mobilization_fee_pkr,
    'actual_hours', b.actual_hours, 'total_amount_pkr', b.total_amount_pkr, 'status_confirmed', b.status_confirmed,
    'notes', b.notes, 'payment_method', b.payment_method,
    'pickup_address', b.pickup_address, 'pickup_lat', b.pickup_lat, 'pickup_lng', b.pickup_lng, 'trip_count', b.trip_count,
    'scheduled_date', b.scheduled_date, 'scheduled_time', b.scheduled_time,
    'requested_at', b.requested_at, 'started_at', b.started_at, 'ended_at', b.ended_at,
    'customer_portal_user_id', pu.id, 'customer_name', pu.full_name, 'customer_mobile', pu.mobile
  ) order by b.requested_at desc), '[]'::jsonb) into v_result
  from equipment_bookings b join portal_users pu on pu.id = b.portal_user_id
  where b.vehicle_id = p_vehicle_id;
  return v_result;
end;
$function$;

create or replace function public.complete_equipment_job(p_booking_id uuid)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare b equipment_bookings%rowtype; v vehicles%rowtype; v_hours decimal; v_total decimal;
begin
  select * into b from equipment_bookings where id = p_booking_id for update;
  if not found then raise exception 'Booking not found.' using errcode = 'P0001'; end if;
  select * into v from vehicles where id = b.vehicle_id;
  if not (is_admin_of_tenant(v.tenant_id) or can_manage_vehicle(v.id)) then
    raise exception 'You do not manage this vehicle.' using errcode = 'P0001';
  end if;
  if b.status <> 'in_progress' then raise exception 'This job is not in progress.' using errcode = 'P0001'; end if;

  v_hours := greatest(coalesce(b.requested_hours, 0), 1);
  v_total := case when b.kind = 'loader' then b.rate_pkr * greatest(coalesce(b.trip_count, 1), 1) else b.rate_pkr * v_hours + coalesce(b.mobilization_fee_pkr, 0) end;

  update equipment_bookings set status = 'completed', ended_at = now(), actual_hours = v_hours, total_amount_pkr = v_total where id = p_booking_id;
  perform close_booking_thread('equipment_booking', p_booking_id, 'agreed');

  return jsonb_build_object('total_amount_pkr', v_total);
end;
$function$;

create or replace function public.start_equipment_job(p_booking_id uuid, p_pin character varying)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare b equipment_bookings%rowtype; v vehicles%rowtype;
begin
  select * into b from equipment_bookings where id = p_booking_id for update;
  if not found then raise exception 'Booking not found.' using errcode = 'P0001'; end if;
  select * into v from vehicles where id = b.vehicle_id;
  if not (is_admin_of_tenant(v.tenant_id) or can_manage_vehicle(v.id)) then
    raise exception 'You do not manage this vehicle.' using errcode = 'P0001';
  end if;
  if b.status <> 'accepted' then raise exception 'This booking is not ready to start.' using errcode = 'P0001'; end if;
  if exists (select 1 from equipment_bookings other where other.vehicle_id = b.vehicle_id and other.id <> b.id and other.status = 'in_progress') then
    raise exception 'This vehicle is already on another job — complete that one first.' using errcode = 'P0001';
  end if;
  if b.pin is not null and trim(coalesce(p_pin, '')) <> b.pin then
    raise exception 'Incorrect PIN — ask the customer for the 4-digit code shown in their app.' using errcode = 'P0001';
  end if;
  update equipment_bookings set status = 'in_progress', started_at = now() where id = p_booking_id;
end;
$function$;

create or replace function public.respond_equipment_booking(p_booking_id uuid, p_accept boolean, p_reason text default null::text)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare b equipment_bookings%rowtype; v vehicles%rowtype;
begin
  select * into b from equipment_bookings where id = p_booking_id for update;
  if not found then raise exception 'Booking not found.' using errcode = 'P0001'; end if;
  select * into v from vehicles where id = b.vehicle_id;
  if not (is_admin_of_tenant(v.tenant_id) or can_manage_vehicle(v.id)) then
    raise exception 'You do not manage this vehicle.' using errcode = 'P0001';
  end if;
  if b.status <> 'requested' then raise exception 'This booking has already been responded to.' using errcode = 'P0001'; end if;

  update equipment_bookings set status = case when p_accept then 'accepted' else 'declined' end, responded_at = now(),
    decline_reason = case when p_accept then null else p_reason end
  where id = p_booking_id;
  if not p_accept then perform close_booking_thread('equipment_booking', p_booking_id, 'declined'); end if;

  insert into portal_notifications (portal_user_id, event_type, title, body, link)
  values (b.portal_user_id, case when p_accept then 'equipment_booking_accepted' else 'equipment_booking_declined' end,
    case when p_accept then 'Booking accepted' else 'Booking declined' end,
    case when p_accept then v.owner_name || ' accepted your job.'
      else 'This vehicle is not available for your job.' || coalesce(' — ' || p_reason, '') end,
    '/portal/marketplace');
end;
$function$;

create or replace function public.report_equipment_delay(p_booking_id uuid, p_new_eta_date date, p_new_eta_time time without time zone default null::time without time zone, p_reason_text text default null::text)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare b equipment_bookings%rowtype; v vehicles%rowtype; v_thread_id uuid;
begin
  if p_reason_text is null or trim(p_reason_text) = '' then raise exception 'Explain the delay for the customer.' using errcode = 'P0001'; end if;
  if p_new_eta_date is null then raise exception 'Give a new date.' using errcode = 'P0001'; end if;

  select * into b from equipment_bookings where id = p_booking_id for update;
  if not found then raise exception 'Booking not found.' using errcode = 'P0001'; end if;
  if b.status not in ('accepted', 'in_progress') then raise exception 'This booking is not active.' using errcode = 'P0001'; end if;
  select * into v from vehicles where id = b.vehicle_id;
  if not (is_admin_of_tenant(v.tenant_id) or can_manage_vehicle(v.id)) then
    raise exception 'You do not manage this vehicle.' using errcode = 'P0001';
  end if;

  update equipment_bookings set scheduled_date = p_new_eta_date, scheduled_time = p_new_eta_time where id = p_booking_id;

  v_thread_id := booking_thread_id('equipment_booking', p_booking_id);
  if v_thread_id is not null then
    insert into negotiation_messages (thread_id, sender_role, kind, body)
    values (v_thread_id, 'driver', 'system', 'Running late: ' || trim(p_reason_text) || '. New estimate: ' || to_char(p_new_eta_date, 'DD Mon YYYY')
      || coalesce(' ' || to_char(p_new_eta_time, 'HH12:MI AM'), '') || '.');
  end if;

  insert into portal_notifications (portal_user_id, event_type, title, body, link)
  values (b.portal_user_id, 'equipment_booking_delayed', 'Your machine is running late',
    trim(p_reason_text) || ' — new estimate ' || to_char(p_new_eta_date, 'DD Mon YYYY') || coalesce(' ' || to_char(p_new_eta_time, 'HH12:MI AM'), '') || '.', '/portal/marketplace');
end;
$function$;

create or replace function public.reassign_equipment_booking(p_booking_id uuid, p_new_vehicle_id uuid, p_reason text default null::text)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare b equipment_bookings%rowtype; v_old vehicles%rowtype; v_new vehicles%rowtype; v_thread_id uuid;
begin
  select * into b from equipment_bookings where id = p_booking_id for update;
  if not found then raise exception 'Booking not found.' using errcode = 'P0001'; end if;
  if b.status not in ('requested', 'accepted') then
    raise exception 'This booking can no longer be reassigned.' using errcode = 'P0001';
  end if;
  select * into v_old from vehicles where id = b.vehicle_id;
  select * into v_new from vehicles where id = p_new_vehicle_id and is_active;
  if not found then raise exception 'That machine is not available.' using errcode = 'P0001'; end if;
  if not (is_admin_of_tenant(v_old.tenant_id) or (can_manage_vehicle(v_old.id) and can_manage_vehicle(v_new.id))) then
    raise exception 'You do not manage both machines.' using errcode = 'P0001';
  end if;
  if (b.kind = 'machinery' and not v_new.offers_machinery) or (b.kind = 'tractor' and not v_new.offers_tractor) or (b.kind = 'loader' and not v_new.offers_loader) then
    raise exception 'That machine does not offer % hire.', b.kind using errcode = 'P0001';
  end if;
  if p_new_vehicle_id = b.vehicle_id then raise exception 'That is already the assigned machine.' using errcode = 'P0001'; end if;

  update equipment_bookings set vehicle_id = p_new_vehicle_id where id = p_booking_id;

  v_thread_id := booking_thread_id('equipment_booking', p_booking_id);
  if v_thread_id is not null then
    update negotiation_threads set vehicle_id = p_new_vehicle_id where id = v_thread_id;
    insert into negotiation_messages (thread_id, sender_role, kind, body)
    values (v_thread_id, 'driver', 'system', 'This job has been reassigned to a different machine' || coalesce(' — ' || trim(p_reason), '') || '.');
  end if;

  insert into portal_notifications (portal_user_id, event_type, title, body, link)
  values (b.portal_user_id, 'equipment_booking_reassigned', 'Your booking was reassigned',
    'Your ' || b.kind || ' job has been assigned to a different available machine.' || coalesce(' ' || trim(p_reason), ''), '/portal/marketplace');
end;
$function$;
