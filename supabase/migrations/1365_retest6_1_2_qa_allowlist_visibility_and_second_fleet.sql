-- Dec 29 third live retest (round 4), items 1 and 2.
--
-- Item 1: fleet_hidden_from_public (1361, true-latest) only let a QA
-- fleet's owner/staff/vehicle-members/platform-admins through -- a QA
-- rider account (qatestrider/qatestrider2) has none of those, so it
-- saw no QA bus either, same as a real stranger. qa_otp_allowlist
-- (1212) is the real list of accounts a QA tester logs into, across
-- every role including riders -- add an exemption for any portal_user
-- on that allowlist. Every other key/behavior copied verbatim from
-- 1361; signed-out visitors and ordinary riders still see nothing.
--
-- Item 2: 1361 only ever set is_test on the Peshawar-Karachi fleet.
-- "QA Lahore-Multan Express" (9bfa65e1-ef9f-4384-8179-40bbd56931f2)
-- is a second real, QA-named, public-searchable fleet that was never
-- flagged -- confirmed still showing to signed-out visitors with a
-- live Book button. Also flagging "QA Standalone Machinery Fleet"
-- (6443702f-bab8-4e7b-b0c6-c35c28bb7bc0, 0 routes, not reachable via
-- any transport search surface today, but QA-named and worth closing
-- off defensively) per the note's own "any other QA-named fleet".
-- Neither fleet is deleted.
--
-- Check query, once applied:
--   select id, name, is_test from fleets where name ilike '%QA%';
--   -- all 3 should read is_test = true.
--   set local role authenticated;
--   set local request.jwt.claims = '{"sub":"0caa1e4c-976c-435a-9875-314d45f97c81","role":"authenticated"}'; -- qatestrider
--   select fleet_hidden_from_public('0ad2186e-6cd6-4369-81f2-74bda2d30558'); -- expect false (allowlisted)
--   select fleet_hidden_from_public('9bfa65e1-ef9f-4384-8179-40bbd56931f2'); -- expect false (allowlisted, now is_test too)

UPDATE fleets SET is_test = true WHERE id IN (
  '9bfa65e1-ef9f-4384-8179-40bbd56931f2', -- QA Lahore-Multan Express
  '6443702f-bab8-4e7b-b0c6-c35c28bb7bc0'  -- QA Standalone Machinery Fleet
);

CREATE OR REPLACE FUNCTION public.fleet_hidden_from_public(p_fleet_id uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT EXISTS (SELECT 1 FROM fleets WHERE id = p_fleet_id AND is_test)
    AND NOT is_platform_admin()
    AND NOT EXISTS (SELECT 1 FROM fleets WHERE id = p_fleet_id AND owning_portal_user_id = current_portal_user_id())
    AND NOT EXISTS (SELECT 1 FROM fleet_staff WHERE fleet_id = p_fleet_id AND portal_user_id = current_portal_user_id())
    AND NOT EXISTS (SELECT 1 FROM vehicles WHERE fleet_id = p_fleet_id AND portal_user_id = current_portal_user_id())
    AND NOT EXISTS (SELECT 1 FROM qa_otp_allowlist WHERE account_type = 'portal_user' AND account_id = current_portal_user_id());
$function$;
