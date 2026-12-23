-- Flagged in the 1148 review: accept_ride_booking_seat,
-- decline_ride_booking_seat, confirm_monthly_subscription,
-- reject_monthly_subscription, and apply_for_monthly_seat all still
-- had EXECUTE granted to `anon`, pre-dating 1148 (CREATE OR REPLACE
-- preserves existing grants, so 1148 never touched this). Each
-- function already checks current_portal_user_id()/is_route_owner
-- internally, so an anon call fails safely today, but it breaks this
-- codebase's closed-by-default convention (every other new RPC this
-- session REVOKEs PUBLIC/anon explicitly).
--
-- Checked every frontend call site before writing this (drive/page.tsx,
-- RouteGroupPanel.tsx, RouteMonthlySubscribersPanel.tsx, RouteDetail
-- Panel.tsx — the only places any of these five are called) — all of
-- them render only under /portal/*, which src/proxy.ts hard-gates
-- server-side: any request to a /portal/* route (other than /login,
-- /signup, /forgot-password, /reset-password) with no authenticated
-- session AND an active portal_users row is redirected to /portal/
-- login before the page ever renders. No Supabase Edge Function exists
-- in this project (supabase/functions is empty) to call these either.
-- Safe to lock down.
--
-- Applied live and verified 2026-12-23.

REVOKE ALL ON FUNCTION public.accept_ride_booking_seat(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_ride_booking_seat(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.decline_ride_booking_seat(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.decline_ride_booking_seat(uuid, text) TO authenticated;

REVOKE ALL ON FUNCTION public.confirm_monthly_subscription(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.confirm_monthly_subscription(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.reject_monthly_subscription(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reject_monthly_subscription(uuid, text) TO authenticated;

REVOKE ALL ON FUNCTION public.apply_for_monthly_seat(uuid, uuid, varchar, text, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.apply_for_monthly_seat(uuid, uuid, varchar, text, int) TO authenticated;
