-- Same bug class as 1071 (calls): chat_read_marks has correct RLS but was
-- never added to the realtime publication, so a sender's client never got
-- a postgres_changes event when the other person's read mark updated --
-- the blue double-check only ever appeared after a manual reload (a fresh
-- get_chat_messages() call recomputes `seen` from current data), never
-- live. ChatThread.tsx already subscribes to this table; it just needed
-- Postgres to actually publish it.
ALTER PUBLICATION supabase_realtime ADD TABLE chat_read_marks;
