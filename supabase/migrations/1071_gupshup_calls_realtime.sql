-- The calls table (1070) was never added to the supabase_realtime
-- publication, so postgres_changes silently never fired for it -- RLS was
-- fine, but with no publication membership there's nothing for Realtime to
-- deliver. Same class of bug 753_ride_dispatch_and_dispatch_calls_realtime.sql
-- hit before. This is what made the callee never see an incoming call and
-- the caller never see accept/decline/end status updates.
ALTER PUBLICATION supabase_realtime ADD TABLE calls;
