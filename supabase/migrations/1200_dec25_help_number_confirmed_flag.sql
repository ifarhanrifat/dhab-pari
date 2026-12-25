-- Follow-up to migration 1198's backfill, caught before any rider
-- ever saw it: all 4 real fleets got their OWNER'S OWN personal
-- mobile as their public main help number, so the booking gate
-- wouldn't break anything live. That number was never meant to be
-- public — Rizwan's rule is an owner's personal phone only shows to
-- a rider during their own active booking. The backfill was fine as
-- an internal placeholder; it was never fine to put on a ticket.
--
-- Adds a confirmed flag: true for anything an owner actually typed
-- and saved (add or edit, right now and from here on), false for the
-- 4 backfilled rows. The booking gate itself doesn't change — it
-- only ever checked "does a main help number exist," and the
-- backfilled rows still satisfy that, so none of the 4 fleets'
-- bookings are affected. confirmed is what rider-facing code (built
-- next) must check before ever showing a number.

alter table public.fleet_help_numbers add column confirmed boolean not null default true;

update fleet_help_numbers h set confirmed = false
from fleets f, portal_users pu
where h.fleet_id = f.id and pu.id = f.owning_portal_user_id
  and h.label = 'bookings' and h.phone = pu.mobile and h.is_main;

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
  insert into fleet_help_numbers (fleet_id, label, phone, is_main, confirmed)
  values (p_fleet_id, trim(p_label), trim(p_phone), p_is_main, true) returning id into v_id;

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

  update fleet_help_numbers set label = trim(p_label), phone = trim(p_phone), confirmed = true where id = p_id;
  perform log_fleet_action(v_fleet_id, 'help_number_updated', jsonb_build_object('label', trim(p_label), 'phone', mask_account_number(trim(p_phone))));
  insert into portal_notifications (portal_user_id, event_type, title, body, link)
  values (v_owner_id, 'fleet_help_number_changed', 'ہیلپ نمبر تبدیل ہوا', trim(p_label) || ' کا ہیلپ نمبر تبدیل کیا گیا۔', '/portal/fleet/company-profile');
end;
$function$;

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
    'help_numbers', coalesce((select jsonb_agg(jsonb_build_object('id', h.id, 'label', h.label, 'phone', h.phone, 'is_main', h.is_main, 'confirmed', h.confirmed) order by h.is_main desc, h.created_at)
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

-- Notify each of the 4 real owners now, so they know to fix this
-- before the rider-facing ticket/trip-card wiring goes out.
insert into portal_notifications (portal_user_id, event_type, title, body, link)
select f.owning_portal_user_id, 'fleet_help_number_unconfirmed', 'اپنا ہیلپ نمبر شامل کریں',
  'آپ کے کمپنی پروفائل میں فی الحال آپ کا ذاتی موبائل نمبر عارضی طور پر ہیلپ نمبر کے طور پر درج ہے۔ براہ کرم اپنی کمپنی کا اصل بکنگ/شکایات نمبر شامل کریں — جب تک ایسا نہ ہو، مسافر آپ کا ذاتی نمبر نہیں بلکہ سائٹ کا عمومی نمبر دیکھیں گے۔',
  '/portal/fleet/company-profile'
from fleets f join fleet_help_numbers h on h.fleet_id = f.id
where h.label = 'bookings' and h.is_main and h.confirmed = false;
