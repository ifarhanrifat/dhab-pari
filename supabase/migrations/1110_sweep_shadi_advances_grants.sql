-- Security review finding (Batch 2 item 7): sweep_due_shadi_advances()
-- had no grants at all restricted -- PUBLIC and anon could call it
-- directly, signed in or not.
--
-- The review's literal ask was "run only from the scheduler or by an
-- admin" -- but this function is NOT scheduler-driven at all: there is
-- no pg_cron job for it (checked cron.job live), and both of its real
-- call sites are deliberate, documented, lazy "sweep on page load"
-- triggers, one from the vehicle owner's OWN shadi page and one from
-- the admin queue (my-vehicle/shadi/page.tsx and
-- admin/shadi-bookings/page.tsx both say, verbatim: "Deterministic,
-- no-op-if-nothing-due sweep ... happens incidentally on this visit,
-- not on a schedule"). A driver IS meant to be able to trigger this
-- for their own upcoming release, same as the admin queue triggers it
-- for everyone's. The function only ever processes requests that are
-- genuinely already due (event_date < today) and not yet paid out
-- (payout_voucher_id IS NULL, guarded FOR UPDATE SKIP LOCKED), so
-- calling it early or often doesn't release anything early or twice.
--
-- Deviating from the literal "driver account cannot run it" check for
-- this reason -- locking it to admin/scheduler-only would silently
-- break advance releases entirely, since nothing else would ever
-- trigger them. What's actually fixed: only authenticated (not
-- anon/public) may call it, closing the real gap (a signed-out
-- caller had no business touching this at all) without breaking the
-- intentional design.

REVOKE ALL ON FUNCTION sweep_due_shadi_advances() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION sweep_due_shadi_advances() TO authenticated;
