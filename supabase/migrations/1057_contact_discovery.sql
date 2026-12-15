-- Migration 1057: WhatsApp-style contact discovery (GupShup). The device's
-- real phone numbers never reach the backend in raw form -- they're
-- normalized and SHA-256 hashed on-device first (see gupshup's
-- src/lib/phoneHash.ts, which must stay byte-for-byte consistent with
-- phone_core_digits() below), and nothing about a contact list is ever
-- stored server-side: match_contacts_bulk() is a single stateless
-- request/response, same house style as search_people_to_message.

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- phone_core_digits() (357_donor_portal_link_verification.sql) is the
-- existing single-candidate donor-matching normalization -- strip to
-- digits, drop a leading country code (92) or trunk prefix (0). Reused
-- as-is rather than inventing a second normalization rule. The >= 7 guard
-- mirrors match_donor_account_by_phone's own threshold, so a null/blank
-- mobile never produces a shared, falsely-matching hash.
ALTER TABLE portal_users ADD COLUMN IF NOT EXISTS mobile_core_hash varchar GENERATED ALWAYS AS (
  CASE WHEN length(phone_core_digits(mobile)) >= 7
    THEN encode(digest(phone_core_digits(mobile), 'sha256'), 'hex') END
) STORED;
CREATE INDEX IF NOT EXISTS portal_users_mobile_core_hash_idx ON portal_users(mobile_core_hash) WHERE mobile_core_hash IS NOT NULL;

ALTER TABLE admin_users ADD COLUMN IF NOT EXISTS mobile_core_hash varchar GENERATED ALWAYS AS (
  CASE WHEN length(phone_core_digits(mobile)) >= 7
    THEN encode(digest(phone_core_digits(mobile), 'sha256'), 'hex') END
) STORED;
CREATE INDEX IF NOT EXISTS admin_users_mobile_core_hash_idx ON admin_users(mobile_core_hash) WHERE mobile_core_hash IS NOT NULL;

CREATE OR REPLACE FUNCTION match_contacts_bulk(p_hashes text[]) RETURNS TABLE (
  hash text, user_id uuid, name varchar, is_portal boolean
) AS $$
DECLARE
  v_tenant_id uuid := my_tenant_id();
  v_my_portal_id uuid := current_portal_user_id();
  v_my_committee_id uuid := current_committee_admin_id();
BEGIN
  IF v_tenant_id IS NULL OR p_hashes IS NULL THEN RETURN; END IF;

  -- Excludes the caller's own row, same convention as
  -- search_people_to_message -- otherwise someone who has saved their own
  -- number in their own phone contacts (a very normal thing to do) would
  -- see themselves marked "on GupShup" and hit find_or_create_dm's
  -- "cannot message yourself" exception on tap.
  --
  -- mobile_core_hash is varchar (matching the other identity columns'
  -- convention in this file); RETURNS TABLE requires an exact type match
  -- per column, so it's cast to text here rather than widening the
  -- column itself.
  RETURN QUERY
    SELECT p.mobile_core_hash::text, p.id, p.full_name, true
    FROM portal_users p
    WHERE p.tenant_id = v_tenant_id AND p.is_active = true AND p.auth_user_id IS NOT NULL
      AND p.id IS DISTINCT FROM v_my_portal_id
      AND p.mobile_core_hash = ANY(p_hashes)
    UNION ALL
    SELECT a.mobile_core_hash::text, a.id, a.full_name, false
    FROM admin_users a
    WHERE a.tenant_id = v_tenant_id AND a.is_active = true
      AND a.id IS DISTINCT FROM v_my_committee_id
      AND a.mobile_core_hash = ANY(p_hashes);
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION match_contacts_bulk(text[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION match_contacts_bulk(text[]) TO authenticated;
