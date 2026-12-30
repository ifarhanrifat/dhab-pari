-- Part E Stage E8, D8.1 (AD-1): spec's own KPI row for the admin
-- transport overview names "آج کمیشن" (today's commission) --
-- platform marketplace commission collected today, not a fleet's own
-- internal staff-payroll commission. fleet_pl_report already computes
-- this exact per-vehicle figure (vouchers where system='marketplace',
-- to_account_id = ensure_vehicle_account(vehicle.id), voucher_date =
-- today) but is gated to that fleet's own owner/accountant
-- (fleet_viewer_is_owner_or_accountant) -- an admin calling it for an
-- arbitrary fleet would get rejected. Rather than widen that gate
-- (it also returns cash-in-hand/salary/owner-identifying detail no
-- admin screen should see), this is a new, minimal, read-only,
-- tenant-scoped total -- same current_admin_permission('manage_parties')
-- + my_tenant_id() gate 1213 already uses for every other admin-side
-- fleet/vehicle read on this exact page.

create or replace function public.admin_platform_commission_today()
 returns numeric
 language plpgsql
 stable
 security definer
 set search_path to 'public'
as $function$
DECLARE
  v_total numeric := 0;
BEGIN
  IF NOT current_admin_permission('manage_parties') THEN
    RETURN NULL;
  END IF;

  -- Reads the vehicle's account via a plain join against accounts,
  -- never ensure_vehicle_account() -- that function lazily INSERTs an
  -- account row for any vehicle that doesn't have one yet, which is
  -- fine as a side effect of an owner viewing their own real report
  -- (fleet_pl_report), but wrong for a dashboard KPI that would then
  -- silently create an accounts row for every vehicle platform-wide
  -- on its first load. A vehicle with no account yet has, by
  -- definition, never received a marketplace voucher, so skipping it
  -- here costs nothing.
  SELECT COALESCE(SUM(vo.amount_pkr), 0) INTO v_total
  FROM vehicles v
  JOIN accounts a ON a.vehicle_id = v.id
  JOIN vouchers vo ON vo.system = 'marketplace' AND vo.to_account_id = a.id
  WHERE v.tenant_id = my_tenant_id() AND v.is_active
    AND vo.voucher_date = (now() AT TIME ZONE 'Asia/Karachi')::date;

  RETURN v_total;
END;
$function$;
REVOKE ALL ON FUNCTION public.admin_platform_commission_today() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_platform_commission_today() TO authenticated;
