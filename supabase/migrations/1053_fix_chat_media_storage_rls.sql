-- chat_media uploads (photo/voice attachments) were failing in production
-- with a genuine Postgres "new row violates row-level security policy"
-- (confirmed live via Supabase's own storage-api response body, not a
-- browser/CORS artifact -- reproduced identically in Firefox, Chrome, and
-- the native app). The storage.objects policies added in 1051 run their
-- chat_groups lookup as a bare inline EXISTS subquery, which executes
-- under the CALLER's own privileges -- unlike every other identity check
-- in this codebase (my_tenant_id, current_portal_user_id,
-- current_committee_admin_id are all SECURITY DEFINER), so it's the one
-- place a chat permission check isn't guaranteed to see the chat_groups
-- row regardless of that table's own RLS. Wrapping it in a SECURITY
-- DEFINER helper, exactly like every other permission check here, removes
-- that dependency entirely rather than trying to prove which exact nuance
-- was the actual cause.
CREATE OR REPLACE FUNCTION chat_media_access_allowed(p_group_id text) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_groups g WHERE g.id::text = p_group_id AND g.tenant_id = my_tenant_id() AND (
      (g.kind = 'general' AND current_portal_user_id() IS NOT NULL) OR
      (g.kind = 'committee' AND current_committee_admin_id() IS NOT NULL)
    )
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

DROP POLICY IF EXISTS "Chat members can upload chat media" ON storage.objects;
CREATE POLICY "Chat members can upload chat media" ON storage.objects FOR INSERT
  WITH CHECK (
    bucket_id = 'chat_media' AND auth.role() = 'authenticated' AND
    chat_media_access_allowed((storage.foldername(name))[1])
  );

DROP POLICY IF EXISTS "Chat members can read chat media" ON storage.objects;
CREATE POLICY "Chat members can read chat media" ON storage.objects FOR SELECT
  USING (
    bucket_id = 'chat_media' AND
    chat_media_access_allowed((storage.foldername(name))[1])
  );
