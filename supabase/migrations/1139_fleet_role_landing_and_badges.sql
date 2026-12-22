-- Second fix-list, item 2 and item 8 (partial):
--   1. A cheap routing signal so each fleet role can land on its own
--      screen after sign-in instead of the donor home page. Mirrors
--      PortalSidebar.tsx's own role-detection query (owner-check OR
--      fleet_staff, with no role filter) rather than my_managed_fleet(),
--      which deliberately excludes drivers.
--   2. portal_sidebar_badges() bucketed every /portal/fleet/* link onto
--      one shared "fleet" key, so one aggregate unread count rendered
--      identically next to all ~18 fleet nav items ("every fleet link
--      shows the same 90 new"). Buckets fleet links by their own
--      sub-page now; every other section is unchanged (none of them
--      have more than one real page per top-level link today).
--   3. Cash settlement is the accountant's main job per the second
--      fix-list's role spec, not an extra the owner has to remember to
--      grant -- fleet_staff_role_has_permission now always allows
--      (accountant, cash) regardless of the stored toggle. This single
--      helper is already the shared gate behind fleets_owner_read,
--      fleet_vehicle_cash_positions, record_counter_remittance,
--      confirm_route_driver_handover, fleet_pending_driver_handovers and
--      my_managed_fleet's can_edit_cash, so it reopens all of them at
--      once. fleet_role_permissions_matrix is updated to match, so the
--      Permissions tab checkbox reflects the same real access.

CREATE OR REPLACE FUNCTION public.my_fleet_landing_role()
RETURNS character varying
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT CASE
    WHEN EXISTS (SELECT 1 FROM fleets WHERE owning_portal_user_id = current_portal_user_id()) THEN NULL
    ELSE (SELECT fs.role FROM fleet_staff fs WHERE fs.portal_user_id = current_portal_user_id() LIMIT 1)
  END;
$$;

REVOKE ALL ON FUNCTION public.my_fleet_landing_role() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_fleet_landing_role() TO authenticated;

CREATE OR REPLACE FUNCTION public.portal_sidebar_badges()
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_user uuid;
  v_out jsonb;
  v_unread_chats int;
BEGIN
  v_user := current_portal_user_id();
  IF v_user IS NULL THEN RETURN '{}'::jsonb; END IF;

  SELECT coalesce(jsonb_object_agg(page, n), '{}'::jsonb) INTO v_out
    FROM (
      SELECT CASE
          WHEN split_part(ltrim(link, '/'), '/', 2) = 'fleet' AND split_part(ltrim(link, '/'), '/', 3) <> ''
            THEN 'fleet/' || split_part(ltrim(link, '/'), '/', 3)
          ELSE split_part(ltrim(link, '/'), '/', 2)
        END AS page,
        count(*) AS n
        FROM portal_notifications
       WHERE portal_user_id = v_user AND is_read = false AND link LIKE '/portal/%'
       GROUP BY 1
    ) s;

  SELECT count(*) INTO v_unread_chats
    FROM mentor_messages m
    JOIN mentor_conversations c ON c.id = m.conversation_id
   WHERE m.sender_portal_user_id <> v_user
     AND (
       (c.student_portal_user_id = v_user AND m.created_at > c.student_last_read_at)
       OR (c.mentor_portal_user_id = v_user AND m.created_at > c.mentor_last_read_at)
     );

  RETURN v_out || jsonb_build_object(
    'blood-donor', (
      SELECT count(*)
        FROM blood_request_contacts c
        JOIN blood_requests r ON r.id = c.request_id
        JOIN blood_donors d ON d.id = c.blood_donor_id
       WHERE d.portal_user_id = v_user
         AND c.response = 'pending'
         AND c.stood_down_at IS NULL
         AND r.status = 'open'
    ),
    'mentors', v_unread_chats
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.fleet_staff_role_has_permission(p_fleet_id uuid, p_role character varying, p_module character varying)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT CASE
    WHEN p_role = 'accountant' AND p_module = 'cash' THEN true
    ELSE COALESCE((SELECT can_edit FROM fleet_role_permissions WHERE fleet_id = p_fleet_id AND role = p_role AND module = p_module), false)
  END;
$function$;

CREATE OR REPLACE FUNCTION public.fleet_role_permissions_matrix(p_fleet_id uuid)
RETURNS TABLE(role character varying, module character varying, can_edit boolean)
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT r.role, m.module,
    CASE WHEN r.role = 'accountant' AND m.module = 'cash' THEN true ELSE COALESCE(p.can_edit, false) END
  FROM (VALUES ('terminal_staff'), ('accountant')) AS r(role)
  CROSS JOIN (VALUES ('staff_payroll'), ('cash'), ('bookings'), ('schedule')) AS m(module)
  LEFT JOIN fleet_role_permissions p ON p.fleet_id = p_fleet_id AND p.role = r.role AND p.module = m.module
  WHERE EXISTS (SELECT 1 FROM fleets f WHERE f.id = p_fleet_id AND f.owning_portal_user_id = current_portal_user_id());
$function$;
