-- 1086's CREATE OR REPLACE added p_is_broadcast as a new trailing
-- parameter to post_encrypted_chat_message/post_community_chat_message
-- -- but CREATE OR REPLACE only replaces a function with the identical
-- parameter list, so a different one creates a second overload instead
-- of replacing the first. Both calls still resolve correctly today
-- (Postgres prefers whichever overload needs fewer defaulted
-- parameters, and only the broadcast composer ever names
-- p_is_broadcast), but keeping two copies of the same logic around is
-- a maintenance trap waiting to bite the next person who edits one and
-- not the other. Drop the now-superseded old-signature copies.

DROP FUNCTION IF EXISTS post_encrypted_chat_message(
  uuid, text, text, jsonb, uuid, varchar, text, text, int, text, text, bigint, uuid[], uuid[], boolean
);

DROP FUNCTION IF EXISTS post_community_chat_message(
  uuid, text, uuid, varchar, text, int, uuid[], uuid[], boolean, text, bigint
);
