-- Security review finding (Batch 2 item 10): these 6 functions are
-- all real pg_cron-scheduled jobs (confirmed live against cron.job —
-- vehicle-lumpsum-monthly-charges, shop-lumpsum-monthly-charges,
-- platform-monthly-invoicing, route-subscription-monthly-sweep,
-- escalate-stale-ride-dispatch-requests,
-- expire-stale-ride-dispatch-requests all already call these exact
-- functions on a schedule) yet every one was still executable by
-- PUBLIC, anon and authenticated with zero internal auth check —
-- unlike sweep_due_shadi_advances (1110), none of these has any real
-- client call site (grepped src/ — none found), so unlike that one,
-- locking these down doesn't remove any legitimate trigger path; the
-- cron jobs run as postgres, which bypasses grants entirely as
-- superuser.

REVOKE ALL ON FUNCTION post_vehicle_lumpsum_charges() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION post_shop_lumpsum_charges() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION run_platform_monthly_invoicing() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION run_route_subscription_sweep() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION escalate_stale_ride_dispatch_requests() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION expire_stale_ride_dispatch_requests() FROM PUBLIC, anon, authenticated;
