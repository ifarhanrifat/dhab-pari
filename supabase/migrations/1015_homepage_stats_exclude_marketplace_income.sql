-- Migration 1015: stop the public homepage's "Revenue (month)" tile from
-- showing marketplace commission as if it were welfare/donation income,
-- 2026-12-08.
--
-- Real user report, confirmed live: homepage_stats()'s revenue_this_month
-- sums every account with type='income' for the tenant, with no
-- distinction between the welfare committee's own income (donations,
-- water bills, zakat, service charges...) and a separate commercial
-- venture's income (Marketplace Commission Income, from the
-- ride-hailing/shop marketplace built this year) -- this month, the
-- ENTIRE Rs 1,605 shown there was 100% marketplace commission; every
-- real welfare income account had zero postings. A public donor-facing
-- transparency page showing a ride-hailing business's commission
-- revenue under a bare "Revenue" label is exactly the kind of
-- commingling a real donor would reasonably object to.
--
-- Fix: a real, admin-toggleable flag rather than a fragile hardcoded
-- name match -- defaults to true (preserves every other account's
-- current behavior unchanged), set false only for the one account this
-- was reported about.
ALTER TABLE accounts ADD COLUMN IF NOT EXISTS show_in_public_stats boolean NOT NULL DEFAULT true;

UPDATE accounts SET show_in_public_stats = false WHERE name = 'Marketplace Commission Income';

CREATE OR REPLACE FUNCTION homepage_stats()
RETURNS TABLE(available_funds numeric, active_projects bigint, donations_this_month numeric, registered_households bigint, revenue_this_month numeric, expenses_this_month numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
  WITH v AS (SELECT coalesce(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid) AS tid)
  SELECT
    (SELECT COALESCE(SUM(a.opening_balance + COALESCE(le.net, 0)), 0) FROM accounts a
       LEFT JOIN (SELECT account_id, SUM(debit) - SUM(credit) AS net FROM ledger_entries GROUP BY account_id) le ON le.account_id = a.id
       WHERE a.type IN ('cash', 'bank') AND a.tenant_id = v.tid),
    (SELECT COUNT(*) FROM projects WHERE status = 'ongoing' AND tenant_id = v.tid),
    (SELECT COALESCE(SUM(amount_pkr), 0) FROM donors WHERE is_verified = true AND date >= date_trunc('month', current_date) AND tenant_id = v.tid),
    (SELECT COUNT(*) FROM consumers WHERE tenant_id = v.tid),
    (SELECT COALESCE(SUM(le2.credit), 0) FROM ledger_entries le2 JOIN accounts a2 ON a2.id = le2.account_id
       WHERE a2.type = 'income' AND a2.show_in_public_stats = true AND le2.entry_date >= date_trunc('month', current_date) AND a2.tenant_id = v.tid),
    (SELECT COALESCE(SUM(le3.debit), 0) FROM ledger_entries le3 JOIN accounts a3 ON a3.id = le3.account_id
       WHERE a3.type = 'expense' AND a3.show_in_public_stats = true AND le3.entry_date >= date_trunc('month', current_date) AND a3.tenant_id = v.tid)
  FROM v;
$function$;
