-- Real gap found live, 2026-12-22: ticket numbers were a bare zero-
-- padded nextval(), so two tickets let anyone work out how many seats
-- have ever been sold between them (and roughly how many total). Keep
-- the underlying sequence for its real job -- guaranteed collision-
-- free, cheap, no new lookup table -- but scramble its string form
-- through a modular bijection (multiply-mod-10^10 by a fixed odd,
-- non-multiple-of-5 constant) so consecutive sales no longer produce
-- consecutive-looking numbers, while every value stays exactly as
-- unique as nextval() already guaranteed. numeric avoids bigint
-- overflow as the sequence grows past ~1.2 billion.
CREATE OR REPLACE FUNCTION public.generate_ticket_no()
 RETURNS character varying
 LANGUAGE sql
AS $function$
  SELECT lpad((mod(nextval('ticket_no_seq')::numeric * 7654328423, 10000000000))::bigint::text, 10, '0');
$function$;
