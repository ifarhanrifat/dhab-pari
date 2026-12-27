-- Corrective follow-up to 1213, found by its own new role tests before
-- any app code shipped:
--
-- 1) fleet_payment_info and fleet_vehicle_cash_positions gate entry with
--    `IF NOT (... OR v_role = 'accountant' OR ...)`. When the caller has
--    no fleet_staff row at all on this fleet, v_role is NULL, and
--    `false OR NULL OR false` evaluates to NULL in SQL's three-valued
--    logic -- PL/pgSQL's IF treats a NULL condition as false and skips
--    the RAISE EXCEPTION, so the check silently passes. This predates
--    1213 (same pattern was already in both functions) but 1213's own
--    new test for fleet_payment_info is what surfaced it live: it let
--    ANY authenticated caller with zero relationship to a fleet read its
--    bank/wallet numbers, not just the village-admin case S6 named.
-- 2) The column-level REVOKE UPDATE from 1213 (S2) turned out not to
--    stick: fleets' authenticated grants were table-level, and a
--    column-level REVOKE has no effect on a privilege already granted
--    at the table level (confirmed live -- the owner's raw UPDATE of
--    jazzcash_number still succeeded after 1213). Replaced with a
--    BEFORE UPDATE trigger that rejects any change to the sensitive
--    columns unless it's running inside set_fleet_payment_info, which
--    now flags that with a transaction-local setting.

create or replace function public.fleet_payment_info(p_fleet_id uuid)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE v_role varchar; v_result jsonb;
BEGIN
  SELECT fs.role INTO v_role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
  IF NOT (
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
    OR COALESCE(v_role = 'accountant', false)
    OR is_admin_of_fleet_village(p_fleet_id)
  ) THEN
    RAISE EXCEPTION 'You do not have payment-details access on this fleet.' USING ERRCODE = 'P0001';
  END IF;
  SELECT jsonb_build_object(
    'name', f.name, 'logo_url', f.logo_url, 'bank_account_title', f.bank_account_title, 'bank_name', f.bank_name,
    'bank_account_number', f.bank_account_number, 'easypaisa_number', f.easypaisa_number, 'easypaisa_account_title', f.easypaisa_account_title,
    'jazzcash_number', f.jazzcash_number, 'jazzcash_account_title', f.jazzcash_account_title
  ) INTO v_result FROM fleets f WHERE f.id = p_fleet_id;
  RETURN v_result;
END;
$function$;

create or replace function public.fleet_vehicle_cash_positions(p_fleet_id uuid)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
DECLARE v_result jsonb; v_role varchar;
BEGIN
  SELECT fs.role INTO v_role FROM fleet_staff fs WHERE fs.fleet_id = p_fleet_id AND fs.portal_user_id = current_portal_user_id();
  IF NOT (
    EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id())
    OR COALESCE(v_role = 'accountant', false)
    OR is_admin_of_fleet_village(p_fleet_id)
  ) THEN
    RAISE EXCEPTION 'You do not have cash access on this fleet.' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'vehicle_id', v.id, 'owner_name', v.owner_name, 'vehicle_type', v.vehicle_type, 'vehicle_number', v.vehicle_number,
    'total_collected_pkr', COALESCE(collected.amt, 0), 'total_remitted_pkr', COALESCE(remitted.amt, 0),
    'cash_in_hand_pkr', COALESCE(collected.amt, 0) - COALESCE(remitted.amt, 0)
  ) ORDER BY v.owner_name), '[]'::jsonb) INTO v_result
  FROM vehicles v
  LEFT JOIN LATERAL (
    SELECT
      COALESCE((SELECT SUM(rb.total_amount_pkr) FROM ride_bookings rb JOIN vehicle_routes vr ON vr.id = rb.route_id
        WHERE vr.vehicle_id = v.id AND rb.announced_method = 'cash' AND rb.status = 'confirmed'), 0)
      + COALESCE((SELECT SUM(CASE
          WHEN mb.status = 'confirmed' OR mb.status = 'no_show' THEN mb.total_amount_pkr
          WHEN mb.status = 'cancelled' THEN mb.total_amount_pkr - COALESCE(mb.refund_amount_pkr, mb.total_amount_pkr)
          ELSE 0
        END) FROM manual_ride_bookings mb JOIN vehicle_routes vr ON vr.id = mb.route_id
        WHERE vr.vehicle_id = v.id AND mb.payment_method = 'cash' AND mb.status IN ('confirmed', 'no_show', 'cancelled') AND mb.counter_id IS NULL), 0)
    AS amt
  ) collected ON true
  LEFT JOIN LATERAL (SELECT SUM(r.amount_pkr) AS amt FROM vehicle_cash_remittances r WHERE r.vehicle_id = v.id) remitted ON true
  WHERE v.fleet_id = p_fleet_id AND v.is_active;
  RETURN v_result;
END;
$function$;

