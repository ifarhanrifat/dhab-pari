-- Part 2 of the post-Plan-5 work order: each fleet runs its own
-- company, and today a rider's ticket shows only the site's own
-- number (0333-5008575). Builds the company profile the review asked
-- for: a fleet's own name (already on fleets.name/name_ur), logo
-- (already fleets.logo_url), any number of labelled help numbers with
-- one marked main, and its terminals (fleet_counters, built in 4.8)
-- now also carrying an address and their own phone/hours.
--
-- A fleet can't take a real booking until it has at least one main
-- help number (name is already NOT NULL on every fleet, so that half
-- of the gate is already satisfied everywhere). Enforced with a
-- trigger on the booking tables themselves, not inside
-- place_ride_booking / record_manual_booking — both are large,
-- delicate, already-live functions; a trigger is the same guarantee
-- with far less risk of a transcription mistake. Backfilled all 4
-- real fleets with a help number from their own owner's mobile before
-- the gate goes live, so nothing existing breaks.

create table public.fleet_help_numbers (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null references fleets(id),
  label character varying not null,
  phone character varying not null,
  is_main boolean not null default false,
  created_at timestamptz not null default now()
);
alter table public.fleet_help_numbers enable row level security;
create unique index fleet_help_numbers_one_main_per_fleet on fleet_help_numbers (fleet_id) where is_main;

alter table public.fleet_counters
  add column address text,
  add column address_ur text,
  add column phone character varying,
  add column opening_hours character varying;

-- Backfill: every existing fleet gets one main help number from its
-- owner's own mobile, so the booking gate below doesn't break anyone
-- already live.
insert into fleet_help_numbers (fleet_id, label, phone, is_main)
select f.id, 'bookings', pu.mobile, true
from fleets f
join portal_users pu on pu.id = f.owning_portal_user_id
where not exists (select 1 from fleet_help_numbers where fleet_id = f.id);

create or replace function public.fleet_company_profile(p_fleet_id uuid)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare v_result jsonb;
begin
  if not fleet_viewer_is_owner_or_fleet_manager(p_fleet_id) then
    raise exception 'You do not manage this fleet.' using errcode = 'P0001';
  end if;
  select jsonb_build_object(
    'id', f.id, 'name', f.name, 'name_ur', f.name_ur, 'logo_url', f.logo_url,
    'help_numbers', coalesce((select jsonb_agg(jsonb_build_object('id', h.id, 'label', h.label, 'phone', h.phone, 'is_main', h.is_main) order by h.is_main desc, h.created_at)
      from fleet_help_numbers h where h.fleet_id = f.id), '[]'::jsonb),
    'counters', coalesce((select jsonb_agg(jsonb_build_object(
      'id', c.id, 'city', c.city, 'city_ur', c.city_ur, 'name', c.name, 'name_ur', c.name_ur,
      'address', c.address, 'address_ur', c.address_ur, 'phone', c.phone, 'opening_hours', c.opening_hours,
      'lat', c.lat, 'lng', c.lng
    ) order by c.city) from fleet_counters c where c.fleet_id = f.id), '[]'::jsonb),
    'is_owner', exists (select 1 from fleets where id = p_fleet_id and owning_portal_user_id = current_portal_user_id())
  ) into v_result
  from fleets f where f.id = p_fleet_id;
  return v_result;
end;
$function$;

create or replace function public.set_fleet_company_profile(p_fleet_id uuid, p_name character varying, p_name_ur character varying default null::character varying, p_logo_url text default null::text)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_old fleets%rowtype;
begin
  select * into v_old from fleets where id = p_fleet_id and owning_portal_user_id = current_portal_user_id();
  if not found then raise exception 'You do not own this fleet.' using errcode = 'P0001'; end if;
  if trim(coalesce(p_name, '')) = '' then raise exception 'Enter the company name.' using errcode = 'P0001'; end if;

  update fleets set name = trim(p_name), name_ur = nullif(trim(coalesce(p_name_ur, '')), ''), logo_url = nullif(trim(coalesce(p_logo_url, '')), '')
  where id = p_fleet_id;

  perform log_fleet_action(p_fleet_id, 'company_profile_updated', jsonb_build_object(
    'old', jsonb_build_object('name', v_old.name, 'name_ur', v_old.name_ur, 'logo_url', v_old.logo_url),
    'new', jsonb_build_object('name', trim(p_name), 'name_ur', nullif(trim(coalesce(p_name_ur, '')), ''), 'logo_url', nullif(trim(coalesce(p_logo_url, '')), ''))
  ));

  insert into portal_notifications (portal_user_id, event_type, title, body, link)
  values (v_old.owning_portal_user_id, 'fleet_company_profile_changed', 'کمپنی پروفائل تبدیل ہوئی',
    trim(p_name) || ' کی کمپنی پروفائل تبدیل کی گئی۔', '/portal/fleet/company-profile');
end;
$function$;

