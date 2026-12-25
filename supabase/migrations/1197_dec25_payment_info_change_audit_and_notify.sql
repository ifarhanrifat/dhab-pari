-- Part 1(b) of the post-Plan-5 work order: owner payment-detail changes
-- (set_vehicle_payment_info / set_fleet_payment_info, migration 1175)
-- aren't logged anywhere and the owner isn't told when they change.
--
-- Fix: record who/when/old/new (account numbers masked to last 4) on
-- every change, and send the owner an Urdu notice.
--
-- set_fleet_payment_info already called log_fleet_action(..., NULL) --
-- just never passed it anything. set_vehicle_payment_info (the
-- standalone, non-fleet path) had no logging at all. audit_log is a
-- closed table (bills/payments/donors/vouchers/accounts/consumers/
-- admin_users only, per its own check constraint) -- not the right
-- place for a marketplace vehicle. Added vehicle_audit_log instead,
-- same shape and same deny-all RLS (no policies, definer-function
-- access only) as the existing fleet_audit_log.

create table public.vehicle_audit_log (
  id uuid primary key default gen_random_uuid(),
  vehicle_id uuid not null references vehicles(id),
  actor_portal_user_id uuid,
  action character varying not null,
  details jsonb,
  created_at timestamptz not null default now()
);
alter table public.vehicle_audit_log enable row level security;

create or replace function public.mask_account_number(p_value text)
 returns text
 language sql
 immutable
as $function$
  select case
    when p_value is null or length(trim(p_value)) = 0 then null
    when length(regexp_replace(p_value, '\s', '', 'g')) <= 4 then repeat('*', length(regexp_replace(p_value, '\s', '', 'g')))
    else repeat('*', length(regexp_replace(p_value, '\s', '', 'g')) - 4) || right(regexp_replace(p_value, '\s', '', 'g'), 4)
  end;
$function$;

create or replace function public.set_vehicle_payment_info(p_vehicle_id uuid, p_bank_account_title character varying DEFAULT NULL::character varying, p_bank_name character varying DEFAULT NULL::character varying, p_bank_account_number character varying DEFAULT NULL::character varying, p_easypaisa_number character varying DEFAULT NULL::character varying, p_easypaisa_account_title character varying DEFAULT NULL::character varying, p_logo_url text DEFAULT NULL::text, p_jazzcash_number character varying DEFAULT NULL::character varying, p_jazzcash_account_title character varying DEFAULT NULL::character varying)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_fleet_id uuid; v_portal_user_id uuid := current_portal_user_id(); v_old vehicles%rowtype;
begin
  SELECT * INTO v_old FROM vehicles WHERE id = p_vehicle_id AND portal_user_id = v_portal_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'You do not own this vehicle.' USING ERRCODE = 'P0001'; END IF;
  v_fleet_id := v_old.fleet_id;
  IF v_fleet_id IS NOT NULL THEN RAISE EXCEPTION 'This vehicle belongs to a fleet — set payment details from the fleet''s Settings page instead.' USING ERRCODE = 'P0001'; END IF;

  UPDATE vehicles SET
    bank_account_title = nullif(trim(coalesce(p_bank_account_title, '')), ''),
    bank_name = nullif(trim(coalesce(p_bank_name, '')), ''),
    bank_account_number = nullif(trim(coalesce(p_bank_account_number, '')), ''),
    easypaisa_number = nullif(trim(coalesce(p_easypaisa_number, '')), ''),
    easypaisa_account_title = nullif(trim(coalesce(p_easypaisa_account_title, '')), ''),
    logo_url = nullif(trim(coalesce(p_logo_url, '')), ''),
    jazzcash_number = nullif(trim(coalesce(p_jazzcash_number, '')), ''),
    jazzcash_account_title = nullif(trim(coalesce(p_jazzcash_account_title, '')), '')
  WHERE id = p_vehicle_id;

  INSERT INTO vehicle_audit_log (vehicle_id, actor_portal_user_id, action, details)
  VALUES (p_vehicle_id, v_portal_user_id, 'payment_info_updated', jsonb_build_object(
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
  VALUES (v_portal_user_id, 'vehicle_payment_info_changed', 'ادائیگی کی تفصیلات تبدیل ہوئیں',
    v_old.vehicle_number || ' کے لیے بینک/ایزی پیسہ/جاز کیش تفصیلات تبدیل کی گئیں۔ اگر یہ آپ نے نہیں کیا تو فوری رابطہ کریں۔', '/portal/my-vehicle');
end;
$function$;

create or replace function public.set_fleet_payment_info(p_fleet_id uuid, p_bank_account_title character varying DEFAULT NULL::character varying, p_bank_name character varying DEFAULT NULL::character varying, p_bank_account_number character varying DEFAULT NULL::character varying, p_easypaisa_number character varying DEFAULT NULL::character varying, p_easypaisa_account_title character varying DEFAULT NULL::character varying, p_logo_url text DEFAULT NULL::text, p_jazzcash_number character varying DEFAULT NULL::character varying, p_jazzcash_account_title character varying DEFAULT NULL::character varying)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_old fleets%rowtype;
begin
  SELECT * INTO v_old FROM fleets WHERE id = p_fleet_id AND owning_portal_user_id = current_portal_user_id();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'You do not own this fleet.' USING ERRCODE = 'P0001';
  END IF;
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
