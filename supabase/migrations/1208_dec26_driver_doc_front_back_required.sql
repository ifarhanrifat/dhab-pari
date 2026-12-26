-- Real ask, 2026-12-26: driver self-registration (the actual "hiring"
-- moment for a fleet driver, via Invite a Driver -> redeem code -> this
-- same form) only ever asked for one photo each of the owner's CNIC and
-- driving license -- the CNIC label even already said "(front)" with no
-- "(back)" counterpart anywhere. Both sides of both documents are now
-- required at submission, same gate as the existing 2-of-4 check
-- (vehicle_doc_url/driver_photo_url untouched). Old single-image columns
-- are left in place rather than dropped (e.g. 1206's vehicle_photos
-- precedent) -- nothing currently reads them going forward.
alter table vehicle_registration_requests
  add column if not exists owner_id_card_front_url text,
  add column if not exists owner_id_card_back_url text,
  add column if not exists license_front_url text,
  add column if not exists license_back_url text,
  alter column owner_id_card_url drop not null,
  alter column license_url drop not null;

drop function if exists submit_vehicle_registration(character varying, character varying, character varying, text, character varying, character varying, character varying, character varying, integer, text, text, text, text, boolean, boolean, boolean, boolean, boolean, uuid[], uuid, boolean, character varying, integer, boolean, boolean, boolean);

create or replace function submit_vehicle_registration(
  p_owner_name character varying, p_cnic_number character varying, p_father_husband_name character varying, p_address text,
  p_vehicle_type character varying, p_vehicle_number character varying, p_model character varying, p_color character varying, p_total_seats integer,
  p_owner_id_card_front_url text, p_owner_id_card_back_url text, p_license_front_url text, p_license_back_url text,
  p_vehicle_doc_url text, p_driver_photo_url text,
  p_wants_delivers boolean, p_wants_hourly boolean, p_wants_shadi boolean, p_wants_out_of_city boolean, p_wants_night_booking boolean,
  p_wants_service_class_ids uuid[] default '{}'::uuid[], p_category_id uuid default null::uuid, p_has_ac boolean default false,
  p_vehicle_kind character varying default null::character varying, p_engine_cc integer default null::integer,
  p_is_electric boolean default false, p_is_loader boolean default false, p_is_luxury_declared boolean default false
)
returns uuid
language plpgsql security definer
set search_path to 'public'
as $function$
declare
  v_portal_user_id uuid := current_portal_user_id();
  v_tenant_id uuid := coalesce(my_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid);
  v_kind varchar := nullif(trim(coalesce(p_vehicle_kind, '')), '');
  v_request_id uuid;
  v_category_id uuid;
  v_fleet_id uuid;
  v_invite_id uuid;