create or replace function public.add_fleet_help_number(p_fleet_id uuid, p_label character varying, p_phone character varying, p_is_main boolean default false)
 returns uuid
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_id uuid; v_owner_id uuid;
begin
  select owning_portal_user_id into v_owner_id from fleets where id = p_fleet_id and owning_portal_user_id = current_portal_user_id();
  if v_owner_id is null then raise exception 'You do not own this fleet.' using errcode = 'P0001'; end if;
  if trim(coalesce(p_label, '')) = '' then raise exception 'Enter a label for this number.' using errcode = 'P0001'; end if;
  if trim(coalesce(p_phone, '')) = '' then raise exception 'Enter a phone number.' using errcode = 'P0001'; end if;

  if p_is_main then
    update fleet_help_numbers set is_main = false where fleet_id = p_fleet_id and is_main;
  end if;
  insert into fleet_help_numbers (fleet_id, label, phone, is_main)
  values (p_fleet_id, trim(p_label), trim(p_phone), p_is_main) returning id into v_id;

  perform log_fleet_action(p_fleet_id, 'help_number_added', jsonb_build_object('label', trim(p_label), 'phone', mask_account_number(trim(p_phone)), 'is_main', p_is_main));
  insert into portal_notifications (portal_user_id, event_type, title, body, link)
  values (v_owner_id, 'fleet_help_number_changed', 'ہیلپ نمبر شامل کیا گیا', trim(p_label) || ' کے لیے نیا ہیلپ نمبر شامل کیا گیا۔', '/portal/fleet/company-profile');
  return v_id;
end;
$function$;

create or replace function public.update_fleet_help_number(p_id uuid, p_label character varying, p_phone character varying)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_fleet_id uuid; v_owner_id uuid;
begin
  select h.fleet_id, f.owning_portal_user_id into v_fleet_id, v_owner_id
  from fleet_help_numbers h join fleets f on f.id = h.fleet_id
  where h.id = p_id and f.owning_portal_user_id = current_portal_user_id();
  if v_fleet_id is null then raise exception 'You do not own this fleet.' using errcode = 'P0001'; end if;
  if trim(coalesce(p_label, '')) = '' then raise exception 'Enter a label for this number.' using errcode = 'P0001'; end if;
  if trim(coalesce(p_phone, '')) = '' then raise exception 'Enter a phone number.' using errcode = 'P0001'; end if;

  update fleet_help_numbers set label = trim(p_label), phone = trim(p_phone) where id = p_id;
  perform log_fleet_action(v_fleet_id, 'help_number_updated', jsonb_build_object('label', trim(p_label), 'phone', mask_account_number(trim(p_phone))));
  insert into portal_notifications (portal_user_id, event_type, title, body, link)
  values (v_owner_id, 'fleet_help_number_changed', 'ہیلپ نمبر تبدیل ہوا', trim(p_label) || ' کا ہیلپ نمبر تبدیل کیا گیا۔', '/portal/fleet/company-profile');
end;
$function$;

create or replace function public.set_main_fleet_help_number(p_id uuid)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_fleet_id uuid;
begin
  select h.fleet_id into v_fleet_id from fleet_help_numbers h join fleets f on f.id = h.fleet_id
  where h.id = p_id and f.owning_portal_user_id = current_portal_user_id();
  if v_fleet_id is null then raise exception 'You do not own this fleet.' using errcode = 'P0001'; end if;

  update fleet_help_numbers set is_main = false where fleet_id = v_fleet_id and is_main;
  update fleet_help_numbers set is_main = true where id = p_id;
end;
$function$;

create or replace function public.delete_fleet_help_number(p_id uuid)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_fleet_id uuid; v_owner_id uuid;
begin
  select h.fleet_id, f.owning_portal_user_id into v_fleet_id, v_owner_id
  from fleet_help_numbers h join fleets f on f.id = h.fleet_id
  where h.id = p_id and f.owning_portal_user_id = current_portal_user_id();
  if v_fleet_id is null then raise exception 'You do not own this fleet.' using errcode = 'P0001'; end if;

  delete from fleet_help_numbers where id = p_id;
  perform log_fleet_action(v_fleet_id, 'help_number_removed', null);
end;
$function$;

drop function if exists public.create_fleet_counter(uuid, character varying, character varying);
drop function if exists public.create_fleet_counter(uuid, character varying, character varying, numeric, numeric, character varying);
create function public.create_fleet_counter(p_fleet_id uuid, p_city character varying, p_name character varying DEFAULT NULL::character varying, p_lat numeric DEFAULT NULL::numeric, p_lng numeric DEFAULT NULL::numeric, p_cash_office_code character varying DEFAULT NULL::character varying, p_address text default null::text, p_address_ur text default null::text, p_phone character varying default null::character varying, p_opening_hours character varying default null::character varying)
 returns uuid
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_id uuid;
begin
  IF NOT fleet_viewer_is_owner_or_fleet_manager(p_fleet_id) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF trim(coalesce(p_city, '')) = '' THEN RAISE EXCEPTION 'Enter the counter''s city.' USING ERRCODE = 'P0001'; END IF;
  INSERT INTO fleet_counters (fleet_id, city, name, lat, lng, cash_office_code, address, address_ur, phone, opening_hours)
  VALUES (p_fleet_id, trim(p_city), nullif(trim(coalesce(p_name, '')), ''), p_lat, p_lng, nullif(trim(coalesce(p_cash_office_code, '')), ''),
    nullif(trim(coalesce(p_address, '')), ''), nullif(trim(coalesce(p_address_ur, '')), ''), nullif(trim(coalesce(p_phone, '')), ''), nullif(trim(coalesce(p_opening_hours, '')), ''))
  RETURNING id INTO v_id;
  RETURN v_id;
