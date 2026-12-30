-- Part E Stage E8, D8.4 (AD-4, Dec 28 design order): "Urdu names
-- (روٹ پرمٹ، فٹنس سرٹیفکیٹ، انشورنس، ڈرائیونگ لائسنس), expiry, fleet,
-- scan preview." admin_vehicle_documents() (1143) already gives
-- vehicle_id/document_type/expiry_date/status -- enough for the
-- existing Overview page's needs-attention alerts, but a real
-- Documents table also needs the plate (to identify the row without a
-- second join per row) and file_url (for "scan preview" -- there's
-- nothing to preview without it). Same zero-arg signature, so a plain
-- CREATE OR REPLACE is enough -- no DROP, no grants regression.
CREATE OR REPLACE FUNCTION public.admin_vehicle_documents()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_tenant_id uuid;
BEGIN
  IF NOT current_admin_permission('manage_parties') THEN
    RAISE EXCEPTION 'You do not have permission to view this.' USING ERRCODE = 'P0001';
  END IF;
  SELECT tenant_id INTO v_tenant_id FROM admin_users WHERE id = current_admin_user_id();

  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'vehicle_id', vd.vehicle_id, 'vehicle_number', v.vehicle_number, 'fleet_id', v.fleet_id,
      'document_type', vd.document_type, 'expiry_date', vd.expiry_date, 'file_url', vd.file_url,
      'status', CASE
        WHEN vd.expiry_date < (now() AT TIME ZONE 'Asia/Karachi')::date THEN 'expired'
        WHEN vd.expiry_date <= (now() AT TIME ZONE 'Asia/Karachi')::date + 30 THEN 'expiring_soon'
        ELSE 'valid' END
    ))
    FROM vehicle_documents vd JOIN vehicles v ON v.id = vd.vehicle_id
    WHERE v.tenant_id = v_tenant_id
  ), '[]'::jsonb);
END;
$function$;

REVOKE ALL ON FUNCTION public.admin_vehicle_documents() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_vehicle_documents() TO authenticated;

-- A signed-URL preview needs an RPC that can tell the caller which
-- storage object is safe to sign -- reusing the same admin-of-village
-- authorization vehicle_document_status() already applies (can_manage_vehicle
-- would reject an admin; this is the admin-wide equivalent for a
-- single document's file path, same current_admin_permission +
-- tenant_id scoping as admin_vehicle_documents() above).
CREATE OR REPLACE FUNCTION public.admin_vehicle_document_file_path(p_vehicle_id uuid, p_document_type varchar)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT vd.file_url FROM vehicle_documents vd JOIN vehicles v ON v.id = vd.vehicle_id
  WHERE vd.vehicle_id = p_vehicle_id AND vd.document_type = p_document_type
    AND current_admin_permission('manage_parties') AND v.tenant_id = my_tenant_id();
$function$;

REVOKE ALL ON FUNCTION public.admin_vehicle_document_file_path(uuid, varchar) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_vehicle_document_file_path(uuid, varchar) TO authenticated;
