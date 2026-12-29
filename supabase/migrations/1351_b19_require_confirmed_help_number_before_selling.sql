-- Dec 29 fix order, B19: "the only help number is the owner's
-- personal one marked 'غیر تصدیق شدہ' [unconfirmed] and routes still
-- sell. Block selling until one verified business help number
-- exists."
--
-- enforce_fleet_company_profile_before_booking (migration 1198,
-- true-latest, no later redefinition) already exists as a BEFORE
-- INSERT trigger on ride_bookings and manual_ride_bookings and
-- already means to be exactly this gate -- but its check was
-- "exists(... where fleet_id = v_fleet_id and is_main)", which only
-- requires a main number to EXIST, not to be fleet_help_numbers.
-- confirmed. An owner's personal/backfilled, still-unconfirmed main
-- number (the "غیر تصدیق شدہ" badge company-profile/page.tsx already
-- shows) passed this check every time -- the gate existed and ran on
-- every booking, it was just checking the wrong column. Adding
-- "and confirmed" closes it; no new trigger, no new column needed.
create or replace function public.enforce_fleet_company_profile_before_booking()
 returns trigger
 language plpgsql
as $function$
declare v_fleet_id uuid;
begin
  select v.fleet_id into v_fleet_id from vehicle_routes vr join vehicles v on v.id = vr.vehicle_id where vr.id = new.route_id;
  if v_fleet_id is not null and not exists (select 1 from fleet_help_numbers where fleet_id = v_fleet_id and is_main and confirmed) then
    raise exception 'This operator has not finished setting up their company profile yet — booking is not available.' using errcode = 'P0001';
  end if;
  return new;
end;
$function$;

-- Read-only check, once applied: any fleet whose only main help
-- number is unconfirmed should now fail a test insert into
-- ride_bookings/manual_ride_bookings with the "has not finished
-- setting up" error -- same fleets that used to pass silently.
-- select f.id, f.name, hn.is_main, hn.confirmed from fleets f
--   join fleet_help_numbers hn on hn.fleet_id = f.id and hn.is_main
--   where not hn.confirmed;
