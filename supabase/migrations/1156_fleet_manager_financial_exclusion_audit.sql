-- Applied live and verified 2026-12-23.
--
-- Job 4: fleet manager can manage vehicles/routes/trips/roster/
-- terminal staff, but must not see payouts, bank details, commission
-- or fleet P&L, and must not approve payments — enforced in the
-- database, not just the sidebar menu.
--
-- Audited every money-adjacent fleet RPC against a real live
-- fleet_manager account (fleet_staff.id d4a946e2-87dc-4103-b74c-
-- 8b2347b37313, "QA Staff Rawalpindi") via SET ROLE authenticated +
-- JWT impersonation, not just reading the code:
--   fleet_commission_ledger_lines, fleet_commission_settlements,
--   fleet_vehicle_cash_positions, fleet_counter_cash_positions,
--   my_fleet_payroll_settings, set_fleet_payroll_settings,
--   set_fleet_staff_commission, set_fleet_staff_salary,
--   set_fleet_payment_info, the fleets table's own bank_* columns via
--   RLS (fleets_owner_read already gates on fleet_viewer_has_cash_
--   permission, which can never be true for fleet_manager since
--   set_fleet_role_permission only ever accepts role IN
--   ('terminal_staff','accountant') for any permission grant) —
-- every one of these already correctly rejects or hides data for
-- fleet_manager. The sidebar also already hides /portal/fleet/staff,
-- /invite, /cash and /reports for this role (PortalSidebar.tsx,
-- FLEET_MANAGER_HIDDEN_HREFS) — menu and database agree already.
--
-- One real inconsistency found live: fleet_salary_payment_transactions
-- has no explicit authorization check at all — it just filters its own
-- query to the owner via an inline EXISTS, so a fleet_manager's call
-- doesn't error, it silently returns []. Functionally no data leaks
-- today, but it's the only money RPC in this fleet without a hard
-- RAISE EXCEPTION gate — a later change to that inline EXISTS could
-- reopen it with nothing to catch it. Brought in line with its sibling
-- my_fleet_payroll_settings (same fleet_viewer_is_owner_or_accountant
-- gate). approve/accept-payment (accept_ride_booking_seat) and the
-- confirm/commission-posting path (confirm_ride_booking /
-- post_ride_booking_commission) were read in full and are correctly
-- scoped already (transfer methods: owner-or-accountant only; cash/
-- direct: the vehicle's own driver or an admin with post_transactions
-- — fleet_manager has no path into either). Nothing else changes.

CREATE OR REPLACE FUNCTION public.fleet_salary_payment_transactions(p_fleet_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_result jsonb;
BEGIN
  IF NOT fleet_viewer_is_owner_or_accountant(p_fleet_id) THEN
    RAISE EXCEPTION 'Only the fleet owner or accountant can view payroll transactions.' USING ERRCODE = 'P0001';
  END IF;

  WITH numbered AS (
    SELECT p.id, p.paid_on, pu.full_name, p.note, p.amount_pkr, p.created_at,
      row_number() OVER (ORDER BY p.paid_on, p.created_at) AS rn
    FROM fleet_staff_salary_payments p
    JOIN fleet_staff fs ON fs.id = p.fleet_staff_id
    JOIN portal_users pu ON pu.id = fs.portal_user_id
    WHERE fs.fleet_id = p_fleet_id
  )
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'txn_no', 'SAL-' || to_char(n.created_at, 'YYMM') || '-' || lpad(n.rn::text, 4, '0'),
    'id', n.id, 'paid_on', n.paid_on, 'full_name', n.full_name, 'note', n.note, 'amount_pkr', n.amount_pkr
  ) ORDER BY n.paid_on DESC, n.created_at DESC), '[]'::jsonb) INTO v_result
  FROM numbered n;
  RETURN v_result;
END;
$function$;
REVOKE ALL ON FUNCTION public.fleet_salary_payment_transactions(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fleet_salary_payment_transactions(uuid) TO authenticated;
