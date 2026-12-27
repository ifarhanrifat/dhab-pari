-- Dec 27 fix order, L14 (the "103 new" badge showing on every
-- marketplace item): portal_sidebar_badges() already special-cases
-- '/portal/fleet/<subpage>' links so each fleet nav item gets its own
-- unread count instead of one aggregate broadcast to all of them (an
-- earlier fix-list item) -- '/portal/marketplace/<subpage>' links
-- never got the same treatment, so every marketplace nav item still
-- shares one combined count. Mirror the same bucketing for marketplace.
create or replace function public.portal_sidebar_badges()
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
DECLARE
  v_user uuid;
  v_out jsonb;
  v_unread_chats int;
BEGIN
  v_user := current_portal_user_id();
  IF v_user IS NULL THEN RETURN '{}'::jsonb; END IF;

  SELECT coalesce(jsonb_object_agg(page, n), '{}'::jsonb) INTO v_out
    FROM (
      SELECT CASE
          WHEN split_part(ltrim(link, '/'), '/', 2) IN ('fleet', 'marketplace') AND split_part(ltrim(link, '/'), '/', 3) <> ''
            THEN split_part(ltrim(link, '/'), '/', 2) || '/' || split_part(ltrim(link, '/'), '/', 3)
          ELSE split_part(ltrim(link, '/'), '/', 2)
        END AS page,
        count(*) AS n
        FROM portal_notifications
       WHERE portal_user_id = v_user AND is_read = false AND link LIKE '/portal/%'
       GROUP BY 1
    ) s;

  SELECT count(*) INTO v_unread_chats
    FROM mentor_messages m
    JOIN mentor_conversations c ON c.id = m.conversation_id
   WHERE m.sender_portal_user_id <> v_user
     AND (
       (c.student_portal_user_id = v_user AND m.created_at > c.student_last_read_at)
       OR (c.mentor_portal_user_id = v_user AND m.created_at > c.mentor_last_read_at)
     );

  RETURN v_out || jsonb_build_object(
    'blood-donor', (
      SELECT count(*)
        FROM blood_request_contacts c
        JOIN blood_requests r ON r.id = c.request_id
        JOIN blood_donors d ON d.id = c.blood_donor_id
       WHERE d.portal_user_id = v_user
         AND c.response = 'pending'
         AND c.stood_down_at IS NULL
         AND r.status = 'open'
    ),
    'mentors', v_unread_chats
  );
END;
$function$;
