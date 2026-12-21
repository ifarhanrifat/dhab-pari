-- 1082's CREATE OR REPLACE VIEW on project_expenses_public (to swap in
-- the hardened project_privacy_flags()-based query) silently reset the
-- security_invoker flag 1081 had set -- CREATE OR REPLACE VIEW does not
-- preserve reloptions set via a separate ALTER VIEW ... SET. Caught by
-- re-checking every view's reloptions after 1082 landed.
ALTER VIEW project_expenses_public SET (security_invoker = true);