begin
  if v_portal_user_id is null then raise exception 'Sign in required.' using errcode = 'P0001'; end if;
  if exists (select 1 from vehicles where portal_user_id = v_portal_user_id) then
    raise exception 'A vehicle is already linked to your account.' using errcode = 'P0001';
  end if;
  if exists (select 1 from vehicle_registration_requests where portal_user_id = v_portal_user_id and status = 'pending') then
    raise exception 'You already have a registration under review.' using errcode = 'P0001';
  end if;
  if trim(coalesce(p_owner_name, '')) = '' or trim(coalesce(p_cnic_number, '')) = '' or trim(coalesce(p_address, '')) = '' or trim(coalesce(p_vehicle_type, '')) = '' then
    raise exception 'Owner name, CNIC, address and vehicle type are required.' using errcode = 'P0001';
  end if;
  if p_owner_id_card_front_url is null or p_owner_id_card_back_url is null or p_license_front_url is null or p_license_back_url is null
      or p_vehicle_doc_url is null or p_driver_photo_url is null then
    raise exception 'All documents are required, including both sides of the CNIC and license.' using errcode = 'P0001';
  end if;

  if v_kind is not null and v_kind not in ('car', 'rickshaw', 'bike') then
    raise exception 'Unknown vehicle kind.' using errcode = 'P0001';
  end if;
  if v_kind = 'car' and p_engine_cc is null then
    raise exception 'Engine CC is required for a car.' using errcode = 'P0001';
  end if;
  if p_engine_cc is not null and (p_engine_cc < 50 or p_engine_cc > 10000) then
    raise exception 'Engine CC looks wrong — enter the real engine size in CC.' using errcode = 'P0001';
  end if;

  if v_kind is not null then
    v_category_id := resolve_vehicle_category(v_kind, p_engine_cc, p_has_ac, p_is_electric, p_is_loader, p_is_luxury_declared);
    if v_category_id is null then
      raise exception 'Could not match your vehicle to a category from the details entered — double check the CC and try again.' using errcode = 'P0001';
    end if;
  else
    if p_category_id is null then
      raise exception 'Pick your vehicle type.' using errcode = 'P0001';
    end if;
    select id into v_category_id from vehicle_categories
    where id = p_category_id and tenant_id = v_tenant_id and is_active
      and coalesce(vehicle_kind, '') not in ('car', 'rickshaw', 'bike');
    if v_category_id is null then
      raise exception 'That vehicle type must be registered by its kind and engine CC — pick Car, Rickshaw or Bike and enter the details.' using errcode = 'P0001';
    end if;
  end if;

  select id, fleet_id into v_invite_id, v_fleet_id from fleet_driver_invites
    where redeemed_by_portal_user_id = v_portal_user_id and vehicle_id is null
    order by redeemed_at desc limit 1;

  insert into vehicle_registration_requests (
    portal_user_id, owner_name, cnic_number, father_husband_name, address,
    vehicle_type, vehicle_number, model, color, total_seats,
    owner_id_card_front_url, owner_id_card_back_url, license_front_url, license_back_url, vehicle_doc_url, driver_photo_url,
    wants_delivers, wants_hourly, wants_shadi, wants_out_of_city, wants_night_booking, wants_service_class_ids, category_id, has_ac,
    engine_cc, is_electric, is_loader, is_luxury_declared, fleet_id
  ) values (
    v_portal_user_id, trim(p_owner_name), trim(p_cnic_number), nullif(trim(p_father_husband_name), ''), trim(p_address),
    trim(p_vehicle_type), nullif(trim(p_vehicle_number), ''), nullif(trim(p_model), ''), nullif(trim(p_color), ''), p_total_seats,
    p_owner_id_card_front_url, p_owner_id_card_back_url, p_license_front_url, p_license_back_url, p_vehicle_doc_url, p_driver_photo_url,
    p_wants_delivers, p_wants_hourly, p_wants_shadi, p_wants_out_of_city, p_wants_night_booking, coalesce(p_wants_service_class_ids, '{}'), v_category_id, p_has_ac,
    p_engine_cc, coalesce(p_is_electric, false), coalesce(p_is_loader, false), coalesce(p_is_luxury_declared, false), v_fleet_id
  ) returning id into v_request_id;

  if v_invite_id is not null then
    update fleet_driver_invites set request_id = v_request_id where id = v_invite_id;
  end if;

  return v_request_id;
end;
$function$;

create or replace function admin_vehicle_registration_document_path(p_request_id uuid, p_which character varying)
returns text
language sql stable security definer
set search_path to 'public'
as $function$
  select case p_which
    when 'owner_id_card_front' then owner_id_card_front_url
    when 'owner_id_card_back' then owner_id_card_back_url
    when 'license_front' then license_front_url
    when 'license_back' then license_back_url
    when 'vehicle_doc' then vehicle_doc_url
    when 'driver_photo' then driver_photo_url
    else null
  end
  from vehicle_registration_requests
  where id = p_request_id and tenant_id = my_tenant_id() and current_admin_permission('manage_parties');
$function$;
