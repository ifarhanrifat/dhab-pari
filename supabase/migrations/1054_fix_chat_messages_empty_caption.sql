-- post_community_chat_message() (1051) was written to allow an empty
-- caption on an image/voice message, but the original 1047 table
-- constraint on chat_messages.body still required 1-2000 characters
-- unconditionally -- never loosened when attachments were added, so any
-- photo/voice message sent with no caption hit a 400 ("new row violates
-- check constraint chat_messages_body_check") the first time one was
-- actually tried end-to-end (GupShup, 2026-12-15).
ALTER TABLE chat_messages DROP CONSTRAINT chat_messages_body_check;
ALTER TABLE chat_messages ADD CONSTRAINT chat_messages_body_check CHECK (
  (kind = 'text' AND char_length(trim(body)) BETWEEN 1 AND 2000) OR
  (kind IN ('image', 'voice') AND char_length(trim(body)) BETWEEN 0 AND 2000)
);
