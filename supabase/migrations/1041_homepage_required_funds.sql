-- Real ask, 2026-12-10: replace the "Available Funds" tab on the
-- homepage fund-status widget with "Required Funds" (درکار فنڈز) --
-- how much is currently needed, not how much is on hand. Confirmed
-- scope directly: "falah o taleem" = Wazifa + Esal-e-Sawab (sadqa
-- jaria), "rehnama o career" = the mentorship program, plus ongoing
-- projects' remaining budgets.
--
-- Mentorship has no monetary cost anywhere in the schema (a free
-- volunteer guidance-matching service -- confirmed by an exhaustive
-- search of its own tables, none of which have a cost/fee/amount
-- column) -- it contributes nothing to this total, on purpose, not an
-- oversight.
--
-- required_funds combines one honest total (projects' remaining
-- budget gap, a standing figure) with two recurring monthly
-- commitments (Wazifa's currently-active disbursements, Sadqa's
-- currently-active maintenance) -- this is "what's needed right now to
-- keep everything running," not a single clean unit, so the 3 pieces
-- are also returned separately for an honest breakdown in the UI
-- rather than one opaque number.
--
-- RETURNS TABLE can't gain columns via CREATE OR REPLACE -- must drop first.
DROP FUNCTION IF EXISTS homepage_stats();

CREATE FUNCTION homepage_stats()
RETURNS TABLE(
  available_funds numeric, active_projects bigint, donations_this_month numeric,
  registered_households bigint, revenue_this_month numeric, expenses_this_month numeric,
  required_funds numeric, required_funds_projects numeric, required_funds_wazifa numeric, required_funds_sadqa numeric
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
  WITH v AS (SELECT coalesce(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid) AS tid),
  rf_projects AS (
    SELECT COALESCE(SUM(GREATEST(budget_pkr - COALESCE(spent_pkr, 0), 0)), 0) AS v
      FROM projects, v WHERE status = 'ongoing' AND unlisted = false AND tenant_id = v.tid
  ),
  rf_wazifa AS (
    SELECT COALESCE(SUM(disbursement_monthly_pkr), 0) AS v
      FROM wazifa_awards, v WHERE disbursement_active = true AND tenant_id = v.tid
  ),
  rf_sadqa AS (
    SELECT COALESCE(SUM(maintenance_monthly_pkr), 0) AS v
      FROM sadqa_objects, v WHERE retired_on IS NULL AND tenant_id = v.tid
  )
  SELECT
    (SELECT COALESCE(SUM(a.opening_balance + COALESCE(le.net, 0)), 0) FROM accounts a
       LEFT JOIN (SELECT account_id, SUM(debit) - SUM(credit) AS net FROM ledger_entries GROUP BY account_id) le ON le.account_id = a.id
       WHERE a.type IN ('cash', 'bank') AND a.tenant_id = v.tid),
    (SELECT COUNT(*) FROM projects WHERE status = 'ongoing' AND unlisted = false AND tenant_id = v.tid),
    (SELECT COALESCE(SUM(amount_pkr), 0) FROM donors WHERE is_verified = true AND date >= date_trunc('month', current_date) AND tenant_id = v.tid),
    (SELECT COUNT(*) FROM consumers WHERE tenant_id = v.tid),
    (SELECT COALESCE(SUM(le2.credit), 0) FROM ledger_entries le2 JOIN accounts a2 ON a2.id = le2.account_id
       WHERE a2.type = 'income' AND a2.show_in_public_stats = true AND le2.entry_date >= date_trunc('month', current_date) AND a2.tenant_id = v.tid),
    (SELECT COALESCE(SUM(le3.debit), 0) FROM ledger_entries le3 JOIN accounts a3 ON a3.id = le3.account_id
       WHERE a3.type = 'expense' AND a3.show_in_public_stats = true AND le3.entry_date >= date_trunc('month', current_date) AND a3.tenant_id = v.tid),
    (SELECT v FROM rf_projects) + (SELECT v FROM rf_wazifa) + (SELECT v FROM rf_sadqa),
    (SELECT v FROM rf_projects), (SELECT v FROM rf_wazifa), (SELECT v FROM rf_sadqa)
  FROM v;
$function$;

GRANT EXECUTE ON FUNCTION homepage_stats() TO anon, authenticated;