create or replace function public.set_fleet_payment_info(p_fleet_id uuid, p_bank_account_title character varying DEFAULT NULL::character varying, p_bank_name character varying DEFAULT NULL::character varying, p_bank_account_number character varying DEFAULT NULL::character varying, p_easypaisa_number character varying DEFAULT NULL::character varying, p_easypaisa_account_title character varying DEFAULT NULL::character varying, p_logo_url text DEFAULT NULL::text, p_jazzcash_number character varying DEFAULT NULL::character varying, p_jazzcash_account_title character varying DEFAULT NULL::character varying)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
declare v_old fleets%rowtype;
begin
  SELECT * INTO v_old FROM fleets WHERE id = p_fleet_id AND owning_portal_user_id = current_portal_user_id();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001';
  END IF;

  PERFORM set_config('app.allow_fleet_payment_write', 'true', true);
  UPDATE fleets SET
    bank_account_title = nullif(trim(coalesce(p_bank_account_title, '')), ''),
    bank_name = nullif(trim(coalesce(p_bank_name, '')), ''),
    bank_account_number = nullif(trim(coalesce(p_bank_account_number, '')), ''),
    easypaisa_number = nullif(trim(coalesce(p_easypaisa_number, '')), ''),
    easypaisa_account_title = nullif(trim(coalesce(p_easypaisa_account_title, '')), ''),
    logo_url = nullif(trim(coalesce(p_logo_url, '')), ''),
    jazzcash_number = nullif(trim(coalesce(p_jazzcash_number, '')), ''),
    jazzcash_account_title = nullif(trim(coalesce(p_jazzcash_account_title, '')), '')
  WHERE id = p_fleet_id;

  PERFORM log_fleet_action(p_fleet_id, 'payment_info_updated', jsonb_build_object(
    'old', jsonb_build_object(
      'bank_account_title', v_old.bank_account_title, 'bank_name', v_old.bank_name,
      'bank_account_number', mask_account_number(v_old.bank_account_number), 'easypaisa_number', mask_account_number(v_old.easypaisa_number),
      'easypaisa_account_title', v_old.easypaisa_account_title,
      'jazzcash_number', mask_account_number(v_old.jazzcash_number), 'jazzcash_account_title', v_old.jazzcash_account_title
    ),
    'new', jsonb_build_object(
      'bank_account_title', nullif(trim(coalesce(p_bank_account_title, '')), ''), 'bank_name', nullif(trim(coalesce(p_bank_name, '')), ''),
      'bank_account_number', mask_account_number(p_bank_account_number), 'easypaisa_number', mask_account_number(p_easypaisa_number),
      'easypaisa_account_title', nullif(trim(coalesce(p_easypaisa_account_title, '')), ''),
      'jazzcash_number', mask_account_number(p_jazzcash_number), 'jazzcash_account_title', nullif(trim(coalesce(p_jazzcash_account_title, '')), '')
    )
  ));

  INSERT INTO portal_notifications (portal_user_id, event_type, title, body, link)
  VALUES (v_old.owning_portal_user_id, 'fleet_payment_info_changed', 'ادائیگی کی تفصیلات تبدیل ہوئیں',
    v_old.name || ' کے لیے بینک/ایزی پیسہ/جاز کیش تفصیلات تبدیل کی گئیں۔ اگر یہ آپ نے نہیں کیا تو فوری رابطہ کریں۔', '/portal/fleet/settings');
end;
$function$;

-- S2 fix-forward: column-level REVOKE didn't stick against fleets'
-- table-level grants, so enforce the lock with a trigger instead --
-- immune to how the column privilege was originally granted.
grant update (bank_account_title, bank_name, bank_account_number, easypaisa_number, easypaisa_account_title, jazzcash_number, jazzcash_account_title, owning_portal_user_id) on fleets to authenticated;

create or replace function public.block_direct_fleet_payment_write()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
BEGIN
  IF current_setting('app.allow_fleet_payment_write', true) = 'true' THEN
    RETURN NEW;
  END IF;
  IF NEW.bank_account_title IS DISTINCT FROM OLD.bank_account_title
     OR NEW.bank_name IS DISTINCT FROM OLD.bank_name
     OR NEW.bank_account_number IS DISTINCT FROM OLD.bank_account_number
     OR NEW.easypaisa_number IS DISTINCT FROM OLD.easypaisa_number
     OR NEW.easypaisa_account_title IS DISTINCT FROM OLD.easypaisa_account_title
     OR NEW.jazzcash_number IS DISTINCT FROM OLD.jazzcash_number
     OR NEW.jazzcash_account_title IS DISTINCT FROM OLD.jazzcash_account_title
     OR NEW.owning_portal_user_id IS DISTINCT FROM OLD.owning_portal_user_id
  THEN
    RAISE EXCEPTION 'Payment details and ownership change only through set_fleet_payment_info / the owner-transfer flow.' USING ERRCODE = 'P0001';
  END IF;
  RETURN NEW;
END;
$function$;

drop trigger if exists block_direct_fleet_payment_write_trigger on fleets;
create trigger block_direct_fleet_payment_write_trigger
  before update on fleets
  for each row execute function block_direct_fleet_payment_write();

-- Clean up the one row this batch's own owner-write test mutated before
-- the trigger existed to stop it (jazzcash_number only -- no other
-- column was touched by that test). The trigger just went live above,
-- so this cleanup write needs the same flag set_fleet_payment_info uses.
select set_config('app.allow_fleet_payment_write', 'true', true);
update fleets set jazzcash_number = null where id = '0ad2186e-6cd6-4369-81f2-74bda2d30558' and jazzcash_number = '03000000000';
