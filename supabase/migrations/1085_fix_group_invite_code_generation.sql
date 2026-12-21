-- gen_random_bytes() needs the pgcrypto extension, which isn't enabled
-- on this project ("function gen_random_bytes(integer) does not exist"
-- when the invite-link RPCs from 1084 were actually called). Switch to
-- gen_random_uuid(), which is built into Postgres core since v13 and
-- needs no extension -- strip its dashes and take the first 12 hex
-- chars for a short code.

CREATE OR REPLACE FUNCTION get_or_create_group_invite_code(p_group_id uuid) RETURNS varchar AS $$
DECLARE
  v_code varchar;
BEGIN
  IF NOT chat_group_admin(p_group_id) THEN RAISE EXCEPTION 'only a group admin can share an invite link'; END IF;
  SELECT invite_code INTO v_code FROM chat_groups WHERE id = p_group_id AND kind = 'custom';
  IF v_code IS NULL THEN
    LOOP
      v_code := substr(replace(gen_random_uuid()::text, '-', ''), 1, 12);
      BEGIN
        UPDATE chat_groups SET invite_code = v_code WHERE id = p_group_id AND kind = 'custom';
        EXIT;
      EXCEPTION WHEN unique_violation THEN
        -- extremely unlikely collision -- loop and mint a new one
      END;
    END LOOP;
  END IF;
  IF v_code IS NULL THEN RAISE EXCEPTION 'group not found'; END IF;
  RETURN v_code;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION regenerate_group_invite_code(p_group_id uuid) RETURNS varchar AS $$
DECLARE
  v_code varchar;
  v_found boolean;
BEGIN
  IF NOT chat_group_admin(p_group_id) THEN RAISE EXCEPTION 'only a group admin can reset the invite link'; END IF;
  LOOP
    v_code := substr(replace(gen_random_uuid()::text, '-', ''), 1, 12);
    BEGIN
      UPDATE chat_groups SET invite_code = v_code WHERE id = p_group_id AND kind = 'custom';
      v_found := FOUND;
      EXIT;
    EXCEPTION WHEN unique_violation THEN
    END;
  END LOOP;
  IF NOT v_found THEN RAISE EXCEPTION 'group not found'; END IF;
  RETURN v_code;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
