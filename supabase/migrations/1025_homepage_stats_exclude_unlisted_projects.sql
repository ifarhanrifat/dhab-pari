-- Real bug reported live: homepage's "active_projects" stat showed 4
-- while the actual "Ongoing Projects" card grid below it showed only 2.
-- Confirmed directly: of the 4 status='ongoing' rows for this tenant,
-- 2 are unlisted = true (an internal committee ledger row and a camera-
-- funding project) -- correctly hidden from the public card grid
-- ((home)/page.tsx already filters .eq('unlisted', false), same as
-- /projects), but homepage_stats() (150/1015) never excluded them from
-- its own count at all. Same visibility rule, now applied in both
-- places.
CREATE OR REPLACE FUNCTION homepage_stats()
RETURNS TABLE(available_funds numeric, active_projects bigint, donations_this_month numeric, registered_households bigint, revenue_this_month numeric, expenses_this_month numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
  WITH v AS (SELECT coalesce(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid) AS tid)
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
       WHERE a3.type = 'expense' AND a3.show_in_public_stats = true AND le3.entry_date >= date_trunc('month', current_date) AND a3.tenant_id = v.tid)
  FROM v;
$function$;
