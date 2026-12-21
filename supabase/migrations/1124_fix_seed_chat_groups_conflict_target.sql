-- Found while testing migration 1122's tenant-insert trigger (in a
-- rolled-back transaction, nothing live touched): a raw INSERT INTO
-- tenants hard-fails today with "42P10: there is no unique or
-- exclusion constraint matching the ON CONFLICT specification".
--
-- seed_chat_groups_for_new_tenant() (AFTER INSERT trigger on tenants)
-- does `ON CONFLICT (tenant_id, kind) DO NOTHING`, but the only
-- matching index is the PARTIAL unique index
-- chat_groups_tenant_kind_singleton (tenant_id, kind) WHERE kind IN
-- ('general', 'committee') -- a conflict target has to repeat a
-- partial index's predicate to be inferred against it; this one never
-- did, so every real tenant signup going through this trigger has been
-- broken since whenever that index was made partial. Pre-existing,
-- unrelated to anything else in this batch -- fixing it as its own
-- migration rather than folding it into 1122.
CREATE OR REPLACE FUNCTION seed_chat_groups_for_new_tenant() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  INSERT INTO chat_groups (tenant_id, kind, name) VALUES (NEW.id, 'general', NEW.name || ' Community Chat')
  ON CONFLICT (tenant_id, kind) WHERE kind IN ('general', 'committee') DO NOTHING;
  INSERT INTO chat_groups (tenant_id, kind, name) VALUES (NEW.id, 'committee', NEW.name || ' Committee Chat')
  ON CONFLICT (tenant_id, kind) WHERE kind IN ('general', 'committee') DO NOTHING;
  RETURN NEW;
END;
$$;
