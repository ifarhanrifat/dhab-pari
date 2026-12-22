-- Second fix-list, item 4: driver-bus assignment reaches the driver.
--
-- Root cause found live for "QA-922-TEST's bus-management card shows
-- driver 'QA Driver Coaster Three' while its own driver dropdown says
-- 'not assigned'": my_fleet_vehicles() was returning the vehicle's
-- stored vehicles.owner_name column as the display name, but that
-- column is never touched by set_vehicle_primary_driver() (which only
-- ever writes vehicles.portal_user_id) -- so it just freezes at
-- whatever text was there when the vehicle was created or last
-- reassigned, drifting from the actual current assignment the moment
-- it changes. The driver dropdown on the same page reads the live
-- portal_user_id correctly, which is why the two disagreed. Confirmed
-- live: QA-922-TEST's vehicles.owner_name is the frozen "QA Driver
-- Coaster Three" string while its current portal_user_id now points at
-- a different portal_user entirely.
--
-- Separately, and more seriously: found that reassigning a fleet
-- vehicle's driver can silently rename the NEWLY assigned driver's own
-- portal_users.full_name. vehicle_owner_name_to_keeper_trigger fires
-- AFTER UPDATE OF owner_name, portal_user_id -- so a plain
-- "UPDATE vehicles SET portal_user_id = ..." (exactly what
-- set_vehicle_primary_driver does) still fires it, and the trigger body
-- only checks NEW.owner_name, which is whatever stale text was already
-- sitting there, not the new driver's real name. It then overwrites
-- that driver's account-wide display name to match. This pair of
-- triggers was built for a solo/independent vehicle, where owner_name
-- and the keeper's own full_name are meant to mirror each other
-- one-to-one; once a vehicle has a fleet_id, portal_user_id means
-- "whichever driver is assigned this week," and keeping that mirrored
-- against a free-text field is actively harmful. Both directions are
-- now skipped once a vehicle belongs to a fleet.

CREATE OR REPLACE FUNCTION public.my_fleet_vehicles()
RETURNS TABLE(id uuid, owner_name character varying, vehicle_type character varying, vehicle_number character varying, portal_user_id uuid, category_name character varying, vehicle_kind character varying, total_seats integer, is_sleeper boolean, model character varying, model_year integer, has_ac boolean)
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT v.id, pu.full_name AS owner_name, v.vehicle_type, v.vehicle_number, v.portal_user_id,
    vc.name, vc.vehicle_kind, v.total_seats, v.is_sleeper, v.model, v.model_year, v.has_ac
  FROM vehicles v JOIN fleets f ON f.id = v.fleet_id
  LEFT JOIN vehicle_categories vc ON vc.id = v.category_id
  LEFT JOIN portal_users pu ON pu.id = v.portal_user_id
  WHERE v.is_active AND (
    f.owning_portal_user_id = current_portal_user_id()
    OR EXISTS (SELECT 1 FROM fleet_staff fs WHERE fs.fleet_id = f.id AND fs.portal_user_id = current_portal_user_id())
  );
$function$;

CREATE OR REPLACE FUNCTION public.trg_vehicle_owner_name_to_keeper()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  IF NEW.fleet_id IS NOT NULL THEN
    RETURN NEW;
  END IF;
  IF NEW.portal_user_id IS NOT NULL AND NEW.owner_name IS NOT NULL AND trim(NEW.owner_name) <> '' THEN
    UPDATE portal_users SET full_name = NEW.owner_name
     WHERE id = NEW.portal_user_id AND full_name IS DISTINCT FROM NEW.owner_name;
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.trg_keeper_full_name_to_vehicle()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  IF NEW.full_name IS NOT NULL AND trim(NEW.full_name) <> '' THEN
    UPDATE vehicles SET owner_name = NEW.full_name
     WHERE portal_user_id = NEW.id AND owner_name IS DISTINCT FROM NEW.full_name AND fleet_id IS NULL;
  END IF;
  RETURN NEW;
END;
$function$;
