-- Part 2 of the Dec-26 relayed order: bus photos + bus details.
--
-- Audit before building (see fleet_bus_detail/BusDetailView, already live):
-- photo storage (vehicles.photo_urls), amenity display, document
-- expiry tracking (vehicle_documents/set_vehicle_document) and an
-- owner-home expiry-alerts panel all already existed and work end to
-- end -- NOT a single one of them was reachable, though: the only page
-- that renders any of it, /portal/fleet/bus/[vehicleId], had zero
-- incoming links from anywhere in the app (same bug class as the
-- earlier "Add a bus -> Invite Driver" finding), and there was no
-- rider-facing equivalent at all, and no labelled/cover-photo concept
-- (just a flat, unlabelled array -- confirmed empty on every real
-- vehicle, so there's no existing data to preserve). This migration
-- only adds what was actually missing: labelled/ordered photos with a
-- cover pick, three more amenity flags + a seat layout + a freeform
-- features list, and a public-safe RPC for the new rider bus page.
-- vehicles.photo_urls / set_vehicle_photos are superseded by the new
-- table + RPCs below and no longer read from the UI, but are left in
-- place rather than dropped.

alter table vehicles
  add column if not exists has_charging boolean not null default false,
  add column if not exists has_wifi boolean not null default false,
  add column if not exists has_toilet boolean not null default false,
  add column if not exists seat_layout varchar,
  add column if not exists other_features text[] not null default '{}';

create table if not exists vehicle_photos (
  id uuid primary key default gen_random_uuid(),
  vehicle_id uuid not null references vehicles(id) on delete cascade,
  storage_path text not null,
  label varchar not null check (label in ('front', 'side', 'back', 'inside', 'seats', 'other')),
  is_cover boolean not null default false,
  uploaded_by_portal_user_id uuid references portal_users(id),
  created_at timestamptz not null default now(),
  unique (vehicle_id, label)
);
alter table vehicle_photos enable row level security;

-- Read: any logged-in portal user (riders included -- photos are meant
-- to be public, same as the images bucket's own "Public read" policy).
create or replace function vehicle_photos_list(p_vehicle_id uuid)
returns jsonb
language sql stable security definer set search_path to 'public'
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', id, 'label', label, 'url', storage_path, 'is_cover', is_cover
  ) order by array_position(array['front','side','back','inside','seats','other'], label)), '[]'::jsonb)
  from vehicle_photos where vehicle_id = p_vehicle_id;
$$;

-- Write: owner/fleet_manager only, per the relayed spec. One photo per
-- label slot -- a re-upload to a filled slot replaces it.
create or replace function add_vehicle_photo(p_vehicle_id uuid, p_storage_path text, p_label varchar)
returns uuid
language plpgsql security definer set search_path to 'public'
as $$
declare
  v_portal_user_id uuid := current_portal_user_id();
  v_photo_id uuid;
  v_was_cover boolean;
begin
  if v_portal_user_id is null then raise exception 'Sign in first.' using errcode = 'P0001'; end if;
  if not can_administer_vehicle(p_vehicle_id) then raise exception 'You do not manage this vehicle.' using errcode = 'P0001'; end if;
  if p_label not in ('front', 'side', 'back', 'inside', 'seats', 'other') then
    raise exception 'Unknown photo label.' using errcode = 'P0001';
  end if;
  if p_storage_path is null or trim(p_storage_path) = '' then
    raise exception 'Missing photo.' using errcode = 'P0001';
  end if;

  select is_cover into v_was_cover from vehicle_photos where vehicle_id = p_vehicle_id and label = p_label;

  insert into vehicle_photos (vehicle_id, storage_path, label, is_cover, uploaded_by_portal_user_id)
  values (p_vehicle_id, p_storage_path, p_label, coalesce(v_was_cover, not exists (select 1 from vehicle_photos where vehicle_id = p_vehicle_id)), v_portal_user_id)
  on conflict (vehicle_id, label) do update set
    storage_path = excluded.storage_path, uploaded_by_portal_user_id = excluded.uploaded_by_portal_user_id, created_at = now()
  returning id into v_photo_id;

  return v_photo_id;
end;
$$;

create or replace function remove_vehicle_photo(p_photo_id uuid)
returns void
language plpgsql security definer set search_path to 'public'
as $$
declare
  v_vehicle_id uuid;
  v_was_cover boolean;