end;
$function$;

drop function if exists public.update_fleet_counter(uuid, character varying, character varying, numeric, numeric, character varying);
create function public.update_fleet_counter(p_counter_id uuid, p_city character varying, p_name character varying DEFAULT NULL::character varying, p_lat numeric DEFAULT NULL::numeric, p_lng numeric DEFAULT NULL::numeric, p_cash_office_code character varying DEFAULT NULL::character varying, p_address text default null::text, p_address_ur text default null::text, p_phone character varying default null::character varying, p_opening_hours character varying default null::character varying)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_fleet_id uuid;
begin
  SELECT c.fleet_id INTO v_fleet_id FROM fleet_counters c WHERE c.id = p_counter_id;
  IF v_fleet_id IS NULL OR NOT fleet_viewer_is_owner_or_fleet_manager(v_fleet_id) THEN
    RAISE EXCEPTION 'You do not manage this fleet.' USING ERRCODE = 'P0001';
  END IF;
  IF trim(coalesce(p_city, '')) = '' THEN RAISE EXCEPTION 'Enter the counter''s city.' USING ERRCODE = 'P0001'; END IF;

  UPDATE fleet_counters SET
    city = trim(p_city), name = nullif(trim(coalesce(p_name, '')), ''),
    lat = p_lat, lng = p_lng, cash_office_code = nullif(trim(coalesce(p_cash_office_code, '')), ''),
    address = nullif(trim(coalesce(p_address, '')), ''), address_ur = nullif(trim(coalesce(p_address_ur, '')), ''),
    phone = nullif(trim(coalesce(p_phone, '')), ''), opening_hours = nullif(trim(coalesce(p_opening_hours, '')), '')
  WHERE id = p_counter_id;
end;
$function$;

create or replace function public.my_fleet_counters(p_fleet_id uuid)
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', c.id, 'city', c.city, 'name', c.name, 'lat', c.lat, 'lng', c.lng, 'cash_office_code', c.cash_office_code,
    'address', c.address, 'address_ur', c.address_ur, 'phone', c.phone, 'opening_hours', c.opening_hours,
    'manager_name', (SELECT pu.full_name FROM fleet_staff fs JOIN portal_users pu ON pu.id = fs.portal_user_id WHERE fs.counter_id = c.id LIMIT 1),
    'today_bookings_count', (
      SELECT COUNT(*) FROM manual_ride_bookings mb WHERE mb.counter_id = c.id AND mb.status = 'confirmed'
        AND mb.travel_date = (now() AT TIME ZONE 'Asia/Karachi')::date
    ),
    'cash_in_hand_pkr', COALESCE(collected.amt, 0) - COALESCE(remitted.amt, 0)
  ) ORDER BY c.city), '[]'::jsonb)
  FROM fleet_counters c
  LEFT JOIN LATERAL (
    SELECT SUM(mb.total_amount_pkr) AS amt FROM manual_ride_bookings mb
    WHERE mb.counter_id = c.id AND mb.payment_method = 'cash' AND mb.status = 'confirmed'
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r.amount_pkr) AS amt FROM fleet_counter_remittances r WHERE r.counter_id = c.id) remitted ON true
  WHERE c.fleet_id = p_fleet_id
    AND (EXISTS (SELECT 1 FROM fleets f WHERE f.id = c.fleet_id AND f.owning_portal_user_id = current_portal_user_id())
      OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = c.fleet_id AND fs.portal_user_id = current_portal_user_id()));
$function$;

create or replace function public.enforce_fleet_company_profile_before_booking()
 returns trigger
 language plpgsql
as $function$
declare v_fleet_id uuid;
begin
  select v.fleet_id into v_fleet_id from vehicle_routes vr join vehicles v on v.id = vr.vehicle_id where vr.id = new.route_id;
  if v_fleet_id is not null and not exists (select 1 from fleet_help_numbers where fleet_id = v_fleet_id and is_main) then
    raise exception 'This operator has not finished setting up their company profile yet — booking is not available.' using errcode = 'P0001';
  end if;
  return new;
end;
$function$;

create trigger trg_enforce_company_profile_ride_bookings
  before insert on ride_bookings for each row execute function enforce_fleet_company_profile_before_booking();
create trigger trg_enforce_company_profile_manual_bookings
  before insert on manual_ride_bookings for each row execute function enforce_fleet_company_profile_before_booking();
