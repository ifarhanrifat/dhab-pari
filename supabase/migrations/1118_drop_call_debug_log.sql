-- Batch 5: removes _call_debug_log, a temporary diagnostic table
-- created directly on the live database (no earlier migration
-- created it) while chasing a missed-accept call bug. Its own
-- comment in gupshup's src/lib/callDebugLog.ts said to remove the
-- file and every call site "once the real cause ... is found and
-- fixed" -- done in the gupshup repo in the same pass as this
-- migration, so the table itself is now dead.

DROP TABLE IF EXISTS public._call_debug_log;