begin
  select vehicle_id, is_cover into v_vehicle_id, v_was_cover from vehicle_photos where id = p_photo_id;
  if v_vehicle_id is null then raise exception 'Photo not found.' using errcode = 'P0001'; end if;
  if not can_administer_vehicle(v_vehicle_id) then raise exception 'You do not manage this vehicle.' using errcode = 'P0001'; end if;

  delete from vehicle_photos where id = p_photo_id;

  if v_was_cover then
    update vehicle_photos set is_cover = true
    where id = (select id from vehicle_photos where vehicle_id = v_vehicle_id
      order by array_position(array['front','side','back','inside','seats','other'], label) limit 1);
  end if;
end;
$$;

create or replace function set_vehicle_cover_photo(p_photo_id uuid)
returns void
language plpgsql security definer set search_path to 'public'
as $$
declare v_vehicle_id uuid;
begin
  select vehicle_id into v_vehicle_id from vehicle_photos where id = p_photo_id;
  if v_vehicle_id is null then raise exception 'Photo not found.' using errcode = 'P0001'; end if;
  if not can_administer_vehicle(v_vehicle_id) then raise exception 'You do not manage this vehicle.' using errcode = 'P0001'; end if;

  update vehicle_photos set is_cover = (id = p_photo_id) where vehicle_id = v_vehicle_id;
end;
$$;

create or replace function set_vehicle_amenities(
  p_vehicle_id uuid, p_has_ac boolean, p_has_charging boolean, p_has_wifi boolean, p_has_toilet boolean,
  p_is_sleeper boolean, p_seat_layout varchar default null, p_other_features text[] default '{}'
)
returns void
language plpgsql security definer set search_path to 'public'
as $$
begin
  if not can_administer_vehicle(p_vehicle_id) then raise exception 'You do not manage this vehicle.' using errcode = 'P0001'; end if;

  update vehicles set
    has_ac = p_has_ac, has_charging = p_has_charging, has_wifi = p_has_wifi, has_toilet = p_has_toilet,
    is_sleeper = p_is_sleeper, seat_layout = nullif(trim(coalesce(p_seat_layout, '')), ''),
    other_features = coalesce(p_other_features, '{}')
  where id = p_vehicle_id;
end;
$$;

-- Batch cover-photo lookup for trip cards (buses/page.tsx), same
-- array-in/jsonb-out shape as fleet_public_trip_card_info (1205) to
-- avoid an N+1 call per card.
create or replace function vehicle_cover_photos(p_vehicle_ids uuid[])
returns jsonb
language sql stable security definer set search_path to 'public'
as $$
  select coalesce(jsonb_object_agg(vehicle_id, storage_path), '{}'::jsonb)
  from vehicle_photos where vehicle_id = any(p_vehicle_ids) and is_cover = true;
$$;

-- Rider-facing bus profile: public fields only, no documents, no
-- owner_mobile, no financials/trip-history/fuel/repairs.
create or replace function vehicle_public_profile(p_vehicle_id uuid)
returns jsonb
language sql stable security definer set search_path to 'public'
as $$
  select jsonb_build_object(
    'vehicle', (select jsonb_build_object(
      'id', v.id, 'vehicle_number', v.vehicle_number, 'vehicle_type', v.vehicle_type, 'model', v.model, 'color', v.color,
      'total_seats', v.total_seats, 'has_ac', v.has_ac, 'has_charging', v.has_charging, 'has_wifi', v.has_wifi,
      'has_toilet', v.has_toilet, 'is_sleeper', v.is_sleeper, 'is_electric', v.is_electric,
      'seat_layout', v.seat_layout, 'other_features', v.other_features,
      'fleet_name', f.name, 'fleet_name_ur', f.name_ur
    ) from vehicles v left join fleets f on f.id = v.fleet_id where v.id = p_vehicle_id),
    'photos', vehicle_photos_list(p_vehicle_id)
  );
$$;

-- fleet_bus_detail (staff/owner/admin view): drop old signature (adding
-- the new amenity fields is additive on the jsonb output, no param
-- change, so CREATE OR REPLACE alone is fine -- no DROP needed here).
-- Photos now come from vehicle_photos_list instead of the old flat
-- photo_urls array.
create or replace function fleet_bus_detail(p_vehicle_id uuid)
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
      'total_seats', v.total_seats, 'has_ac', v.has_ac, 'has_charging', v.has_charging, 'has_wifi', v.has_wifi,
      'has_toilet', v.has_toilet, 'is_sleeper', v.is_sleeper, 'is_electric', v.is_electric, 'model_year', v.model_year,
      'seat_layout', v.seat_layout, 'other_features', v.other_features,
      'owner_name', v.owner_name, 'owner_mobile', v.owner_mobile,
      'fleet_id', v.fleet_id, 'fleet_name', f.name
    ) from vehicles v join fleets f on f.id = v.fleet_id where v.id = p_vehicle_id),

    'photos', vehicle_photos_list(p_vehicle_id),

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
