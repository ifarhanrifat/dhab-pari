-- Job 7: lists every public-schema function whose EXECUTE privilege is
-- open to anon or PUBLIC — the two roles an unauthenticated PostgREST
-- request actually runs as. aclexplode needs a real ACL array, so a
-- function that has never had an explicit GRANT/REVOKE (proacl IS
-- NULL) falls back to acldefault('f', proowner), which is what a
-- brand new CREATE FUNCTION actually grants (PUBLIC execute) before
-- anyone revokes it — exactly the bug 1127 found in 1126's new
-- overload. Read-only: this only SELECTs from the catalogs.
SELECT p.oid::regprocedure::text AS signature, p.proname AS function_name,
  array_agg(DISTINCT COALESCE(r.rolname, 'PUBLIC') ORDER BY COALESCE(r.rolname, 'PUBLIC')) AS open_to
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
CROSS JOIN LATERAL aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) a
LEFT JOIN pg_roles r ON r.oid = a.grantee
WHERE n.nspname = 'public' AND p.prokind IN ('f', 'p')
  AND a.privilege_type = 'EXECUTE' AND (a.grantee = 0 OR r.rolname = 'anon')
GROUP BY p.oid
ORDER BY p.proname;
