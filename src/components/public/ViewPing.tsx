'use client'

import { useEffect } from 'react'
import { createClient } from '@/lib/supabase/client'

// Real ask, 2026-12-11: view counts on video/news/poetry pages were
// static/fake -- never incremented. Those detail pages are server
// components cached for 5 minutes (export const revalidate = 300), so
// incrementing inline in the server render would only count once per
// cache window, not once per real visit -- this fires independently,
// client-side, once per real page load regardless of the server cache.
// No dedup (same visitor refreshing counts again) -- a real, simple
// counter, not a unique-visitor tracker.
export function ViewPing({ contentType, contentId }: { contentType: 'video' | 'news_post' | 'gallery_album'; contentId: string }) {
  useEffect(() => {
    createClient().rpc('increment_view_count', { p_content_type: contentType, p_content_id: contentId })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [contentType, contentId])
  return null
}
