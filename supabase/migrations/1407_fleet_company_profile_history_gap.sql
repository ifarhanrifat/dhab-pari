-- Part E Stage E6, D6.8: "a change-history list" on the company
-- profile page. fleet_audit_log/log_fleet_action/fleet_audit_log_recent
-- (885) already exist and company_profile_updated/help_number_added/
-- help_number_updated/help_number_removed are already logged by every
-- profile RPC except this one -- set_main_fleet_help_number never
-- called log_fleet_action at all. Same signature, CREATE OR REPLACE.

create or replace function public.set_main_fleet_help_number(p_id uuid)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_fleet_id uuid; v_label varchar;
begin
  select h.fleet_id, h.label into v_fleet_id, v_label from fleet_help_numbers h join fleets f on f.id = h.fleet_id
  where h.id = p_id and f.owning_portal_user_id = current_portal_user_id();
  if v_fleet_id is null then raise exception 'You do not own this fleet.' using errcode = 'P0001'; end if;

  update fleet_help_numbers set is_main = false where fleet_id = v_fleet_id and is_main;
  update fleet_help_numbers set is_main = true where id = p_id;
  perform log_fleet_action(v_fleet_id, 'main_help_number_set', jsonb_build_object('label', v_label));
end;
$function$;
