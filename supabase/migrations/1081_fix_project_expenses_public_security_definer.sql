-- project_expenses_public is a SECURITY DEFINER view (Postgres/Supabase
-- default when security_invoker isn't set): it runs as the view owner,
-- so RLS on ledger_entries/accounts/projects is bypassed entirely and
-- the view's own WHERE clause is the ONLY access control. Flagged
-- "critical" by Supabase's linter for exactly that reason -- any future
-- edit to this view's WHERE clause (or a similar view copy/pasted from
-- it) silently becomes the new security boundary with no RLS backstop.
--
-- Fix: give anon/authenticated an RLS policy on the base tables that
-- grants the IDENTICAL narrow access the view's WHERE clause already
-- carved out (same tenant-resolution COALESCE, same is_private/
-- hide_expenses check), then mark the view security_invoker so it runs
-- as the querying role and is backstopped by that RLS like everything
-- else. Net visible rows are unchanged -- this is a hardening, not a
-- behavior change.

CREATE POLICY accounts_public_read_project_expenses ON accounts FOR SELECT TO anon, authenticated
USING (
  project_id IS NOT NULL
  AND EXISTS (
    SELECT 1 FROM projects p WHERE p.id = accounts.project_id
      AND p.tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
      AND p.is_private = false AND p.hide_expenses = false
  )
);

CREATE POLICY ledger_entries_public_read_project_expenses ON ledger_entries FOR SELECT TO anon, authenticated
USING (
  EXISTS (
    SELECT 1 FROM accounts a JOIN projects p ON p.id = a.project_id
    WHERE a.id = ledger_entries.account_id AND a.project_id IS NOT NULL
      AND p.tenant_id = COALESCE(my_tenant_id(), request_tenant_id(), 'bf9e4815-4104-472a-ab32-114171b7e34d'::uuid)
      AND p.is_private = false AND p.hide_expenses = false
  )
);

ALTER VIEW project_expenses_public SET (security_invoker = true);
