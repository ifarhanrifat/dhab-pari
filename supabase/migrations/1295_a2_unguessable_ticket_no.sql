-- A2, Dec 27 deep retest: ticket numbers came straight from
-- ticket_no_seq's own monotonic counter run through a fixed
-- multiplier/modulus -- fully computable by anyone who knows one
-- issued ticket (or none, by just counting up from DP-0000001).
-- Switch to gen_random_bytes so a new ticket number carries no
-- information about any other ticket. Same signature (no args,
-- returns varchar), so a plain CREATE OR REPLACE -- no DROP, no grant
-- reset to worry about. Already-issued tickets are untouched and stay
-- valid; this only changes how NEW ones are generated.
CREATE OR REPLACE FUNCTION public.generate_ticket_no()
 RETURNS character varying
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- Crockford-style alphabet, no 0/O or 1/I confusion.
  v_chars text := '23456789ABCDEFGHJKMNPQRSTVWXYZ';
  v_len int := length(v_chars);
  v_bytes bytea;
  v_code text;
  v_clash boolean;
BEGIN
  LOOP
    -- pgcrypto lives in the "extensions" schema on Supabase, not
    -- "public" -- this function is called from inside other
    -- SECURITY DEFINER functions that SET search_path TO 'public',
    -- which stays in effect for everything they call, so an
    -- unqualified gen_random_bytes() fails with "does not exist"
    -- (confirmed live, 2026-12-27). Schema-qualify instead of relying
    -- on search_path.
    v_bytes := extensions.gen_random_bytes(10);
    v_code := '';
    FOR i IN 0..9 LOOP
      v_code := v_code || substr(v_chars, (get_byte(v_bytes, i) % v_len) + 1, 1);
    END LOOP;
    SELECT EXISTS(SELECT 1 FROM ride_bookings WHERE ticket_no = 'DP-' || v_code)
        OR EXISTS(SELECT 1 FROM manual_ride_bookings WHERE ticket_no = 'DP-' || v_code)
      INTO v_clash;
    EXIT WHEN NOT v_clash;
  END LOOP;
  RETURN 'DP-' || v_code;
END;
$function$;
