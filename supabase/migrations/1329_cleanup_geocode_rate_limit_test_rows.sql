-- security-a5-geocode.spec.ts's own rate-limit test (and this session's
-- diagnosis of it) left 25 real geocode_proxy_attempts rows behind --
-- its own "delete everything from this run's windowStart" cleanup
-- should have caught them but, confirmed live, did not (a prior failed
-- run's assertion threw before the Promise.all settled every request,
-- so some 502s from Photon's own instance landed after the cleanup
-- query had already run). geocode_proxy_attempts is a pure rate-limit
-- log, not business data -- every row here is this session's own QA
-- traffic from one real IP.
--
-- QA test-data cleanup only, scoped to the exact leftover window.
DELETE FROM geocode_proxy_attempts
WHERE request_ip = '117.134.210.65'
  AND created_at >= '2026-12-28T12:24:00+00:00' AND created_at <= '2026-12-28T12:26:00+00:00';
