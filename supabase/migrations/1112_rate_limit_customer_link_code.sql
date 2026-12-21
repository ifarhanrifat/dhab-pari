-- Security review finding (Batch 2 item 9): redeem_customer_link_code
-- has no rate limit at all. Codes are 6 digits (lpad(floor(random()*
-- 1000000)...)) -- only 1,000,000 possibilities -- and any signed-in
-- account could try unlimited guesses with no throttle, brute-forcing
-- a live code within a feasible number of automated attempts. Codes
-- already expire after 30 minutes (generate_customer_link_code,
-- 583) -- that part of the review's ask was already handled; this
-- adds the missing per-account attempt limit: 5 wrong tries per
-- rolling hour, tracked per portal_user_id. A limit on 6-digit codes
-- to only 5 guesses/hour makes brute force infeasible well before
-- any 30-minute code expires.

CREATE TABLE IF NOT EXISTS customer_link_code_attempts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  portal_user_id uuid NOT NULL REFERENCES portal_users(id) ON DELETE CASCADE,
  attempted_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS customer_link_code_attempts_user_time_idx
  ON customer_link_code_attempts(portal_user_id, attempted_at);
ALTER TABLE customer_link_code_attempts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON customer_link_code_attempts FROM PUBLIC, anon, authenticated;
-- No policies — deny-all for every client role, same as
-- business_away_reply_log (1102). Only redeem_customer_link_code
-- itself (SECURITY DEFINER) reads/writes this.

CREATE OR REPLACE FUNCTION public.redeem_customer_link_code(p_code text)
 RETURNS TABLE(customer_id uuid, shop_id uuid, shop_name text, shop_name_ur text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_portal_user_id uuid := current_portal_user_id();
  v_row shop_customer_link_codes%ROWTYPE;
  v_shop_id uuid;
  v_next_n int;
BEGIN
  IF v_portal_user_id IS NULL THEN
    RAISE EXCEPTION 'Sign in required.';
  END IF;

  IF (SELECT COUNT(*) FROM customer_link_code_attempts
      WHERE portal_user_id = v_portal_user_id AND attempted_at > now() - interval '1 hour') >= 5 THEN
    RAISE EXCEPTION 'Too many attempts — please try again in an hour.';
  END IF;

  SELECT * INTO v_row FROM shop_customer_link_codes
    WHERE code = trim(p_code) AND used_at IS NULL AND expires_at > now()
    FOR UPDATE;
  IF NOT FOUND THEN
    INSERT INTO customer_link_code_attempts (portal_user_id) VALUES (v_portal_user_id);
    RAISE EXCEPTION 'This code is invalid or has expired — ask the shopkeeper for a new one.';
  END IF;

  SELECT c.shop_id INTO v_shop_id FROM shop_customers c WHERE c.id = v_row.customer_id FOR UPDATE;

  IF EXISTS (SELECT 1 FROM shop_customer_links sc WHERE sc.customer_id = v_row.customer_id AND sc.portal_user_id = v_portal_user_id) THEN
    RAISE EXCEPTION 'You are already linked to this account.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM shop_customer_links l JOIN shop_customers c ON c.id = l.customer_id
    WHERE c.shop_id = v_shop_id AND l.portal_user_id = v_portal_user_id
  ) THEN
    RAISE EXCEPTION 'You are already linked to a different account at this shop.';
  END IF;

  SELECT COUNT(*) + 1 INTO v_next_n FROM shop_customer_links sc WHERE sc.customer_id = v_row.customer_id;

  INSERT INTO shop_customer_links (customer_id, portal_user_id, label)
  VALUES (v_row.customer_id, v_portal_user_id, 'User ' || v_next_n);

  UPDATE shop_customer_link_codes SET used_at = now(), used_by = v_portal_user_id WHERE id = v_row.id;

  RETURN QUERY SELECT c.id, c.shop_id, s.name::text, s.name_ur::text FROM shop_customers c JOIN shops s ON s.id = c.shop_id WHERE c.id = v_row.customer_id;
END;
$function$;
