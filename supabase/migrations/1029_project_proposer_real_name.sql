-- Real report: the proposer name shown on the Suggested Projects card/
-- detail page came out as "Rifat_73" (a username/handle) instead of a
-- real name, via the existing portal_public_name() (336) -- correct
-- for its original use (comments, volunteers: a chosen public handle),
-- wrong here, where a villager wants to see whose idea this actually
-- is. A dedicated function instead, prioritizing the real name (name_ur
-- for Urdu readers, full_name as the fallback/English value) and only
-- falling back to username if neither real name is set -- returns both
-- language variants so the frontend can pick the same way title/title_ur
-- already do, rather than resolving language server-side.
CREATE OR REPLACE FUNCTION project_proposer_public(p_portal_user_id uuid) RETURNS TABLE(full_name varchar, name_ur varchar) AS $$
  SELECT COALESCE(NULLIF(trim(pu.full_name), ''), pu.username), pu.name_ur
  FROM portal_users pu WHERE pu.id = p_portal_user_id;
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;
REVOKE ALL ON FUNCTION project_proposer_public(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION project_proposer_public(uuid) TO anon, authenticated;
